import Darwin
import Foundation
import os
import Synchronization

/// How long the app takes to open, as `launch.*` lines with the milliseconds since the process
/// started (the kernel's start time, so dyld and the app's own setup count too).
///
/// Each line goes to the unified log (subsystem edu.blinder.app, category "launch"), as an
/// `os_signpost` event for Instruments, and to stderr, so it shows up in
/// `xcrun devicectl device process launch --console …` on a real iPhone (ios-app/README.md):
///
///     launch.ui_ready screen=disclaimer ms=412
///     launch.model_ready name=DoorYOLO ms=690 load_ms=270
///     launch.camera_ready ms=2950 since_continue_ms=380
///     launch.stream_ready transport=http ms=3400 since_continue_ms=830
nonisolated enum LaunchTimeline {
    private static let logger = Logger(subsystem: "edu.blinder.app", category: "launch")
    private static let signposter = OSSignposter(subsystem: "edu.blinder.app", category: "launch")
    /// Each `once` key is logged one time per launch (a later restart of the stream is not a launch).
    private static let logged = Mutex(Set<String>())
    /// When the person tapped Continue (the disclaimer is shown at every start, rule 7).
    private static let continuedAt = Mutex<Double?>(nil)
    /// When the camera first ran at this launch.
    private static let cameraReadyAt = Mutex<Double?>(nil)

    /// When the process started, in seconds since 1970 (falls back to the first use of this type).
    static let processStart: Double = kernelProcessStart() ?? Date().timeIntervalSince1970

    /// Milliseconds since the process started.
    static var elapsedMilliseconds: Int {
        Int(((Date().timeIntervalSince1970 - processStart) * 1000).rounded())
    }

    /// Logs `launch.<event> <fields> ms=<since start>` (plus `since_continue_ms` once Continue was
    /// tapped). With `once`, only the first call for that key in this launch is logged.
    static func mark(_ event: String, _ fields: String = "", once: Bool = true) {
        if once {
            let first = logged.withLock { $0.insert(event + fields).inserted }
            guard first else { return }
        }
        var line = "launch.\(event)"
        if !fields.isEmpty { line += " \(fields)" }
        line += " ms=\(elapsedMilliseconds)"
        if let continued = continuedAt.withLock({ $0 }) {
            line += " since_continue_ms=\(Int(((Date().timeIntervalSince1970 - continued) * 1000).rounded()))"
        }
        logger.notice("\(line, privacy: .public)")
        signposter.emitEvent("launch", "\(line, privacy: .public)")
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    /// The disclaimer's Continue: what the camera and the stream are timed from too.
    static func continued() {
        let first = continuedAt.withLock { value -> Bool in
            guard value == nil else { return false }
            value = Date().timeIntervalSince1970
            return true
        }
        if first { mark("continue") }
    }

    /// The camera runs (StreamController.startCamera).
    static func cameraReady() {
        cameraReadyAt.withLock { if $0 == nil { $0 = Date().timeIntervalSince1970 } }
        mark("camera_ready")
    }

    /// The camera has run for `seconds` at this launch: what can wait a moment (sound awareness's
    /// microphone engine and classifier) starts then, not in the same instant as the camera.
    static func cameraSettled(seconds: Double = 3) -> Bool {
        guard let at = cameraReadyAt.withLock({ $0 }) else { return false }
        return Date().timeIntervalSince1970 - at >= seconds
    }

    /// A model finished loading in the background (Detection/ModelStore.swift).
    static func modelReady(_ name: String, loadMilliseconds: Int) {
        mark("model_ready", "name=\(name) load_ms=\(loadMilliseconds)", once: false)
    }

    /// The kernel's record of when this process started (`kinfo_proc.kp_proc.p_starttime`).
    private static func kernelProcessStart() -> Double? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, u_int(name.count), &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        let seconds = Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
        return seconds > 0 ? seconds : nil
    }
}
