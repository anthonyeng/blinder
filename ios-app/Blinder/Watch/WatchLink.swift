import Foundation
import WatchConnectivity

/// The iPhone's side of the Apple Watch app (WatchConnectivity).
///
/// - Keeps the watch told about the phone's state (signed in, camera live, answering).
/// - Takes questions from the wrist: a recording (the watch's microphone, transcribed here)
///   or text (Siri on the watch). The answer plays on the phone / AirPods like any other;
///   the watch gets the text.
/// - Passes door warnings on, so the wrist taps too.
///
/// The watch never talks to the server: the account token stays on the phone.
final class WatchLink: NSObject {
    private let model: AppModel
    private let session: WCSession?
    private var lastSent: WatchStatus?
    private var statusTask: Task<Void, Never>?
    /// The question from the watch being answered, so a newer one (or "cancel") can stop it.
    private var questionTask: Task<Void, Never>?
    private var currentQuestion: UUID?

    /// The watch's view goes stale after `WatchStatusStore.staleAfter`; refresh well before.
    private static let refreshEvery: TimeInterval = 30

    init(model: AppModel) {
        self.model = model
        session = WCSession.isSupported() ? WCSession.default : nil
        super.init()
        let previous = model.stream.onDoorAlert
        model.stream.onDoorAlert = { [weak self] alert in
            previous?(alert)
            self?.doorAhead()
        }
    }

