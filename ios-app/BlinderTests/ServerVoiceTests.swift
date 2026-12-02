import XCTest
@testable import Blinder

/// Every line the phone says, in the server's ElevenLabs voice (Speech/ServerVoice.swift): the disk
/// cache, urgent lines never waiting, the phone's voice only as the emergency backup, the prefetch
/// of the fixed lines, and the Settings switch. A fake server: 0 real ElevenLabs characters.
@MainActor
final class ServerVoiceTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString)")
        suite = "ServerVoiceTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: suite)
    }

    private func makeVoice(source: FakeSpeechSource?, wait: Duration = .seconds(8)) -> ServerVoice {
        let voice = ServerVoice(cache: VoiceClipCache(directory: folder), defaults: defaults, waitLimit: wait)
        voice.sourceProvider = { source }
        return voice
    }

    private func say(_ voice: ServerVoice, _ text: String, urgent: Bool = false,
                     clips: FakeVoiceClips = FakeVoiceClips()) async -> (clips: FakeVoiceClips, device: [String]) {
        var device: [String] = []
        await voice.say(text, language: .english, urgent: urgent, clips: clips,
                        device: { device.append($0) }, stillWanted: { true })
        return (clips, device)
    }

    // MARK: The cache

    func testACachedLinePlaysAtOnceWithoutTheNetworkEvenOffline() async {
        let source = FakeSpeechSource()
        let voice = makeVoice(source: source)
        voice.cache.store(Self.wav, for: voice.cacheKey("Siren.", .english))
        voice.serverHasVoice = { false } // offline / no server voice: the clip on the phone still plays
        let heard = await say(voice, "Siren.")
        XCTAssertEqual(heard.clips.played, [Self.wav])
        XCTAssertEqual(heard.device, [])
        XCTAssertEqual(source.calls, [])
    }

    func testAMissIsFetchedOnceThenComesFromTheDisk() async {
        let source = FakeSpeechSource()
        let voice = makeVoice(source: source)
        let first = await say(voice, "The cup is red.")
        XCTAssertEqual(first.clips.played.count, 1)
        XCTAssertEqual(first.device, [])
        let second = await say(voice, "The cup is red.")
        XCTAssertEqual(second.clips.played.count, 1)
        XCTAssertEqual(source.calls, ["The cup is red."])
        // A new process (a new cache object on the same folder) still has it
        let reopened = VoiceClipCache(directory: folder)
        XCTAssertNotNil(reopened.clip(voice.cacheKey("The cup is red.", .english)))
    }

    func testTheCacheDropsTheLeastRecentlyUsedClipsOverItsLimit() throws {
        let cache = VoiceClipCache(directory: folder, limitBytes: 250)
        cache.store(Data(repeating: 1, count: 100), for: "a")
        cache.store(Data(repeating: 2, count: 100), for: "b")
        let old = Date(timeIntervalSinceNow: -60)
        try FileManager.default.setAttributes([.modificationDate: old],
                                              ofItemAtPath: folder.appendingPathComponent("a.wav").path)
        cache.store(Data(repeating: 3, count: 100), for: "c")
        XCTAssertNil(cache.clip("a"))
        XCTAssertNotNil(cache.clip("b"))
        XCTAssertNotNil(cache.clip("c"))
        XCTAssertLessThanOrEqual(cache.totalBytes, 250)
    }

    func testANewServerVoiceGetsNewKeys() async {
        let source = FakeSpeechSource(voiceTag: "abc123def456")
        let voice = makeVoice(source: source)
        var changed = 0
        voice.voiceChanged = { changed += 1 }
        let before = voice.cacheKey("Car.", .english)
        _ = await say(voice, "Car.")
        XCTAssertEqual(voice.voiceTag, "abc123def456")
        XCTAssertNotEqual(voice.cacheKey("Car.", .english), before)
        XCTAssertEqual(changed, 1)
    }

    // MARK: Urgent lines never wait

    func testAnUrgentLineNotCachedIsSaidAtOnceAndFetchedForNextTime() async throws {
        let source = FakeSpeechSource(delay: .milliseconds(400))
        let voice = makeVoice(source: source)
        let started = ContinuousClock.now
        let heard = await say(voice, "Something in the way.", urgent: true)
        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(200)) // no network wait
        XCTAssertEqual(heard.device, ["Something in the way."])
        XCTAssertEqual(heard.clips.played, [])
        XCTAssertNil(voice.cachedClip("Something in the way.", .english)) // still on its way
        let task = try XCTUnwrap(voice.fetch("Something in the way.", language: .english)) // the same request
        _ = await task.value
        XCTAssertEqual(source.calls, ["Something in the way."])
        let next = await say(voice, "Something in the way.", urgent: true)
        XCTAssertEqual(next.clips.played.count, 1)
        XCTAssertEqual(next.device, [])
    }

    func testFixedWarningLinesAreUrgentWithoutBeingMarked() async {
        let source = FakeSpeechSource(delay: .seconds(2))
        let voice = makeVoice(source: source)
        let door = Phrases.bundled.text(.doorClose, .english)
        XCTAssertTrue(voice.isUrgent(door, .english))
        let started = ContinuousClock.now
        let heard = await say(voice, door) // .normal priority, like the depth warnings
        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(500))
        XCTAssertEqual(heard.device, [door])
    }

    // MARK: Other lines wait for the server's voice

    func testANormalLineWaitsForTheClipInsteadOfThePhoneVoice() async {
        let source = FakeSpeechSource(delay: .milliseconds(300))
        let voice = makeVoice(source: source)
        let heard = await say(voice, "The light is on.")
        XCTAssertEqual(heard.clips.played.count, 1)
        XCTAssertEqual(heard.device, [])
    }

    func testNoClipWithinTheLimitFallsBackToThePhoneVoice() async {
        let source = FakeSpeechSource(delay: .seconds(3))
        let voice = makeVoice(source: source, wait: .milliseconds(100))
        let started = ContinuousClock.now
        let heard = await say(voice, "The light is on.")
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(1))
        XCTAssertEqual(heard.device, ["The light is on."])
        XCTAssertEqual(heard.clips.played, [])
    }

    func testA503PausesTheServerVoiceAndThePhoneSpeaks() async {
        let source = FakeSpeechSource(refusal: .refused(code: "voice_paused", retryAfter: 120))
        let voice = makeVoice(source: source)
        let first = await say(voice, "The light is on.")
        XCTAssertEqual(first.device, ["The light is on."])
        XCTAssertFalse(voice.canFetch)
        let second = await say(voice, "The light is off.")
        XCTAssertEqual(second.device, ["The light is off."])
        XCTAssertEqual(source.calls, ["The light is on."]) // paused: no second call
    }

    func testOfflineIsABriefPause() async {
        let source = FakeSpeechSource(error: URLError(.notConnectedToInternet))
        let voice = makeVoice(source: source)
        let heard = await say(voice, "Hello.")
        XCTAssertEqual(heard.device, ["Hello."])
        XCTAssertFalse(voice.canFetch)
    }

    func testStoppingEndsTheWaitAtOnceAndSaysNothing() async {
        let source = FakeSpeechSource(delay: .seconds(3))
        let voice = makeVoice(source: source)
        let flag = WantedFlag()
        var device: [String] = []
        let clips = FakeVoiceClips()
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            flag.wanted = false
            voice.endWaits()
        }
        let started = ContinuousClock.now
        await voice.say("A long description.", language: .english, urgent: false, clips: clips,
                        device: { device.append($0) }, stillWanted: { flag.wanted })
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(1))
        XCTAssertEqual(device, [])
        XCTAssertEqual(clips.played, [])
    }

    func testLongTextsGoSentenceBySentence() async {
        let sentence = "This is one sentence of a long letter from the bank about the account."
        let text = Array(repeating: sentence, count: 5).joined(separator: " ")
        XCTAssertGreaterThan(text.count, ServerVoice.wholeLineLimit)
        XCTAssertEqual(ServerVoice.chunks(text), Array(repeating: sentence, count: 5))
        XCTAssertEqual(ServerVoice.chunks("Door ahead. Take care."), ["Door ahead. Take care."]) // short: one
        let words = Array(repeating: "word", count: 300).joined(separator: " ")
        XCTAssertTrue(ServerVoice.chunks(words).allSatisfy { $0.count <= ServerVoice.chunkLimit })
        XCTAssertEqual(ServerVoice.chunks(words).joined(separator: " "), words)

        let source = FakeSpeechSource()
        let voice = makeVoice(source: source)
        let heard = await say(voice, Array(repeating: sentence, count: 3).joined(separator: " ")
            + " A different one, so that it is long enough to be cut into parts.")
        XCTAssertEqual(heard.clips.played.count, 4) // every sentence in the server's voice
        XCTAssertEqual(source.calls.count, 2) // the repeated sentence recorded once
        XCTAssertEqual(heard.device, [])
    }

    // MARK: The switch and the server's "device"

    func testTheSwitchOffMeansThePhoneVoiceAndNoCall() async {
        let source = FakeSpeechSource()
        let voice = makeVoice(source: source)
        voice.cache.store(Self.wav, for: voice.cacheKey("Siren.", .english))
        XCTAssertTrue(voice.isEnabled) // on by default
        defaults.set(false, forKey: ServerVoice.enabledKey)
        let heard = await say(voice, "Siren.")
        XCTAssertEqual(heard.device, ["Siren."])
        XCTAssertEqual(heard.clips.played, [])
        XCTAssertEqual(source.calls, [])
    }

    func testServerSaysDeviceNeverCallsTtsSay() async {
        let source = FakeSpeechSource()
        let voice = makeVoice(source: source)
        voice.serverHasVoice = { false }
        let heard = await say(voice, "The light is on.")
        XCTAssertEqual(heard.device, ["The light is on."])
        XCTAssertEqual(source.calls, [])
        let sent = await voice.prefetchIfNeeded(language: .english)
        XCTAssertEqual(sent, 0)
        XCTAssertEqual(source.calls, [])
    }

    // MARK: Prefetch

    func testThePrefetchListIsEveryFixedLineOnceAndSmall() {
        let phrases = Phrases.bundled
        var counts: [Int] = []
        for language in AppLanguage.allCases {
            let lines = ServerVoice.prefetchLines(language, phrases: phrases)
            let characters = lines.reduce(0) { $0 + $1.count }
            print("voice.prefetch \(language.rawValue): \(lines.count) lines, \(characters) characters")
            counts.append(lines.count)
            XCTAssertEqual(Set(lines).count, lines.count)
            XCTAssertLessThan(characters, 2_500, language.rawValue)
            XCTAssertTrue(lines.allSatisfy { $0.count <= ServerVoice.wholeLineLimit })
            XCTAssertTrue(lines.allSatisfy { SafetyFilter.bundled?.filter($0).hits ?? 0 == 0 }, language.rawValue)
            XCTAssertTrue(lines.contains(phrases.text(.doorClose, language)))
            XCTAssertTrue(lines.contains(SoundText.alert(.siren, language)))
            XCTAssertTrue(lines.contains(DangerMonitor.vehicleLine("car", .left, language)))
            XCTAssertTrue(lines.contains(DepthWarnings.sentence(.stepDown(metres: 1), language: language)))
            XCTAssertTrue(lines.contains(L10n.string("Are you OK? Say I'm OK, or tap the screen.", language)))
            XCTAssertFalse(lines.contains(phrases.text(.disclaimer, language))) // long and rare
        }
        XCTAssertEqual(Set(counts).count, 1) // the same lines in every language
    }

    func testPrefetchRecordsEachLineOnceThenNotAgain() async {
        let source = FakeSpeechSource()
        let voice = makeVoice(source: source)
        let lines = ServerVoice.prefetchLines(.french, phrases: .bundled)
        voice.cache.store(Self.wav, for: voice.cacheKey(lines[0], .french)) // already on the phone
        let sent = await voice.prefetchIfNeeded(language: .french)
        XCTAssertEqual(source.calls, Array(lines.dropFirst()))
        XCTAssertEqual(sent, lines.dropFirst().reduce(0) { $0 + $1.count })
        XCTAssertTrue(lines.allSatisfy { voice.cachedClip($0, .french) != nil })
        let again = await voice.prefetchIfNeeded(language: .french)
        XCTAssertEqual(again, 0) // once per version + language
        XCTAssertEqual(source.calls.count, lines.count - 1)
    }

    // MARK: LocalVoice goes through it

    func testLocalVoicePlaysTheServerClipAndStopStopsIt() async {
        let voice = makeVoice(source: FakeSpeechSource())
        voice.cache.store(Self.wav, for: voice.cacheKey("Car horn.", .english))
        let clips = FakeVoiceClips()
        let local = LocalVoice(safety: .bundled, server: voice, clips: clips)
        await local.speak("Car horn.", language: .english, priority: .alert)
        XCTAssertEqual(clips.played, [Self.wav])
        XCTAssertFalse(local.isSpeaking)
        local.stop()
        XCTAssertEqual(clips.stops, 1)
    }

    // MARK: The request

    func testTheSayRequestAndARefusalCode() async throws {
        StubProtocol.responses = [.success(status: 200, body: Self.wav, chunkSize: 1_000)]
        let client = AccountFixtures.client(token: "blt_mine")
        let result = try await client.sayAudio("Siren.", language: "fr")
        XCTAssertEqual(result, .audio(Self.wav, voice: nil))
        let request = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/tts/say")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer blt_mine")

        let refusal = Data(#"{"detail":"paused","code":"voice_paused"}"#.utf8)
        StubProtocol.responses = [.success(status: 503, body: refusal, chunkSize: 1_000)]
        let refused = try await client.sayAudio("Siren.", language: "fr")
        XCTAssertEqual(refused, .refused(code: "voice_paused", retryAfter: nil))
        StubProtocol.responses = [.success(status: 404, body: Data(#"{"detail":"Not Found"}"#.utf8), chunkSize: 1_000)]
        let missing = try await client.sayAudio("Siren.", language: "fr")
        XCTAssertEqual(missing, .refused(code: "not_found", retryAfter: nil))
    }

    private static let wav = Data("RIFF fake WAVE clip".utf8)
}

private final class WantedFlag {
    var wanted = true
}

/// Stands in for POST /api/tts/say.
final class FakeSpeechSource: ServerSpeechSource, @unchecked Sendable {
    private let lock = NSLock()
    private var said: [String] = []
    private let delay: Duration?
    private let refusal: SayAudio?
    private let error: (any Error)?
    private let voiceTag: String?

    init(delay: Duration? = nil, refusal: SayAudio? = nil, error: (any Error)? = nil, voiceTag: String? = nil) {
        self.delay = delay
        self.refusal = refusal
        self.error = error
        self.voiceTag = voiceTag
    }

    var calls: [String] { lock.withLock { said } }

    func sayAudio(_ text: String, language: String) async throws -> SayAudio {
        lock.withLock { said.append(text) }
        if let delay { try? await Task.sleep(for: delay) }
        if let error { throw error }
        return refusal ?? .audio(Data("RIFF \(language) \(text)".utf8), voice: voiceTag)
    }
}

/// Stands in for the clip player: every clip "plays" at once.
final class FakeVoiceClips: ClipOutput {
    private(set) var played: [Data] = []
    private(set) var stops = 0

    func play(_ clip: Data) async -> Bool {
        played.append(clip)
        return true
    }

    func stop() {
        stops += 1
    }
}
