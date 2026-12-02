import Foundation

/// Where server audio goes (the real one is `PCMStreamPlayer`; tests use a fake).
protocol AnswerAudioOutput: AnyObject {
    var firstAudioAt: ContinuousClock.Instant? { get }
    func enqueue(_ pcm: Data)
    func stop()
    func waitUntilDrained() async
}

/// The phone's own voice (the real one is `LocalVoice`; tests use a fake).
protocol AnswerVoiceOutput: AnyObject {
    func speakSentence(_ text: String, language: AppLanguage) async
}

extension PCMStreamPlayer: AnswerAudioOutput {}

extension LocalVoice: AnswerVoiceOutput {
    func speakSentence(_ text: String, language: AppLanguage) async {
        await speak(text, language: language)
    }
}

/// How one answer is spoken: the server's ElevenLabs audio first, the phone's voice as backup.
///
/// Three ways the phone's voice takes over:
/// 1. `meta.tts == false` — the server has no voice: every sentence is spoken on the phone.
/// 2. No audio at all within `fallbackDelay` (8 s) of the first sentence — same, and late audio is
///    ignored. Audio that started is never abandoned for being slow (12-02: ElevenLabs is the voice).
/// 3. `tts_unavailable(from_text_index: n)` — ElevenLabs failed mid-answer: the audio already
///    received plays to the end, then the phone speaks `text` events n, n+1, ... itself.
///
/// Every sentence the phone speaks is checked by the `SafetyFilter` first (rule 1). If the
/// filter removes everything and nothing else was heard, the "not sure" phrase is spoken.
final class AnswerPlayback {
    let language: AppLanguage
    let speakAloud: Bool
    private let audio: any AnswerAudioOutput
    private let voice: any AnswerVoiceOutput
    private let phrases: Phrases
    private let safety: SafetyFilter?
    private let fallbackDelay: Duration

    var questionID: String?
    /// Every sentence received, including error apologies.
    private(set) var sentences: [String] = []
    /// Only the `text` events, in order: the list `from_text_index` counts in.
    private(set) var textEvents: [String] = []
    private(set) var firstAudioAt: ContinuousClock.Instant?
    private(set) var gotServerAudio = false
    /// True once the phone's voice is responsible for the rest of the answer.
    private(set) var localVoice = false
    /// A newer question interrupted this answer: everything is ignored from now on.
    private(set) var isCancelled = false

    private var fallbackTimer: Task<Void, Never>?
    /// Mid-answer handover: waits for received audio to finish before the phone speaks.
    private var handoff: Task<Void, Never>?
    private var holdLocalSpeech = false
    /// Sentences waiting for the phone's voice, spoken one after another.
    private(set) var localQueue: [String] = []
    private var localSpeaker: Task<Void, Never>?
    private var spokeSomething = false

    init(language: AppLanguage, speakAloud: Bool, audio: any AnswerAudioOutput, voice: any AnswerVoiceOutput,
         phrases: Phrases, safety: SafetyFilter? = .bundled, fallbackDelay: Duration = .seconds(8)) {
        self.language = language
        self.speakAloud = speakAloud
        self.audio = audio
        self.voice = voice
        self.phrases = phrases
        self.safety = safety
        self.fallbackDelay = fallbackDelay
        audio.stop()
    }

    // MARK: - Events from the stream

    /// A sentence arrived. `isTextEvent` is false for error apologies, which are not counted
    /// by `from_text_index`.
    func receivedText(_ text: String, isTextEvent: Bool = true, forceLocal: Bool = false) {
        guard !isCancelled else { return }
        sentences.append(text)
        if isTextEvent { textEvents.append(text) }
        guard speakAloud else { return }
        if localVoice {
            localQueue.append(text)
            startLocalSpeaker()
        } else if forceLocal {
            useLocalVoiceForEverything()
        } else if !gotServerAudio, fallbackTimer == nil {
            // Give the server's voice a moment; if nothing comes, speak it ourselves.
            fallbackTimer = Task { [weak self, fallbackDelay] in
                try? await Task.sleep(for: fallbackDelay)
                guard let self, !Task.isCancelled, !self.gotServerAudio else { return }
                Log.speech.notice("No server audio in time: using the phone's voice")
                self.useLocalVoiceForEverything()
            }
        }
    }

    func receivedAudio(_ pcm: Data) {
        guard speakAloud, !localVoice, !isCancelled else { return }
        gotServerAudio = true
        fallbackTimer?.cancel()
        audio.enqueue(pcm)
        if firstAudioAt == nil {
            firstAudioAt = audio.firstAudioAt ?? .now
        }
    }

    /// `meta.tts == false`, the fallback timer fired, or the stream failed: the phone speaks
    /// every sentence and any server audio is stopped.
    func useLocalVoiceForEverything() {
        guard speakAloud, !localVoice, !isCancelled else { return }
        localVoice = true
        fallbackTimer?.cancel()
        audio.stop()
        localQueue.append(contentsOf: sentences)
        startLocalSpeaker()
    }

    /// `tts_unavailable`: keep the audio already received, then speak `text` events from
    /// `index` on with the phone's voice.
    func ttsUnavailable(fromTextIndex index: Int) {
        guard speakAloud, !localVoice, !isCancelled else { return }
        localVoice = true
        fallbackTimer?.cancel()
        let start = min(max(index, 0), textEvents.count)
        localQueue.append(contentsOf: textEvents[start...])
        holdLocalSpeech = true
        handoff = Task { [weak self, audio] in
            await audio.waitUntilDrained()
            guard let self, !self.isCancelled else { return }
            self.holdLocalSpeech = false
            self.startLocalSpeaker()
        }
    }

    /// Silences this answer for good (the caller also stops the shared player and voice).
    func cancel() {
        isCancelled = true
        fallbackTimer?.cancel()
        handoff?.cancel()
        localSpeaker?.cancel()
        localQueue.removeAll()
    }

    // MARK: - End of the answer

    /// Waits until everything has been spoken.
    func finish() async {
        fallbackTimer?.cancel()
        guard speakAloud, !isCancelled else { return }
        if !localVoice, !gotServerAudio, !sentences.isEmpty {
            useLocalVoiceForEverything() // the stream ended without any audio
        }
        if localVoice {
            await handoff?.value
            // Late sentences can arrive after the speaker drained: keep going until empty.
            repeat {
                startLocalSpeaker()
                await localSpeaker?.value
            } while !localQueue.isEmpty && !isCancelled
            // Every sentence was blocked and no audio was heard: say "not sure", not nothing.
            if !spokeSomething, !gotServerAudio, !sentences.isEmpty, !isCancelled {
                await voice.speakSentence(phrases.text(.notSure, language), language: language)
            }
        } else {
            await audio.waitUntilDrained()
        }
    }

    private func startLocalSpeaker() {
        guard localSpeaker == nil, !holdLocalSpeech, !isCancelled, !localQueue.isEmpty else { return }
        localSpeaker = Task { [weak self] in
            while let self, !self.isCancelled, !self.localQueue.isEmpty {
                let sentence = self.localQueue.removeFirst()
                // The phone re-checks every server sentence before speaking it (rule 1).
                let checked: String?
                if let safety = self.safety {
                    checked = safety.filter(sentence).text // nil = the sentence is blocked
                } else {
                    checked = sentence
                }
                guard let safe = checked else { continue }
                if self.firstAudioAt == nil { self.firstAudioAt = .now }
                self.spokeSomething = true
                await self.voice.speakSentence(safe, language: self.language)
            }
            self?.localSpeaker = nil
        }
    }
}
