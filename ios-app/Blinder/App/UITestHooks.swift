#if DEBUG
import CoreGraphics
import Foundation

/// Hooks for the Apple Watch end-to-end test (`scripts/watch-e2e.sh`, BlinderWatchUITests).
/// That test runs on the watch simulator, so it cannot tap the phone: it relaunches the phone
/// app with these launch arguments and fires the door warning with a Darwin notification
/// (`xcrun simctl spawn <phone> notifyutil -p edu.blinder.uitest.doorAlert`). DEBUG builds only.
enum UITestHooks {
    /// Start past the disclaimer, as if Continue had been tapped.
    static var skipDisclaimer: Bool { ProcessInfo.processInfo.arguments.contains("-uiTestSkipDisclaimer") }
    /// The simulator has no camera: start the stream without one, so it reports "running".
    static var fakeCamera: Bool { ProcessInfo.processInfo.arguments.contains("-uiTestFakeCamera") }

    /// Questions recorded on the watch go straight to the server's speech-to-text: on the
    /// simulator, on-device recognition of a file never finishes (see RecordedQuestion).
    static var serverSTT: Bool { ProcessInfo.processInfo.arguments.contains("-uiTestServerSTT") }

    static let doorAlertNotification = "edu.blinder.uitest.doorAlert"
    private static weak var stream: StreamController?

    /// A Darwin notification → the same `onDoorAlert` the frame pipeline calls for a real door.
    static func listenForDoorAlerts(_ stream: StreamController) {
        guard self.stream == nil else { return }
        self.stream = stream
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), nil,
            { _, _, _, _, _ in
                Task { @MainActor in UITestHooks.fireDoorAlert() }
            },
            doorAlertNotification as CFString, nil, .deliverImmediately
        )
    }

    private static func fireDoorAlert() {
        let detection = DoorAlertPolicy.Detection(confidence: 0.9, box: CGRect(x: 0.3, y: 0.1, width: 0.4, height: 0.85))
        stream?.onDoorAlert?(DoorAlert(detection: detection, at: Date()))
    }
}
#endif
