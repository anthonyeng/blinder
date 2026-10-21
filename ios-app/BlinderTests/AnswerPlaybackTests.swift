import XCTest
@testable import Blinder

/// Server audio first, the phone's voice as backup — including the mid-answer handover
/// (`tts_unavailable`).
final class AnswerPlaybackTests: XCTestCase {
    @MainActor
    func testServerAudioIsPlayedAndThePhoneStaysQuiet() async {
        let test = makePlayback()
        let (playback, audio, voice) = (test.playback, test.audio, test.voice)
        playback.receivedText("A door is ahead.")
        playback.receivedAudio(Data([0, 1]))
        playback.receivedAudio(Data([2, 3]))
        audio.drain()
        await playback.finish()
        XCTAssertEqual(audio.chunks.count, 2)
        XCTAssertEqual(voice.spoken, [])
    }

    @MainActor
    func testNoServerVoiceMeansThePhoneSpeaksEverything() async {
        let test = makePlayback()
        let (playback, audio, voice) = (test.playback, test.audio, test.voice)
        playback.useLocalVoiceForEverything() // meta.tts == false
        playback.receivedText("A door is ahead.")
        playback.receivedText("It is on your left.")
        playback.receivedAudio(Data([9, 9])) // ignored once the phone has taken over
        await playback.finish()
        XCTAssertEqual(voice.spoken, ["A door is ahead.", "It is on your left."])
        XCTAssertEqual(audio.chunks, [])
    }

    @MainActor
    func testTTSUnavailableSpeaksTheRestAfterTheReceivedAudio() async {
        let test = makePlayback()
        let (playback, audio, voice) = (test.playback, test.audio, test.voice)
        playback.receivedText("A door is ahead.")       // text event 0, has audio
        playback.receivedAudio(Data([0, 1]))
        playback.receivedText("It is about two meters away.") // text event 1, no audio
        playback.ttsUnavailable(fromTextIndex: 1)
        playback.receivedText("The sign on it says Exit.")    // text event 2, no audio

        // While the received audio is still playing, the phone must stay silent.
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(voice.spoken, [])

        audio.drain()
        await playback.finish()
        XCTAssertEqual(audio.chunks, [Data([0, 1])])
        XCTAssertEqual(voice.spoken, ["It is about two meters away.", "The sign on it says Exit."])
        XCTAssertTrue(audio.drainedBeforeVoice(voice))
    }

    @MainActor
    func testTTSUnavailableCountsOnlyTextEvents() async {
        let test = makePlayback()
        let (playback, audio, voice) = (test.playback, test.audio, test.voice)
        playback.receivedText("Sorry.", isTextEvent: false) // an error apology is not a text event
        playback.receivedText("First.")
        playback.receivedText("Second.")
        playback.ttsUnavailable(fromTextIndex: 1)
        audio.drain()
        await playback.finish()
        XCTAssertEqual(voice.spoken, ["Second."])
    }

    @MainActor
    func testTTSUnavailableFromZeroWithNoAudioSpeaksEverything() async {
        let test = makePlayback()
        let (playback, audio, voice) = (test.playback, test.audio, test.voice)
        playback.receivedText("One.")
        playback.ttsUnavailable(fromTextIndex: 0)
        playback.receivedText("Two.")
        audio.drain()
        await playback.finish()
        XCTAssertEqual(voice.spoken, ["One.", "Two."])
    }

    @MainActor
    func testFallbackWhenNoAudioArrivesInTime() async {
        let test = makePlayback(fallbackDelay: .milliseconds(20))
        let (playback, voice) = (test.playback, test.voice)
        playback.receivedText("A chair is on your right.")
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(playback.localVoice)
        await playback.finish()
        XCTAssertEqual(voice.spoken, ["A chair is on your right."])
    }

    @MainActor
    func testBlockedSentencesAreNeverSpokenAndNotSureReplacesSilence() async {
        let test = makePlayback()
        let (playback, voice) = (test.playback, test.voice)
        playback.useLocalVoiceForEverything()
        playback.receivedText("The way is clear.")
        playback.receivedText("You can cross now.")
        await playback.finish()
        XCTAssertEqual(voice.spoken, [Phrases.bundled.text(.notSure, .english)])
    }

