import AVFoundation
import Observation
import UIKit

/// The question-and-answer loop: listen → transcribe → POST /api/ask → speak the answer.
///
/// Speaking is handled by `AnswerPlayback`: the server's ElevenLabs audio is played as it
/// arrives, and the phone's own voice takes over when that audio is missing or stops.
@Observable
final class AskCoordinator {
    enum Phase: Equatable {
        case idle
        /// Getting the microphone and the recognizer ready (and saying "Listening.").
        case preparing
        case listening
        case thinking
        case speaking
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    /// What the user said (live while listening).
    private(set) var heard = ""
    /// The last answer, as text.
    private(set) var answer = ""

    #if DEBUG
    /// Screenshots in the simulator: a fixed phase, question and answer.
    func showDemo(phase: Phase, heard: String, answer: String) {
        self.phase = phase
        self.heard = heard
        self.answer = answer
    }
    #endif
    private(set) var confidence: Double?
    private(set) var saidNotSure = false
    /// Which speech-to-text engine was used last (shown in Settings → Status).
    private(set) var speechEngine = ""

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let phrases: Phrases
    @ObservationIgnored private let voice: LocalVoice
    @ObservationIgnored private let feedback: WarningFeedback
    /// Returns the current API client (nil when the phone is signed out).
    @ObservationIgnored var apiProvider: () -> APIClient? = { nil }
    /// The phone's own model, used when the server can't be reached (Ask/Offline/).
    @ObservationIgnored var offline: OfflineDescriber?
    /// Sees every spoken question first; returns true when it took it (a call for help, or
    /// "I'm OK" during an alert: Safety/DangerMonitor), and then Claude is not asked.
    @ObservationIgnored var intercept: ((String) -> Bool)?
    /// feat/native-narration: told when everything is stopped for a new question, so a photo being
    /// described (Photos/PhotoDescriber) goes quiet too.
    @ObservationIgnored var onInterrupt: (() -> Void)?
    /// Native vision (NativeVision/NativeVisionAnswers): sees each spoken question after `intercept` and
    /// returns the work that answers it on the phone (pointing, reading, barcodes), or nil for the server.
    @ObservationIgnored var localAnswer: ((String, AppLanguage) -> ((AskCoordinator) async -> Void)?)?
    @ObservationIgnored private let sessionID: String
    @ObservationIgnored private let player = PCMStreamPlayer()
    /// Fixed phrases in the answers' voice ("Blinder is ready."): Speech/PhraseVoice.swift.
    @ObservationIgnored private let phraseVoice: PhraseVoice
    @ObservationIgnored private var input: (any SpeechInput)?
    /// The listen-or-ask task started by the button, so a new question can cancel it.
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    /// The answer being spoken, so a new question can silence it.
    @ObservationIgnored private var activePlayback: AnswerPlayback?
    /// The user let go while listening was still starting up: stop as soon as it has started.
    @ObservationIgnored private var stopRequested = false

    init(settings: AppSettings, phrases: Phrases, voice: LocalVoice, feedback: WarningFeedback, sessionID: String) {
        self.settings = settings
        self.phrases = phrases
        self.voice = voice
        self.feedback = feedback
        self.sessionID = sessionID
        phraseVoice = PhraseVoice(phrases: phrases, clips: ClipPlayer(), voice: voice)
    }

    var language: AppLanguage { settings.language }

    // native-color: on-phone answers (NativeVision/) appear in the conversation card like the server's,
    // and the light detector's tone goes quiet while Blinder listens or speaks.
    func showLocalAnswer(_ text: String, for question: String) {
        heard = question
        answer = text
    }

    var isBusy: Bool { [.preparing, .listening, .speaking].contains(phase) }

    // MARK: - The big button

    /// Tap: start listening, or stop listening and ask. Also bound to the VoiceOver magic tap.
    func toggle() {
        switch phase {
        case .preparing, .listening:
            endListening()
        case .idle, .failed, .thinking, .speaking:
            beginListening()
        }
    }

    /// Starts a new question, interrupting whatever Blinder was saying or waiting for.
    func beginListening() {
        interrupt()
        stopRequested = false
        activeTask = Task { await listen() }
    }

