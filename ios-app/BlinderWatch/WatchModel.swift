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
    /// While set, the screen shows "Door ahead".
    private(set) var doorAlertAt: Date?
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

    func activate() {
        guard !activated, let session else { return }
        activated = true
        status = WatchStatusStore.load()
        session.delegate = self
        session.activate()
    }

    /// The app came to the front: ask the phone for fresh news, keep door alerts coming.
    func becameActive() {
        activate()
        send(.statusRequest)
        alerts.start()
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
        askState = .waiting(id)
        tappedForAnswer = false
        lastQuestion = ""
        lastAnswer = ""
        sendRecording(id: id, url: url)
        answerTimeout?.cancel()
        answerTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.answerTimeoutSeconds))
            guard !Task.isCancelled, let self, self.askState == .waiting(id) else { return }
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

    private func handle(_ message: WatchMessage) {
        switch message {
        case let .status(status):
            apply(status)
        case let .answer(id, question, answer):
            received(answer, question: question, for: id)
        case .doorAhead:
            doorAhead()
        case .askText, .cancel, .statusRequest:
            break // watch → phone only
        }
    }

    private func apply(_ new: WatchStatus) {
        let old = status
        status = new
        WatchStatusStore.save(new)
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

    /// Three strong taps, like the phone's "door ahead" vibration. The phone says it aloud.
    private func doorAhead() {
        let at = Date()
        doorAlertAt = at
        Task { [weak self] in
            for index in 0..<3 {
                if index > 0 { try? await Task.sleep(for: .milliseconds(350)) }
                WKInterfaceDevice.current().play(.notification)
            }
            try? await Task.sleep(for: .seconds(4))
            if self?.doorAlertAt == at { self?.doorAlertAt = nil }
        }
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
        Task { @MainActor in self.handle(decoded) }
    }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: (any Error)?) {
        try? FileManager.default.removeItem(at: fileTransfer.file.fileURL)
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        Task { @MainActor in self.send(.statusRequest) }
    }
}