    /// A new question interrupts the old answer: nothing it receives afterwards is played.
    @MainActor
    func testCancelledAnswerIgnoresLateEvents() async {
        let test = makePlayback()
        let (playback, audio, voice) = (test.playback, test.audio, test.voice)
        playback.receivedText("A door is ahead.")
        playback.cancel()
        playback.receivedAudio(Data([1, 2]))
        playback.receivedText("It is open.")
        playback.ttsUnavailable(fromTextIndex: 0)
        playback.useLocalVoiceForEverything()
        await playback.finish()
        XCTAssertTrue(playback.isCancelled)
        XCTAssertEqual(audio.chunks, [])
        XCTAssertEqual(voice.spoken, [])
        XCTAssertEqual(playback.sentences, ["A door is ahead."])
    }

    /// Cancelling during the mid-answer handover keeps the phone silent after the audio ends.
    @MainActor
    func testCancelDuringHandoverStaysSilent() async {
        let test = makePlayback()
        let (playback, audio, voice) = (test.playback, test.audio, test.voice)
        playback.receivedText("One.")
        playback.receivedAudio(Data([0, 1]))
        playback.receivedText("Two.")
        playback.ttsUnavailable(fromTextIndex: 1)
        playback.cancel()
        audio.drain()
        try? await Task.sleep(for: .milliseconds(30))
        await playback.finish()
        XCTAssertEqual(voice.spoken, [])
    }

    @MainActor
    func testSilentModeForSiriSpeaksNothing() async {
        let audio = FakeAudio()
        let voice = FakeVoice()
        let playback = AnswerPlayback(language: .english, speakAloud: false, audio: audio, voice: voice,
                                      phrases: .bundled)
        playback.receivedText("A door.")
        playback.receivedAudio(Data([1, 2]))
        playback.ttsUnavailable(fromTextIndex: 0)
        await playback.finish()
        XCTAssertEqual(voice.spoken, [])
        XCTAssertEqual(audio.chunks, [])
        XCTAssertEqual(playback.sentences, ["A door."])
    }

    // MARK: - Helpers

    @MainActor
    private func makePlayback(fallbackDelay: Duration = .seconds(30)) -> Harness {
        let audio = FakeAudio()
        let voice = FakeVoice()
        let playback = AnswerPlayback(language: .english, speakAloud: true, audio: audio, voice: voice,
                                      phrases: .bundled, safety: SafetyFilter.bundled, fallbackDelay: fallbackDelay)
        return Harness(playback: playback, audio: audio, voice: voice)
    }
}

/// One playback under test with its fake outputs.
@MainActor
private struct Harness {
    let playback: AnswerPlayback
    let audio: FakeAudio
    let voice: FakeVoice
}

/// Records audio chunks; "plays" them until the test calls `drain()`.
@MainActor
private final class FakeAudio: AnswerAudioOutput {
    private(set) var chunks: [Data] = []
    private(set) var firstAudioAt: ContinuousClock.Instant?
    private(set) var drainedAt: ContinuousClock.Instant?
    private var drained = true
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func enqueue(_ pcm: Data) {
        chunks.append(pcm)
        drained = false
        if firstAudioAt == nil { firstAudioAt = .now }
    }

    func stop() {
        drain()
    }

    func waitUntilDrained() async {
        guard !drained else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func drain() {
        drained = true
        drainedAt = .now
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }

    func drainedBeforeVoice(_ voice: FakeVoice) -> Bool {
        guard let drainedAt, let firstSpoken = voice.firstSpokenAt else { return false }
        return drainedAt <= firstSpoken
    }
}

@MainActor
private final class FakeVoice: AnswerVoiceOutput {
    private(set) var spoken: [String] = []
    private(set) var firstSpokenAt: ContinuousClock.Instant?

    func speakSentence(_ text: String, language: AppLanguage) async {
        if firstSpokenAt == nil { firstSpokenAt = .now }
        spoken.append(text)
    }
}
