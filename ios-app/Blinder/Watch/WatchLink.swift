// swiftlint:disable file_length
import Foundation
import UIKit
import UserNotifications
import WatchConnectivity

/// The iPhone's side of the Apple Watch app (WatchConnectivity).
///
/// - Keeps the watch told about the phone's state (signed in, camera live, answering).
/// - Takes questions from the wrist: a recording (the watch's microphone, transcribed here)
///   or text (Siri on the watch). The answer plays on the phone / AirPods like any other;
///   the watch gets the text.
/// - Passes door warnings on, so the wrist taps too.
///
/// Every wrist alert (door, things ahead, depth, sounds) goes through `deliver`: a WatchConnectivity
/// message when the watch app runs, else a notification on the phone for urgent ones (iOS shows it
/// on the watch when the phone is locked) or the queue for everyday sounds (WatchAlertRoute.swift).
/// Each one is logged: `watch.alert_sent` or `watch.alert_dropped reason=… fallback=…`.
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
    /// The person allowed Blinder's notifications (the fallback when the watch app is closed).
    private var notificationsAllowed = false
    private var askedForNotifications = false
    private var lastReachable: Bool?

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
        wireObstacleTaps() // "something right in front of you" (Warnings/ObstacleAhead.swift)
    }

    func activate() {
        guard let session else { return }
        session.delegate = self
        session.activate()
        UIDevice.current.isBatteryMonitoringEnabled = true
        // Wrist alerts that fall back to a notification are not shown while Blinder is in front.
        UNUserNotificationCenter.current().delegate = self
        refreshNotificationPermission()
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.refreshConnection()
                self.pushStatus()
                self.pushDetections()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    // MARK: - The link, as Settings and the alert routes see it

    private var link: WatchAlertRoute.Link {
        guard let session, session.activationState == .activated else { return .none }
        return WatchAlertRoute.Link(activated: true, paired: session.isPaired,
                                    watchAppInstalled: session.isWatchAppInstalled, reachable: session.isReachable)
    }

    /// Settings → Apple Watch, the reachability log line, and the notification permission (asked
    /// once, only when there is a watch with Blinder on it).
    private func refreshConnection() {
        let now = self.link
        WatchConnectionState.shared.update(WatchConnection(now))
        if now.activated, now.reachable != lastReachable {
            lastReachable = now.reachable
            let line = "reachable=\(now.reachable) paired=\(now.paired) installed=\(now.watchAppInstalled)"
            Log.warnings.notice("watch.link \(line, privacy: .public)")
        }
        if now.paired, now.watchAppInstalled { askForNotificationsOnce() }
    }

    private func refreshNotificationPermission() {
        // @Sendable: these callbacks come on a background queue, never on the main actor.
        UNUserNotificationCenter.current().getNotificationSettings { @Sendable [weak self] settings in
            let allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            Task { @MainActor in self?.notificationsAllowed = allowed }
        }
    }

    private func askForNotificationsOnce() {
        guard !askedForNotifications else { return }
        askedForNotifications = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { @Sendable [weak self] granted, error in
            if let error {
                Log.warnings.error("watch.notifications request failed: \(error.localizedDescription, privacy: .public)")
            }
            Log.warnings.notice("watch.notifications allowed=\(granted, privacy: .public)")
            Task { @MainActor in self?.notificationsAllowed = granted }
        }
    }

    // MARK: - Wrist alerts

    /// One wrist alert: a message when the watch app runs, else a notification on the phone
    /// (urgent) or the queue (everyday sounds), or nothing — and a log line either way.
    /// `text` is the alert's sentence in the phone's language, for the notification.
    private func deliver(_ message: WatchMessage, kind: WatchAlertKind, text: String, sendFailed: Bool = false) {
        let route = WatchAlertRoute.decide(link, urgent: kind.isUrgent, notificationsAllowed: notificationsAllowed,
                                           sendFailed: sendFailed)
        switch route {
        case .send:
            guard let session else { return }
            Log.warnings.notice("watch.alert_sent kind=\(kind.logName, privacy: .public) route=message")
            session.sendMessage(message.dictionary, replyHandler: nil) { @Sendable [weak self] error in
                let description = error.localizedDescription
                Task { @MainActor in
                    let line = "kind=\(kind.logName) error=\(description)"
                    Log.warnings.notice("watch.alert_send_failed \(line, privacy: .public)")
                    self?.deliver(message, kind: kind, text: text, sendFailed: true)
                }
            }
        case let .notify(reason), let .queue(reason), let .drop(reason):
            let allowed = notificationsAllowed ? "on" : "off"
            let line = "kind=\(kind.logName) reason=\(reason.rawValue) fallback=\(route.fallbackName) notifications=\(allowed)"
            Log.warnings.notice("watch.alert_dropped \(line, privacy: .public)")
            if case .notify = route { postNotification(kind: kind, text: text) }
            if case .queue = route { session?.transferUserInfo(message.dictionary) }
        }
    }

    /// The fallback for a closed watch app: a notification on the phone. iOS shows it on the
    /// watch, with its tap, when the phone is locked; while Blinder is in front it is not shown
    /// (`willPresent` below) — the phone has already spoken or vibrated.
    private func postNotification(kind: WatchAlertKind, text: String) {
        let content = UNMutableNotificationContent()
        content.title = "Blinder"
        content.body = text
        content.sound = .default
        content.threadIdentifier = "blinder.wrist"
        let request = UNNotificationRequest(identifier: kind.notificationID, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { @Sendable error in
            if let error {
                Log.warnings.error("watch.notification not added: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private var language: String { model.settings.language.rawValue }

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
        var status = Self.status(signedIn: model.isSignedIn, stream: model.stream.state, phase: model.ask.phase,
                                 language: model.settings.language, doorWarnings: model.settings.doorWarnings,
                                 battery: battery, charging: battery == nil ? nil : charging)
        status.waitingToStart = !model.disclaimerAccepted // the watch shows a big Start button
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
    /// The Digital Crown list only goes to a running watch app; the wrist alerts are decided even
    /// when it is closed (12-02: they were dropped silently), so `deliver` can fall back.
    private func pushDetections() {
        guard canTalk, let session else { return }
        let reachable = session.isReachable
        guard let result = model.stream.detections, model.stream.isRunning else {
            if reachable, lastAround?.isEmpty == false {
                lastAround = []
                session.sendMessage(WatchMessage.around([]).dictionary, replyHandler: nil, errorHandler: nil)
            }
            return
        }
        guard result.packet.t != lastPacketTime else { return }
        lastPacketTime = result.packet.t

        if reachable {
            let items = AroundList.items(result.packet, language: model.settings.language, vocabulary: .bundled,
                                         safety: SafetyFilter.bundled)
            if items != lastAround {
                lastAround = items
                session.sendMessage(WatchMessage.around(items).dictionary, replyHandler: nil, errorHandler: nil)
            }
        } else {
            lastAround = nil // the whole list again when the watch app is back
        }
        objectAlerts.optics = CameraOptics.current // distances from box sizes need the camera's view
        let depth = model.stream.lastDepth.flatMap { $0.packetTime == result.packet.t ? $0 : nil } // Depth/: same frame
        for object in objectAlerts.update(result.packet.items, at: Date(), depthMetres: { depth?.metres(to: $0) }) {
            deliver(.objectAhead(object), kind: .object(object), text: WatchText.string(WatchText.alert(object), language))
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
        guard let message = Self.message(for: alert, doorWarnings: model.settings.doorWarnings) else { return }
        deliver(message, kind: .door, text: WatchText.string(.doorAhead, language))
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
        case .start:
            model.acceptDisclaimer() // as the phone's own Continue button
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
        Task { @MainActor in
            self.refreshConnection()
            self.pushStatus(force: true)
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    /// The person switched to another watch: start again with the new one.
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.refreshConnection()
            self.pushStatus(force: true)
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.refreshConnection()
            self.pushStatus(force: true)
        }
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

// MARK: - UNUserNotificationCenterDelegate

extension WatchLink: UNUserNotificationCenterDelegate {
    /// A wrist alert's fallback notification while Blinder is in front: not shown (the phone has
    /// already spoken or vibrated; iOS only passes notifications to the watch while the phone is locked).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        notification.request.identifier.hasPrefix(WatchAlertKind.notificationPrefix) ? [] : [.banner, .list, .sound]
    }
}

// MARK: - Depth warnings (native-vision), outside the class body (its length limit)

extension WatchLink {
    func depthAhead(_ warning: DepthWarning) {
        let object = DepthWarnings.watchObject(for: warning)
        deliver(.objectAhead(object), kind: .depth(object), text: WatchText.string(WatchText.alert(object), language))
    }
}

// MARK: - Something right in front of you (Warnings/ObstacleAhead.swift)

extension WatchLink {
    /// Taps the wrist at once, as an obstacle, after the phone's own handler.
    func wireObstacleTaps() {
        let previous = model.stream.onObstacleAhead
        model.stream.onObstacleAhead = { [weak self] metres in
            previous?(metres)
            self?.obstacleAhead()
        }
    }

    /// The wrist taps as for an obstacle ahead; never during an SOS or "Are you OK?".
    func obstacleAhead() {
        guard model.danger.phase == .idle else { return }
        let alert = Self.obstacleAlert()
        deliver(alert.message, kind: alert.kind, text: WatchText.string(WatchText.alert(.obstacle), language))
    }

    /// The wrist alert for both obstacle rules (the lens and the close blank surface): the obstacle
    /// kind, so the watch taps strongly and shows "Obstacle ahead." (`watch.alert_sent kind=object.obstacle`).
    nonisolated static func obstacleAlert() -> (message: WatchMessage, kind: WatchAlertKind) {
        (.objectAhead(.obstacle), .object(.obstacle))
    }
}

// MARK: - Sound alerts (native-audio), outside the class body (its length limit)

extension WatchLink {
    /// A sound the phone recognised: the wrist taps at once, even while the phone is answering.
    func soundHeard(_ sound: WatchSoundAlert) {
        deliver(.soundHeard(sound), kind: .sound(kind: sound.kind, warning: sound.warning), text: sound.text)
    }
}