    /// Ends the question and sends it. During start-up (a very quick tap or press) it ends
    /// as soon as listening has really started.
    func endListening() {
        switch phase {
        case .listening:
            activeTask = Task { await finishListeningAndAsk() }
        case .preparing:
            stopRequested = true
        default:
            break
        }
    }

    /// Stops everything at once: the microphone, the answer stream, server audio and the
    /// phone's voice. Late events from the old answer are ignored.
    func interrupt() {
        activeTask?.cancel()
        activeTask = nil
        activePlayback?.cancel()
        activePlayback = nil
        input?.cancel()
        input = nil
        player.stop()
        voice.stop()
        phraseVoice.stop()
        phase = .idle
        onInterrupt?() // feat/native-narration
    }

    private func listen() async {
        phase = .preparing
        heard = ""
        feedback.listening()
        // With VoiceOver on, announce instead of speaking, so the two voices don't overlap.
        let listening = phrases.text(.listening, language)
        if UIAccessibility.isVoiceOverRunning {
            AccessibilityNotification.Announcement(listening).post()
        } else {
            await voice.speak(listening, language: language)
        }
        guard !Task.isCancelled else { return }

        let input = await SpeechInputFactory.make(language: language, api: apiProvider)
        guard !Task.isCancelled else { return }
        self.input = input
        speechEngine = input.engineName
        do {
            try await input.start { [weak self] partial in
                self?.heard = partial
            }
        } catch {
            fail(with: error)
            return
        }
        guard !Task.isCancelled else {
            input.cancel()
            return
        }
        phase = .listening
        if stopRequested {
            stopRequested = false
            await finishListeningAndAsk()
        }
    }

    private func finishListeningAndAsk() async {
        guard phase == .listening, let input else { return }
        let speechEnded = ContinuousClock.now
        phase = .thinking
        self.input = nil
        let question: String
        do {
            question = try await input.finish()
        } catch {
            fail(with: error)
            return
        }
        guard !Task.isCancelled else { return }
        heard = question
        guard !question.isEmpty else {
            phase = .idle
            await voice.speak(L10n.string("I didn't hear a question. Please try again.", language), language: language)
            return
        }
        if intercept?(question) == true {
            if phase == .thinking { phase = .idle }
            return
        }
        if let local = localAnswer?(question, language) { // Native vision: answered on the phone
            await local(self) // runs as this question's task: a new question cancels it
            if phase == .thinking { phase = .idle }
            return
        }
        let sttTime = ContinuousClock.now - speechEnded
        _ = await ask(question, speakAloud: true, speechEnded: speechEnded, sttTime: sttTime)
    }

    // MARK: - Native vision answers (NativeVision/)

    /// Speaks an answer made on the phone, in the phone's voice (each sentence through the "safe"
    /// filter), shown on screen like the server's. `final: false` keeps Blinder "thinking" afterwards
    /// ("Hold still." before the second look).
    func speakLocal(_ speech: [LocalSpeech], final: Bool = true) async {
        guard !Task.isCancelled, !speech.isEmpty else { return }
        answer = speech.map(\.text).joined(separator: " ")
        phase = .speaking
        for part in speech {
            _ = await voice.speak(part.text, language: part.language, notSureFallback: phrases.text(.notSure, language))
            guard !Task.isCancelled else { return }
        }
        phase = final ? .idle : .thinking
        answer = Self.filteredForDisplay(answer, phrases: phrases, language: language)
    }

    // MARK: - Fixed phrases

    /// Says a fixed phrase ("Blinder is ready.") in the voice the answers are spoken in: the
    /// server's ElevenLabs clip, or the phone's own voice when the server has none (204) or can't
    /// be reached. A new question interrupts it like an answer.
    func sayPhrase(_ key: Phrases.Key) async {
        await phraseVoice.say(key, language: language, api: apiProvider())
    }

    // MARK: - Asking

