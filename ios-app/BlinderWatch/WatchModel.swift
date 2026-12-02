import Accessibility
import Foundation
import Observation
import os
import WatchConnectivity
import WatchKit
import WidgetKit

/// The watch app: a remote for Blinder on the iPhone.
///
/// Tap → record the question on the watch → send it to the phone → the phone transcribes it,
/// asks the server and speaks the answer (phone speaker or AirPods) → the answer text comes
/// back here. Door warnings and the phone's status arrive the same way.
@Observable
final class WatchModel: NSObject {
    static let shared = WatchModel()

    enum AskState: Equatable {
        case idle
        case recording
        /// Sent to the phone, waiting for the answer to question `id`.
        case waiting(UUID)
        /// Something went wrong; the text says what (in the phone's language).
        case failed(String)
    }

    private(set) var askState: AskState = .idle
    /// The phone's last status (nil: never heard from it).
    private(set) var status: WatchStatus?
    private(set) var lastQuestion = ""
    private(set) var lastAnswer = ""
    /// A full-screen alert ("Door ahead.", "Vehicle ahead."), shown for a few seconds.
    struct Banner: Equatable {
        let text: String
        let symbol: String
        let at: Date
    }

    private(set) var banner: Banner?
    /// What the phone's camera sees right now (the Digital Crown list).
    private(set) var around: [WatchItem] = []
    /// Which things tap the wrist (Settings on the watch). People are off at first: in a busy
    /// street they would tap all the time.
    var wristAlerts: Set<WatchObject> {
        didSet { UserDefaults.standard.set(wristAlerts.map(\.rawValue), forKey: Self.wristAlertsKey) }
    }

    private static let wristAlertsKey = "wristAlerts"
    #if DEBUG
    /// What the Siri path answered to the `-uiTestAskText` question (BlinderWatch/UITestHooks.swift).
    var uiTestSiriAnswer: String?
    @ObservationIgnored var uiTestAskStarted = false
    #endif

    /// The language of everything on the watch: the phone's.
    var language: String { WatchText.language(status?.language) }

    func text(_ phrase: WatchPhrase) -> String { WatchText.string(phrase, language) }

    /// The phone's status, if it is recent enough to trust.
    var freshStatus: WatchStatus? {
        guard let status, Date().timeIntervalSince(status.updatedAt) < WatchStatusStore.staleAfter else { return nil }
        return status
    }

    @ObservationIgnored private let session: WCSession? = WCSession.isSupported() ? WCSession.default : nil
    @ObservationIgnored private let recorder = WatchRecorder()
    @ObservationIgnored private let alerts = AlertRuntime()
    @ObservationIgnored private var activated = false
    @ObservationIgnored private var autoStop: Task<Void, Never>?
    @ObservationIgnored private var answerTimeout: Task<Void, Never>?
    /// The wrist already tapped for this answer (when the phone started speaking it).
    @ObservationIgnored private var tappedForAnswer = false
    /// Siri questions waiting for their answer, by question id.
    @ObservationIgnored private var siriWaiters: [UUID: CheckedContinuation<String, Never>] = [:]

    /// A question longer than this is sent as it is (and keeps the message small).
    static let maxQuestionSeconds: Double = 12
    /// The phone takes a few seconds to transcribe, search and answer; give up after this.
    static let answerTimeoutSeconds: Double = 40

    private static let log = Logger(subsystem: "edu.blinder.watch", category: "watch")

    override init() {
        let saved = UserDefaults.standard.stringArray(forKey: Self.wristAlertsKey)
        wristAlerts = saved.map { Set($0.compactMap(WatchObject.init(rawValue:))) }
            ?? Set(WatchObject.allCases).subtracting([.person])
        super.init()
    }

    func activate() {
        guard !activated, let session else { return }
        activated = true
        status = WatchStatusStore.load()
        session.delegate = self
        session.activate()
    }

    /// The app came to the front: ask the phone for fresh news, keep wrist alerts coming with the
    /// wrist down (AlertRuntime: started again every time, it lasts at most an hour).
    func becameActive() {
        activate()
        send(.statusRequest)
        alerts.start(appIsActive: true)
        #if DEBUG
        runUITestHooks()
        #endif
    }

    // MARK: - The big button

    /// Tap: start a question, or send the one being recorded. During an answer, a tap starts
    /// a new question (like the phone's button).
    func tap() {
        switch askState {
        case .idle, .failed, .waiting:
            Task { await startRecording() }
        case .recording:
            stopAndSend()
        }
    }

