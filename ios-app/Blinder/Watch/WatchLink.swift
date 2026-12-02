import Foundation
import UIKit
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
    /// The detection packet last looked at (its capture time), so each one is used once.
    private var lastPacketTime: Int64?
    private var lastAround: [WatchItem]?
    private var objectAlerts = ObjectAlertPolicy()

    /// The watch's view goes stale after `WatchStatusStore.staleAfter`; refresh well before.
    private static let refreshEvery: TimeInterval = 30

    init(model: AppModel) {
        self.model = model
        session = WCSession.isSupported() ? WCSession.default : nil
        super.init()
        let previous = model.stream.onDoorAlert
        model.stream.onDoorAlert = { [weak self] alert in
            previous?(alert)
            self?.doorAhead(alert)
        }
        // native-audio: sound alerts tap the wrist too (Blinder/Sound/).
        model.nativeAudio.onWatchSoundAlert = { [weak self] sound in self?.soundHeard(sound) }
        // Depth warnings tap the wrist through the existing categories (Depth/DepthWarnings.swift).
        let previousDepth = model.stream.onDepthWarning
        model.stream.onDepthWarning = { [weak self] warning in
            previousDepth?(warning)
            self?.depthAhead(warning)
        }
    }

    func activate() {
        guard let session else { return }
        session.delegate = self
        session.activate()
        UIDevice.current.isBatteryMonitoringEnabled = true
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.pushStatus()
                self.pushDetections()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    // MARK: - Status

    /// The phone's state as the watch sees it.
    static func status(signedIn: Bool, stream: StreamController.State, phase: AskCoordinator.Phase,
                       language: AppLanguage, doorWarnings: Bool, battery: Int? = nil, charging: Bool? = nil,
                       now: Date = Date()) -> WatchStatus {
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
                           language: language.rawValue, doorWarnings: doorWarnings, updatedAt: now,
                           battery: battery, charging: charging)
    }

    private var canTalk: Bool {
        guard let session else { return false }
        return session.activationState == .activated && session.isPaired && session.isWatchAppInstalled
    }

    private func pushStatus(force: Bool = false) {
        guard canTalk, let session else { return }
        let device = UIDevice.current
        // -1 when unknown (the simulator); rounded to 5 % so small changes don't resend.
        let battery = device.batteryLevel < 0 ? nil : Int((device.batteryLevel * 20).rounded()) * 5
        let charging = device.batteryState == .charging || device.batteryState == .full
        let status = Self.status(signedIn: model.isSignedIn, stream: model.stream.state, phase: model.ask.phase,
                                 language: model.settings.language, doorWarnings: model.settings.doorWarnings,
                                 battery: battery, charging: battery == nil ? nil : charging)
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

    // MARK: - What the camera sees

    /// Each new detection packet: the Digital Crown list (when it changed) and wrist alerts
    /// for things close and straight ahead.
    private func pushDetections() {
        guard canTalk, let session, session.isReachable else { return }
        guard let result = model.stream.detections, model.stream.isRunning else {
            if lastAround?.isEmpty == false {
                lastAround = []
                session.sendMessage(WatchMessage.around([]).dictionary, replyHandler: nil, errorHandler: nil)
            }
            return
        }
        guard result.packet.t != lastPacketTime else { return }
        lastPacketTime = result.packet.t

        let items = AroundList.items(result.packet, language: model.settings.language, vocabulary: .bundled,
                                     safety: SafetyFilter.bundled)
        if items != lastAround {
            lastAround = items
            session.sendMessage(WatchMessage.around(items).dictionary, replyHandler: nil, errorHandler: nil)
        }
        objectAlerts.optics = CameraOptics.current // distances from box sizes need the camera's view
        let depth = model.stream.lastDepth.flatMap { $0.packetTime == result.packet.t ? $0 : nil } // Depth/: same frame
        for object in objectAlerts.update(result.packet.items, at: Date(), depthMetres: { depth?.metres(to: $0) }) {
            session.sendMessage(WatchMessage.objectAhead(object).dictionary, replyHandler: nil, errorHandler: nil)
        }
    }

    // MARK: - Door warnings

    /// What the wrist gets for a door warning: three strong taps and the "Door ahead" screen, for
    /// the 2 m heads-up and again, at the same moment the phone speaks, for "Take care, door about
    /// one meter ahead." (the message every watch build knows). Nothing when door warnings are off.
    nonisolated static func message(for alert: DoorAlert, doorWarnings: Bool) -> WatchMessage? {
        doorWarnings ? .doorAhead : nil
    }

    private func doorAhead(_ alert: DoorAlert) {
        guard let message = Self.message(for: alert, doorWarnings: model.settings.doorWarnings),
              canTalk, let session, session.isReachable else { return }
        session.sendMessage(message.dictionary, replyHandler: nil) { error in
            Log.warnings.error("Door warning not sent to the watch: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Sound alerts (native-audio)

    /// A sound the phone recognised: the wrist taps at once, even while the phone is answering.
    private func soundHeard(_ sound: WatchSoundAlert) {
        guard canTalk, let session, session.isReachable else { return }
        session.sendMessage(WatchMessage.soundHeard(sound).dictionary, replyHandler: nil) { error in
            Log.warnings.error("Sound alert not sent to the watch: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Depth warnings (native-vision)

    private func depthAhead(_ warning: DepthWarning) {
        guard canTalk, let session, session.isReachable else { return }
        session.sendMessage(WatchMessage.objectAhead(DepthWarnings.watchObject(for: warning)).dictionary, replyHandler: nil, errorHandler: nil)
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
        case let .askQuick(id, question):
            start(id) { link in
                let answer = await link.model.ask.ask(question, speakAloud: true)
                return (question: question, answer: answer)
            }
        case .repeatLast:
            repeatLastAnswer()
        case let .setLanguage(code):
            if let language = AppLanguage(rawValue: code), language != model.settings.language {
                model.settings.language = language
                model.languageChanged()
                model.prefetchVoice()
                lastAround = nil // names in the new language
            }
            pushStatus(force: true)
        case let .setDoorWarnings(on):
            if on != model.settings.doorWarnings {
                model.settings.doorWarnings = on
                model.restartStream() // as the phone's own Settings switch does
            }
            pushStatus(force: true)
        case .cancel:
            stopQuestion()
        case .statusRequest:
            lastAround = nil // send the list again too
            pushStatus(force: true)
        case .status, .answer, .doorAhead, .around, .objectAhead, .soundHeard:
            break // phone → watch only
        }
    }

    /// The last answer again, in the phone's own voice (it runs the "safe" filter itself).
    private func repeatLastAnswer() {
        stopQuestion()
        let answer = model.ask.answer
        guard !answer.isEmpty else { return }
        let language = model.settings.language
        Task { _ = await model.voice.speak(answer, language: language) }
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
                _ = await model.voice.speak(text, language: language)
                return (question: "", answer: text)
            }
            guard !Task.isCancelled else { return nil }
            guard !question.isEmpty else {
                let text = L10n.string("I didn't hear a question. Please try again.", language)
                _ = await model.voice.speak(text, language: language)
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
