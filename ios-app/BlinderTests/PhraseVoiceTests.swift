import XCTest
@testable import Blinder

/// "Blinder is ready." after "Hey Siri, open Blinder": GET /api/tts/phrase through the stubbed
/// network, the server's clip when it has a voice, and the phone's voice when it has none (204),
/// can't be reached, or the clip won't play.
@MainActor
final class PhraseVoiceTests: XCTestCase {
    private static let clip = Data("RIFF fake WAVE clip".utf8)

    // MARK: The request

    func testThePhraseRequestCarriesTheKeyTheLanguageAndTheToken() async throws {
        StubProtocol.responses = [.success(status: 200, body: Self.clip, chunkSize: 1_000)]
        let clip = try await AccountFixtures.client(token: "blt_mine").phraseAudio("ready", language: "fr")
        XCTAssertEqual(clip, Self.clip)
        let request = try XCTUnwrap(StubProtocol.lastRequest)
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(url.path, "/api/tts/phrase")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems,
                       [URLQueryItem(name: "key", value: "ready"), URLQueryItem(name: "language", value: "fr")])
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer blt_mine")
    }

    func testNoServerVoiceGivesNoClip() async throws {
        StubProtocol.responses = [.success(status: 204, body: Data(), chunkSize: 1)]
        let clip = try await AccountFixtures.client(token: "t").phraseAudio("ready", language: "en")
        XCTAssertNil(clip)
    }

    func testAPhraseOutsideTheTableIsAnError() async {
        StubProtocol.responses = [.success(status: 404, body: Data(#"{"detail":"no such phrase"}"#.utf8), chunkSize: 1_000)]
        do {
            _ = try await AccountFixtures.client(token: "t").phraseAudio("hello", language: "en")
            XCTFail("expected 404")
        } catch {
            XCTAssertEqual(error as? APIError, .http(status: 404, detail: "no such phrase"))
        }
    }

    // MARK: Who says it

    func testTheServerClipIsPlayedAndThePhoneStaysQuiet() async {
        let test = makeVoice()
        StubProtocol.responses = [.success(status: 200, body: Self.clip, chunkSize: 1_000)]
        let outcome = await test.speaker.say(.ready, language: .english, api: AccountFixtures.client(token: "t"))
        XCTAssertEqual(outcome, .server)
        XCTAssertEqual(test.clips.played, [Self.clip])
        XCTAssertEqual(test.voice.spoken, [])
    }

    func testNoServerVoiceMeansThePhoneSaysIt() async {
        let test = makeVoice()
        StubProtocol.responses = [.success(status: 204, body: Data(), chunkSize: 1)]
        let outcome = await test.speaker.say(.ready, language: .english, api: AccountFixtures.client(token: "t"))
        XCTAssertEqual(outcome, .phone)
        XCTAssertEqual(test.clips.played, [])
        XCTAssertEqual(test.voice.spoken, ["Blinder is ready."])
    }

    func testAFailedCallMeansThePhoneSaysItInTheChosenLanguage() async {
        let test = makeVoice()
        StubProtocol.responses = [.failure(URLError(.cannotConnectToHost))]
        let outcome = await test.speaker.say(.ready, language: .french, api: AccountFixtures.client(token: "t"))
        XCTAssertEqual(outcome, .phone)
        XCTAssertEqual(test.clips.played, [])
        XCTAssertEqual(test.voice.spoken, ["Blinder est prêt."])
    }

    func testAClipThatWontPlayIsSaidByThePhone() async {
        let test = makeVoice()
        test.clips.plays = false
        StubProtocol.responses = [.success(status: 200, body: Self.clip, chunkSize: 1_000)]
        let outcome = await test.speaker.say(.ready, language: .arabic, api: AccountFixtures.client(token: "t"))
        XCTAssertEqual(outcome, .phone)
        XCTAssertEqual(test.voice.spoken, ["Blinder جاهز."])
    }

    func testSignedOutMeansThePhoneSaysIt() async {
        let test = makeVoice()
        let outcome = await test.speaker.say(.ready, language: .english, api: nil)
        XCTAssertEqual(outcome, .phone)
        XCTAssertEqual(test.voice.spoken, ["Blinder is ready."])
    }

    func testAStopSilencesThePhraseAndThePhoneDoesNotSayItAgain() async {
        let test = makeVoice()
        let speaker = test.speaker
        test.clips.onPlay = { speaker.stop() } // a question started while "ready" was playing
        StubProtocol.responses = [.success(status: 200, body: Self.clip, chunkSize: 1_000)]
        let outcome = await speaker.say(.ready, language: .english, api: AccountFixtures.client(token: "t"))
        XCTAssertEqual(outcome, .stopped)
        XCTAssertEqual(test.clips.stops, 1)
        XCTAssertEqual(test.voice.spoken, [])
    }

    func testReadyIsAFixedPhraseInAllThreeLanguages() {
        XCTAssertEqual(Phrases.bundled.text(.ready, .english), "Blinder is ready.")
        XCTAssertEqual(Phrases.bundled.text(.ready, .french), "Blinder est prêt.")
        XCTAssertEqual(Phrases.bundled.text(.ready, .arabic), "Blinder جاهز.")
    }

    // MARK: - Helpers

    private func makeVoice() -> PhraseHarness {
        let clips = FakeClips()
        let voice = SpokenLines()
        return PhraseHarness(speaker: PhraseVoice(phrases: .bundled, clips: clips, voice: voice), clips: clips, voice: voice)
    }
}

/// One `PhraseVoice` under test with its fake outputs.
@MainActor
private struct PhraseHarness {
    let speaker: PhraseVoice
    let clips: FakeClips
    let voice: SpokenLines
}

/// Records clips and "plays" each one at once, or refuses them like an unreadable file.
@MainActor
private final class FakeClips: ClipOutput {
    var plays = true
    var onPlay: (@MainActor () -> Void)?
    private(set) var played: [Data] = []
    private(set) var stops = 0

    func play(_ clip: Data) async -> Bool {
        guard plays else { return false }
        played.append(clip)
        onPlay?()
        return true
    }

    func stop() {
        stops += 1
    }
}

/// The phone's voice: records what it was asked to say.
@MainActor
private final class SpokenLines: AnswerVoiceOutput {
    private(set) var spoken: [String] = []

    func speakSentence(_ text: String, language: AppLanguage) async {
        spoken.append(text)
    }
}