    private func startRecording() async {
        if case .waiting = askState { send(.cancel) }
        guard let status = freshStatus else {
            fail(.openPhone)
            return
        }
        guard status.signedIn else {
            fail(.signIn)
            return
        }
        // A new question silences whatever the phone is still saying.
        if status.phase == .speaking || status.phase == .thinking { send(.cancel) }
        guard await recorder.requestPermission() else {
            fail(.microphoneOff)
            return
        }
        do {
            try recorder.start()
        } catch {
            Self.log.error("Recording failed: \(error.localizedDescription, privacy: .public)")
            fail(.error)
            return
        }
        askState = .recording
        WKInterfaceDevice.current().play(.start)
        autoStop?.cancel()
        autoStop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.maxQuestionSeconds))
            guard !Task.isCancelled, let self, self.askState == .recording else { return }
            self.stopAndSend()
        }
    }

    private func stopAndSend() {
        autoStop?.cancel()
        guard let url = recorder.stop() else {
            askState = .idle
            return
        }
        WKInterfaceDevice.current().play(.stop)
        let id = UUID()
        waitForAnswer(id)
        sendRecording(id: id, url: url)
    }

    /// A ready-made question from its button: no recording, the phone asks and speaks the answer.
    func askQuick(_ phrase: WatchPhrase) {
        if case .recording = askState {
            autoStop?.cancel()
            _ = recorder.stop()
        }
        if case .waiting = askState { send(.cancel) }
        guard let status = freshStatus else {
            fail(.openPhone)
            return
        }
        guard status.signedIn else {
            fail(.signIn)
            return
        }
        let question = text(phrase)
        let id = UUID()
        WKInterfaceDevice.current().play(.click)
        waitForAnswer(id)
        lastQuestion = question
        send(.askQuick(id: id, question: question))
    }

    /// Settings → "Repeat the last answer": the phone says it again.
    func repeatLast() {
        WKInterfaceDevice.current().play(.click)
        send(.repeatLast)
    }

    func setLanguage(_ code: String) {
        send(.setLanguage(code))
    }

    func setDoorWarnings(_ on: Bool) {
        send(.setDoorWarnings(on))
    }

    private func waitForAnswer(_ id: UUID) {
        askState = .waiting(id)
        tappedForAnswer = false
        lastQuestion = ""
        lastAnswer = ""
        answerTimeout?.cancel()
        answerTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.answerTimeoutSeconds))
            guard !Task.isCancelled, let self, self.askState == .waiting(id) else { return }
            // Stop the phone too: an answer spoken after the watch gave up would surprise.
            self.send(.cancel)
            self.fail(.error)
        }
    }

    /// Short recordings go as message data (fast); long ones, or when the phone can't be
    /// reached right now, as a file transfer (queued, delivered when it can be).
    private func sendRecording(id: UUID, url: URL) {
        guard let session else { return }
        let metadata = [WatchAudioPacket.idKey: id.uuidString]
        if session.isReachable, let audio = try? Data(contentsOf: url), audio.count <= WatchAudioPacket.maxMessageBytes {
            session.sendMessageData(WatchAudioPacket.encode(id: id, audio: audio), replyHandler: nil) { _ in
                WCSession.default.transferFile(url, metadata: metadata)
            }
        } else {
            session.transferFile(url, metadata: metadata)
        }
    }

    private func fail(_ phrase: WatchPhrase) {
        let message = text(phrase)
        askState = .failed(message)
        WKInterfaceDevice.current().play(.failure)
        AccessibilityNotification.Announcement(message).post()
    }

    // MARK: - Siri on the watch

    /// "Hey Siri, ask Blinder": the question is text already; the answer comes back as text
    /// for Siri to read out (the phone stays quiet).
    func askBySiri(_ question: String) async -> String {
        activate()
        for _ in 0..<20 where session?.activationState != .activated {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let session, session.activationState == .activated, session.isReachable else {
            return text(.openPhone)
        }
        if let status = freshStatus, !status.signedIn {
            return text(.signIn)
        }
        let id = UUID()
        let fallback = text(.error)
        return await withCheckedContinuation { continuation in
            siriWaiters[id] = continuation
            session.sendMessage(WatchMessage.askText(id: id, question: question).dictionary, replyHandler: nil) { _ in
                Task { @MainActor in self.finishSiri(id, fallback) }
            }
            Task {
                try? await Task.sleep(for: .seconds(Self.answerTimeoutSeconds))
                self.finishSiri(id, fallback)
            }
        }
    }

    private func finishSiri(_ id: UUID, _ answer: String) {
        siriWaiters.removeValue(forKey: id)?.resume(returning: answer)
    }

    // MARK: - From the phone

    /// `queued`: it came through the transfer queue (sent while this app was not running), so it
    /// is old news: shown, but the wrist does not tap for it.
    private func handle(_ message: WatchMessage, queued: Bool = false) {
        switch message {
        case let .status(status):
            apply(status)
        case let .answer(id, question, answer):
            received(answer, question: question, for: id)
        case .doorAhead:
            alert(Banner(text: text(.doorAhead), symbol: "door.left.hand.open", at: Date()),
                  taps: queued ? [] : WatchHapticPattern.door, announce: false, kind: "door") // the phone says it aloud
        case let .around(items):
            around = items
        case let .objectAhead(object):
            guard wristAlerts.contains(object) else {
                Self.log.notice("watch.alert_ignored kind=\(object.rawValue, privacy: .public) reason=off_in_settings")
                return
            }
            alert(Banner(text: text(WatchText.alert(object)), symbol: Self.symbol(object), at: Date()),
                  taps: queued ? [] : Self.taps(object), announce: true, kind: object.rawValue) // the phone stays quiet for these
        case let .soundHeard(sound):
            // The phone says it aloud (when it is not answering): the wrist taps and shows it.
            alert(Banner(text: sound.text, symbol: sound.warning ? "exclamationmark.triangle.fill" : "ear", at: Date()),
                  taps: queued ? [] : WatchHapticPattern.sound(warning: sound.warning), announce: false, kind: "sound.\(sound.kind)")
        case .askText, .askQuick, .repeatLast, .setLanguage, .setDoorWarnings, .cancel, .statusRequest, .start:
            break // watch → phone only
        }
    }

    private func apply(_ new: WatchStatus) {
        let old = status
        status = new
        WatchStatusStore.save(new)
        // The phone streams: keep the app running with the wrist down so its alerts can tap
        // (only possible while this app is in front; AlertRuntime checks).
        if new.camera == .live { alerts.start() }
        // The complication only changes with the state; time stamps alone don't need a reload.
        if old.map({ !$0.sameState(as: new) }) ?? true {
            WidgetCenter.shared.reloadAllTimelines()
        }
        // The phone started speaking our answer: a tap on the wrist.
        if case .waiting = askState, new.phase == .speaking, !tappedForAnswer {
            tappedForAnswer = true
            WKInterfaceDevice.current().play(.success)
        }
    }

    private func received(_ answer: String, question: String, for id: UUID) {
        if siriWaiters[id] != nil {
            finishSiri(id, answer)
            return
        }
        guard askState == .waiting(id) else { return } // an older question: ignore
        answerTimeout?.cancel()
        lastQuestion = question
        lastAnswer = answer
        askState = .idle
        if !tappedForAnswer {
            WKInterfaceDevice.current().play(.success)
        }
    }

    /// A banner for a few seconds and a pattern of taps. Each thing has its own pattern, so it
    /// can be told apart without looking (Shared/WatchHaptics.swift): door = 3 strong taps,
    /// vehicle = 4 alternating strong ones...
    private func alert(_ new: Banner, taps: [WatchHaptic], announce: Bool, kind: String) {
        banner = new
        let state = WKApplication.shared().applicationState.rawValue // 0 active, 1 inactive, 2 background
        let line = "kind=\(kind) taps=\(taps.count) app_state=\(state) runtime=\(alerts.isRunning ? "on" : "off")"
        Self.log.notice("watch.alert_received \(line, privacy: .public)")
        if announce { AccessibilityNotification.Announcement(new.text).post() }
        Task { [weak self] in
            for (index, tap) in taps.enumerated() {
                if index > 0 { try? await Task.sleep(for: .milliseconds(WatchHapticPattern.gapMilliseconds)) }
                WKInterfaceDevice.current().play(tap.type)
            }
            try? await Task.sleep(for: .seconds(4))
            if self?.banner == new { self?.banner = nil }
        }
    }

    static func taps(_ object: WatchObject) -> [WatchHaptic] {
        WatchHapticPattern.object(object)
    }

    static func symbol(_ object: WatchObject) -> String {
        switch object {
        case .person: "figure.walk"
        case .car: "car.fill"
        case .bicycle: "bicycle"
        case .stairs: "figure.stairs"
        case .pole, .obstacle: "exclamationmark.triangle.fill"
        case .furniture: "chair.fill"
        }
    }

    /// Presses Continue on the phone's start screen (the phone starts the camera and Ask).
    func startPhone() {
        send(.start)
    }

    private func send(_ message: WatchMessage) {
        guard let session, session.activationState == .activated else { return }
        if session.isReachable {
            session.sendMessage(message.dictionary, replyHandler: nil, errorHandler: nil)
        } else if message != .statusRequest {
            session.transferUserInfo(message.dictionary)
        }
    }
}

// MARK: - WCSessionDelegate (called on a background queue)

extension WatchModel: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: (any Error)?) {
        let context = WatchMessage(dictionary: session.receivedApplicationContext)
        Task { @MainActor in
            if let context { self.handle(context) }
            self.send(.statusRequest)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let message = WatchMessage(dictionary: applicationContext) else { return }
        Task { @MainActor in self.handle(message) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let decoded = WatchMessage(dictionary: message) else { return }
        Task { @MainActor in self.handle(decoded) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard let decoded = WatchMessage(dictionary: userInfo) else { return }
        Task { @MainActor in self.handle(decoded, queued: true) }
    }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: (any Error)?) {
        try? FileManager.default.removeItem(at: fileTransfer.file.fileURL)
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        Task { @MainActor in self.send(.statusRequest) }
    }
}

/// The named taps of Shared/WatchHaptics.swift as the watch plays them.
extension WatchHaptic {
    var type: WKHapticType {
        switch self {
        case .notification: .notification
        case .directionUp: .directionUp
        case .directionDown: .directionDown
        case .success: .success
        case .failure: .failure
        case .retry: .retry
        case .start: .start
        case .stop: .stop
        case .click: .click
        }
    }
}