    /// Asks a question and returns the answer text. Used by the button, by Siri on the phone
    /// (spoken here) and by the watch (`speakAloud: false`: Siri on the watch reads the text).
    @discardableResult
    func ask(_ question: String, speakAloud: Bool, speechEnded: ContinuousClock.Instant? = nil,
             sttTime: Duration? = nil) async -> String {
        guard let api = apiProvider() else {
            let text = phrases.text(.error, language)
            answer = text
            if speakAloud { await voice.speak(text, language: language) }
            phase = .failed(APIError.signedOut.localizedDescription)
            return text
        }
        phase = .thinking
        heard = question
        answer = ""
        confidence = nil
        saidNotSure = false

        let run = AnswerPlayback(language: language, speakAloud: speakAloud, audio: player, voice: voice, phrases: phrases)
        activePlayback = run
        defer {
            if activePlayback === run { activePlayback = nil }
        }
        let requestStarted = ContinuousClock.now
        let request = AskRequest(question: question, language: language.rawValue, sessionId: sessionID, audio: speakAloud)
        do {
            if offline?.skipsServer == true { throw URLError(.notConnectedToInternet) } // offline: no server
            for try await event in api.ask(request) {
                if case let .error(code, _) = event, run.sentences.isEmpty,
                   OfflineFallback.afterServerError(code: code, modelReady: offline?.isReady == true) {
                    throw URLError(.cannotLoadFromNetwork) // Claude is down: the phone answers instead
                }
                handle(event, run: run)
            }
        } catch {
            Log.network.error("Ask failed: \(error.localizedDescription, privacy: .public)")
            if run.sentences.isEmpty, !run.isCancelled, let offline,
               OfflineFallback.afterFailure(error, modelReady: offline.isReady) {
                let text = await offline.answer(language: language)
                if !run.isCancelled {
                    answer = text
                    run.receivedText(text, isTextEvent: false, forceLocal: true)
                }
            } else if run.sentences.isEmpty, !run.isCancelled {
                let text = phrases.text(.error, language)
                answer = text
                run.receivedText(text, isTextEvent: false, forceLocal: true)
            }
        }
        // A new question interrupted this one: say nothing more, leave the phase alone.
        guard !Task.isCancelled, !run.isCancelled else { return answer }

        if speakAloud {
            phase = .speaking
            await run.finish()
            guard !run.isCancelled else { return answer }
        }
        phase = .idle
        answer = Self.filteredForDisplay(answer, phrases: phrases, language: language)

        if let questionID = run.questionID, let firstAudio = run.firstAudioAt {
            let timing = ClientTiming(
                speechEndToFirstAudioMs: speechEnded.map { Self.milliseconds(firstAudio - $0) },
                requestToFirstAudioMs: Self.milliseconds(firstAudio - requestStarted),
                sttMs: sttTime.map(Self.milliseconds)
            )
            Task { try? await api.sendClientTiming(questionID: questionID, timing: timing) }
        }
        return answer
    }

    private func handle(_ event: AskEvent, run: AnswerPlayback) {
        guard !run.isCancelled else { return }
        switch event {
        case let .meta(meta):
            run.questionID = meta.questionId
            confidence = meta.confidence
            saidNotSure = meta.saidNotSure
            if !meta.tts { run.useLocalVoiceForEverything() }
            if meta.saidNotSure { feedback.answerReady() }
        case let .text(text):
            answer = answer.isEmpty ? text : answer + " " + text
            if phase == .thinking { phase = .speaking }
            run.receivedText(text)
        case let .audio(audio):
            run.receivedAudio(audio.data)
        case let .error(code, text):
            Log.network.error("Server error \(code, privacy: .public)")
            answer = text
            run.receivedText(text, isTextEvent: false)
        case let .ttsUnavailable(index):
            Log.speech.notice("Server voice failed from sentence \(index): the phone takes over")
            run.ttsUnavailable(fromTextIndex: index)
        case let .done(done):
            if !done.answer.isEmpty { answer = done.answer }
        case .unknown:
            break
        }
    }

    private func fail(with error: any Error) {
        input?.cancel()
        input = nil
        phase = .failed(error.localizedDescription)
        AccessibilityNotification.Announcement(error.localizedDescription).post()
    }

    /// The answer as shown on screen — filtered like spoken text.
    static func filteredForDisplay(_ text: String, phrases: Phrases, language: AppLanguage) -> String {
        guard let filter = SafetyFilter.bundled else { return text }
        return filter.filter(text).text ?? phrases.text(.notSure, language)
    }

    static func milliseconds(_ duration: Duration) -> Int {
        let parts = duration.components
        return Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
    }
}
