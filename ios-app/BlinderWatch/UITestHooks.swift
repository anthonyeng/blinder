#if DEBUG
import Foundation
import WatchConnectivity

/// Hooks for the watch end-to-end test (BlinderWatchUITests, `scripts/watch-e2e.sh`). DEBUG only.
///
/// `-uiTestAskText "<question>"`: Siri can't be driven from a UI test, so the app asks this
/// question through the very call the "Ask Blinder" intent uses (`askBySiri`, which sends
/// `WatchMessage.askText` to the phone) and shows the answer it got back on screen.
extension WatchModel {
    func runUITestHooks() {
        let arguments = ProcessInfo.processInfo.arguments
        guard !uiTestAskStarted, let index = arguments.firstIndex(of: "-uiTestAskText"),
              arguments.indices.contains(index + 1) else { return }
        uiTestAskStarted = true
        let question = arguments[index + 1]
        Task {
            // Siri is usually invoked with the phone already reachable; wait for that first.
            for _ in 0..<100 where !WCSession.default.isReachable {
                try? await Task.sleep(for: .milliseconds(200))
            }
            uiTestSiriAnswer = await askBySiri(question)
        }
    }
}
#endif
