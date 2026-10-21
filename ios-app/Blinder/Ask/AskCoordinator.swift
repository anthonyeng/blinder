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
    private(set) var confidence: Double?
    private(set) var saidNotSure = false
    /// Which speech-to-text engine was used last (shown in Settings → Status).
    private(set) var speechEngine = ""

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let phrases: Phrases
    @ObservationIgnored private let voice: LocalVoice
    @ObservationIgnored private let feedback: WarningFeedback
    /// Returns the current API client (nil when the phone is not paired).
    @ObservationIgnored var apiProvider: () -> APIClient? = { nil }
    @ObservationIgnored private let sessionID: String
    @ObservationIgnored private let player = PCMStreamPlayer()
    @ObservationIgnored private var input: (any SpeechInput)?
    @ObservationIgnored private var currentAnswer: Task<String, Never>?


    init(settings: AppSettings, phrases: Phrases, voice: LocalVoice, feedback: WarningFeedback, sessionID: String) {
        self.settings = settings
        self.phrases = phrases
        self.voice = voice
        self.feedback = feedback
        self.sessionID = sessionID
    }

    var language: AppLanguage { settings.language }

    // MARK: - The big button

    /// Tap: start listening, or stop listening and ask. Also bound to the VoiceOver magic tap.
    func toggle() {
        switch phase {
        case .listening:
            Task { await finishListeningAndAsk() }
        case .thinking, .speaking:
            stopSpeaking()
            Task { await startListening() }
        case .idle, .failed:
            Task { await startListening() }
        }
    }

    func startListening() async {
        guard phase != .listening else { return }
        stopSpeaking()
        heard = ""
        feedback.listening()
        // With VoiceOver on, announce instead of speaking, so the two voices don't overlap.
        let listening = phrases.text(.listening, language)
        if UIAccessibility.isVoiceOverRunning {
            AccessibilityNotification.Announcement(listening).post()
        } else {
            await voice.speak(listening, language: language)
        }

        let input = await SpeechInputFactory.make(language: language, api: apiProvider)
        self.input = input
        speechEngine = input.engineName
        phase = .listening
        do {
            try await input.start { [weak self] partial in
                self?.heard = partial
            }
        } catch {
            fail(with: error)
        }
    }

    func finishListeningAndAsk() async {
        guard phase == .listening, let input else { return }
        let speechEnded = ContinuousClock.now
        phase = .thinking
        let question: String
        do {
            question = try await input.finish()
        } catch {
            fail(with: error)
            return
        }
        self.input = nil
        heard = question
        guard !question.isEmpty else {
            phase = .idle
            await voice.speak(L10n.string("I didn't hear a question. Please try again.", language), language: language)
            return
        }
        let sttTime = ContinuousClock.now - speechEnded
        _ = await ask(question, speakAloud: true, speechEnded: speechEnded, sttTime: sttTime)
    }

    func cancelListening() {
        input?.cancel()
        input = nil
        phase = .idle
    }

    // MARK: - Asking

    /// Asks a question and returns the answer text. Used by the button and by Siri
    /// (`speakAloud: false`: Siri reads the returned text itself).
    @discardableResult
    func ask(_ question: String, speakAloud: Bool, speechEnded: ContinuousClock.Instant? = nil,
             sttTime: Duration? = nil) async -> String {
        guard let api = apiProvider() else {
            let text = phrases.text(.error, language)
            answer = text
            if speakAloud { await voice.speak(text, language: language) }
            phase = .failed(APIError.notPaired.localizedDescription)
            return text
        }
        phase = .thinking
        heard = question
        answer = ""
        confidence = nil
        saidNotSure = false

        let run = AnswerPlayback(language: language, speakAloud: speakAloud, audio: player, voice: voice, phrases: phrases)
        let requestStarted = ContinuousClock.now
        let request = AskRequest(question: question, language: language.rawValue, sessionId: sessionID, audio: speakAloud)
        do {
            for try await event in api.ask(request) {
                handle(event, run: run)
            }
        } catch {
            Log.network.error("Ask failed: \(error.localizedDescription, privacy: .public)")
            if run.sentences.isEmpty {
                let text = phrases.text(.error, language)
                answer = text
                run.receivedText(text, isTextEvent: false, forceLocal: true)
            }
        }

        if speakAloud {
            phase = .speaking
            await run.finish()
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

    func stopSpeaking() {
        player.stop()
        voice.stop()
        if phase == .speaking { phase = .idle }
    }

    private func handle(_ event: AskEvent, run: AnswerPlayback) {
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
