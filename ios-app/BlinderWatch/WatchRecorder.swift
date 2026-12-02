import AVFoundation
import os
import WatchKit

/// Records the spoken question with the watch's microphone: AAC, 16 kHz mono (what speech
/// models expect, and small enough to send to the phone in one message).
final class WatchRecorder {
    enum RecorderError: Error {
        case couldNotStart
    }

    private var recorder: AVAudioRecorder?

    /// Recordings wait here until they reached the phone; older ones are cleared.
    static let directory = FileManager.default.temporaryDirectory.appending(path: "questions", directoryHint: .isDirectory)

    /// Shorter than this is a slip of the finger, not a question.
    private static let minimumSeconds: TimeInterval = 0.4

    func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func start() throws {
        stopRecorder()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        Self.removeOldRecordings()

        let url = Self.directory.appending(path: "\(UUID().uuidString).\(WatchAudioPacket.fileExtension)")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        let recorder = try AVAudioRecorder(url: url, settings: settings)
        guard recorder.record() else { throw RecorderError.couldNotStart }
        self.recorder = recorder
    }

    /// Stops and returns the recording, or nil when there is nothing worth sending.
    func stop() -> URL? {
        guard let recorder else { return nil }
        let seconds = recorder.currentTime
        let url = recorder.url
        stopRecorder()
        guard seconds >= Self.minimumSeconds else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return url
    }

    private func stopRecorder() {
        recorder?.stop()
        recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Recordings older than 10 minutes were delivered or never will be.
    private static func removeOldRecordings() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])) ?? []
        let cutoff = Date().addingTimeInterval(-600)
        for file in files {
            let created = (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            if created < cutoff { try? FileManager.default.removeItem(at: file) }
        }
    }
}

/// Keeps the app running for up to an hour after it was opened, with the wrist down, so wrist
/// alerts from the phone still arrive and tap (an extended runtime session; Info.plist
/// `WKBackgroundModes` = physical-therapy: runs in the background, may play haptics with the screen
/// off, at most 1 hour, and can only be STARTED while the app is active).
///
/// 12-02 (Watch SE: "the watch is not ringing"): the session was started once when the app opened
/// and never again: after its hour (or any invalidation) the app was suspended at wrist-down, the
/// phone found it unreachable and dropped every alert. Now it starts whenever the app becomes active
/// or the phone reports its camera live while the app is in front, and an ended session is started
/// again at once when the app is active, else the next time it is opened. Logs: `watch.runtime …`.
final class AlertRuntime: NSObject, WKExtendedRuntimeSessionDelegate {
    private var session: WKExtendedRuntimeSession?
    /// The last session ended while the app was not active: start one when it next is.
    private var needsRestart = false
    private var lastStartAt: Date?
    nonisolated private static let log = Logger(subsystem: "edu.blinder.watch", category: "runtime")

    /// The wrist can be tapped with the screen off right now.
    var isRunning: Bool { session?.state == .running }

    /// Starts a session unless one is running or starting. `appIsActive`: the caller knows the app
    /// is in front (a session can only start then); otherwise WKApplication is asked.
    func start(appIsActive: Bool? = nil) {
        if let session, session.state == .running || session.state == .scheduled { return }
        guard appIsActive ?? (WKApplication.shared().applicationState == .active) else { return }
        if needsRestart { Self.log.notice("watch.runtime restart") }
        needsRestart = false
        lastStartAt = Date()
        let session = WKExtendedRuntimeSession()
        session.delegate = self
        session.start()
        self.session = session
    }

    nonisolated func extendedRuntimeSessionDidStart(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        let expires = extendedRuntimeSession.expirationDate?.formatted(date: .omitted, time: .standard) ?? "-"
        Self.log.notice("watch.runtime started expires=\(expires, privacy: .public)")
    }

    nonisolated func extendedRuntimeSessionWillExpire(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        Self.log.notice("watch.runtime will_expire")
    }

    nonisolated func extendedRuntimeSession(_ extendedRuntimeSession: WKExtendedRuntimeSession,
                                            didInvalidateWith reason: WKExtendedRuntimeSessionInvalidationReason,
                                            error: (any Error)?) {
        let line = "reason=\(Self.name(reason)) error=\(error?.localizedDescription ?? "-")"
        Self.log.notice("watch.runtime invalidated \(line, privacy: .public)")
        Task { @MainActor in self.ended() }
    }

    /// The session ended: a new one at once if the app is in front (at most once a minute, so a
    /// session the system refuses does not loop), else when the app is next opened.
    private func ended() {
        session = nil
        needsRestart = true
        let active = WKApplication.shared().applicationState == .active
        if active, Date().timeIntervalSince(lastStartAt ?? .distantPast) > 60 {
            start(appIsActive: true)
        }
    }

    nonisolated private static func name(_ reason: WKExtendedRuntimeSessionInvalidationReason) -> String {
        switch reason {
        case .none: "none"
        case .sessionInProgress: "session_in_progress"
        case .expired: "expired"
        case .resignedFrontmost: "resigned_frontmost"
        case .suppressedBySystem: "suppressed_by_system"
        case .error: "error"
        @unknown default: "unknown_\(reason.rawValue)"
        }
    }
}
