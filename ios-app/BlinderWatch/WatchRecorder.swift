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

/// Keeps the app running for up to an hour after it was opened, with the wrist down, so door
/// warnings from the phone still reach the wrist (an extended runtime session; Info.plist
/// `WKBackgroundModes` = physical-therapy). It starts again whenever the app is opened.
final class AlertRuntime: NSObject, WKExtendedRuntimeSessionDelegate {
    private var session: WKExtendedRuntimeSession?
    nonisolated private static let log = Logger(subsystem: "edu.blinder.watch", category: "runtime")

    func start() {
        if let session, session.state == .running || session.state == .scheduled { return }
        let session = WKExtendedRuntimeSession()
        session.delegate = self
        session.start()
        self.session = session
    }

    nonisolated func extendedRuntimeSessionDidStart(_ extendedRuntimeSession: WKExtendedRuntimeSession) {}

    nonisolated func extendedRuntimeSessionWillExpire(_ extendedRuntimeSession: WKExtendedRuntimeSession) {}

    nonisolated func extendedRuntimeSession(_ extendedRuntimeSession: WKExtendedRuntimeSession,
                                            didInvalidateWith reason: WKExtendedRuntimeSessionInvalidationReason,
                                            error: (any Error)?) {
        Self.log.notice("Background alerts ended: reason \(reason.rawValue), \(error?.localizedDescription ?? "-", privacy: .public)")
    }
}