    func activate() {
        guard let session else { return }
        session.delegate = self
        session.activate()
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.pushStatus()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    // MARK: - Status

    /// The phone's state as the watch sees it.
    static func status(signedIn: Bool, stream: StreamController.State, phase: AskCoordinator.Phase,
                       language: AppLanguage, doorWarnings: Bool, now: Date = Date()) -> WatchStatus {
        let camera: WatchStatus.Camera = switch stream {
        case .running: .live
        case .starting: .starting
        case .stopped: .off
        case .failed: .problem
        }
        let watchPhase: WatchStatus.Phase = switch phase {
        case .idle: .idle
        case .preparing, .listening: .listening
        case .thinking: .thinking
        case .speaking: .speaking
        case .failed: .failed
        }
        return WatchStatus(signedIn: signedIn, camera: signedIn ? camera : .off, phase: watchPhase,
                           language: language.rawValue, doorWarnings: doorWarnings, updatedAt: now)
    }

    private var canTalk: Bool {
        guard let session else { return false }
        return session.activationState == .activated && session.isPaired && session.isWatchAppInstalled
    }

    private func pushStatus(force: Bool = false) {
        guard canTalk, let session else { return }
        let status = Self.status(signedIn: model.isSignedIn, stream: model.stream.state, phase: model.ask.phase,
                                 language: model.settings.language, doorWarnings: model.settings.doorWarnings)
        if !force, let lastSent, lastSent.sameState(as: status),
           status.updatedAt.timeIntervalSince(lastSent.updatedAt) < Self.refreshEvery {
            return
        }
        lastSent = status
        let message = WatchMessage.status(status)
        do {
            try session.updateApplicationContext(message.dictionary)
        } catch {
            Log.network.error("Watch status not sent: \(error.localizedDescription, privacy: .public)")
        }
        if session.isReachable {
            session.sendMessage(message.dictionary, replyHandler: nil, errorHandler: nil)
        }
    }

    // MARK: - Door warnings

    private func doorAhead() {
        guard model.settings.doorWarnings, canTalk, let session, session.isReachable else { return }
        session.sendMessage(WatchMessage.doorAhead.dictionary, replyHandler: nil) { error in
            Log.warnings.error("Door warning not sent to the watch: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Questions from the watch

    private func handle(_ message: WatchMessage) {
        switch message {
        case let .askText(id, question):
            start(id) { link in
                // Siri on the watch reads the answer out itself: the phone stays quiet.
                let answer = await link.model.ask.ask(question, speakAloud: false)
                return (question: "", answer: answer)
            }
        case .cancel:
            stopQuestion()
        case .statusRequest:
            pushStatus(force: true)
        case .status, .answer, .doorAhead:
            break // phone → watch only
        }
    }

    /// A question spoken into the watch: transcribe it here, then ask as usual.
    private func handleRecording(id: UUID, fileURL: URL) {
        start(id) { link in
            defer { try? FileManager.default.removeItem(at: fileURL) }
            let model = link.model
            let language = model.settings.language
            let question: String
            do {
                let transcript = try await RecordedQuestion.transcribe(fileURL: fileURL, language: language) { [weak model] in
                    model?.api
                }
                question = transcript.text
                Log.speech.info("Watch question transcribed by \(transcript.engine, privacy: .public)")
            } catch {
                Log.speech.error("Watch question not transcribed: \(error.localizedDescription, privacy: .public)")
                let text = model.phrases.text(.error, language)
                await model.voice.speak(text, language: language)
                return (question: "", answer: text)
            }
            guard !Task.isCancelled else { return nil }
            guard !question.isEmpty else {
                let text = L10n.string("I didn't hear a question. Please try again.", language)
                await model.voice.speak(text, language: language)
                return (question: "", answer: text)
            }
            let answer = await model.ask.ask(question, speakAloud: true)
            return (question: question, answer: answer)
        }
    }

    /// Runs one question from the watch, replacing any earlier one, and sends its answer back.
    private func start(_ id: UUID, _ work: @escaping (WatchLink) async -> (question: String, answer: String)?) {
        stopQuestion()
        currentQuestion = id
        questionTask = Task { [weak self] in
            guard let self, let result = await work(self), !Task.isCancelled, self.currentQuestion == id else { return }
            self.currentQuestion = nil
            self.send(.answer(id: id, question: result.question, text: result.answer))
        }
    }

    private func stopQuestion() {
        questionTask?.cancel()
        questionTask = nil
        currentQuestion = nil
        model.ask.interrupt()
    }

    /// Right away when the watch app is open, otherwise queued until it next runs.
    private func send(_ message: WatchMessage) {
        guard canTalk, let session else { return }
        if session.isReachable {
            session.sendMessage(message.dictionary, replyHandler: nil) { _ in
                // The watch app closed in between: queue it instead.
                WCSession.default.transferUserInfo(message.dictionary)
            }
        } else {
            session.transferUserInfo(message.dictionary)
        }
    }
}

// MARK: - WCSessionDelegate (called on a background queue)

extension WatchLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: (any Error)?) {
        if let error {
            Log.network.error("Watch link not activated: \(error.localizedDescription, privacy: .public)")
        }
        Task { @MainActor in self.pushStatus(force: true) }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    /// The person switched to another watch: start again with the new one.
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.pushStatus(force: true) }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in self.pushStatus(force: true) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let decoded = WatchMessage(dictionary: message) else { return }
        Task { @MainActor in self.handle(decoded) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        replyHandler([:])
        guard let decoded = WatchMessage(dictionary: message) else { return }
        Task { @MainActor in self.handle(decoded) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard let decoded = WatchMessage(dictionary: userInfo) else { return }
        Task { @MainActor in self.handle(decoded) }
    }

    /// A short recording, sent as message data.
    nonisolated func session(_ session: WCSession, didReceiveMessageData messageData: Data) {
        guard let packet = WatchAudioPacket.decode(messageData),
              let url = Self.save(packet.audio) else { return }
        Task { @MainActor in self.handleRecording(id: packet.id, fileURL: url) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessageData messageData: Data,
                             replyHandler: @escaping (Data) -> Void) {
        replyHandler(Data())
        self.session(session, didReceiveMessageData: messageData)
    }

    /// A longer recording, sent as a file. The file is deleted when this returns: move it first.
    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let idString = file.metadata?[WatchAudioPacket.idKey] as? String, let id = UUID(uuidString: idString)
        else { return }
        let url = Self.newRecordingURL()
        do {
            try FileManager.default.moveItem(at: file.fileURL, to: url)
        } catch {
            Log.network.error("Watch recording not kept: \(error.localizedDescription, privacy: .public)")
            return
        }
        Task { @MainActor in self.handleRecording(id: id, fileURL: url) }
    }

    nonisolated private static func newRecordingURL() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "watch-question-\(UUID().uuidString).\(WatchAudioPacket.fileExtension)")
    }

    nonisolated private static func save(_ audio: Data) -> URL? {
        let url = newRecordingURL()
        do {
            try audio.write(to: url)
            return url
        } catch {
            return nil
        }
    }
}
