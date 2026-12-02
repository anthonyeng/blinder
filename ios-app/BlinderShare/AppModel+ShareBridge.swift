import Observation

/// The app's side of "Share → Blinder" (share build only, project-share.tmp.yml): keeps the shared
/// token, server address and language up to date for the Share extension (ShareBridge).
extension AppModel {
    func startShareBridge() {
        withObservationTracking {
            ShareBridge.publish(token: token, server: settings.serverAddress, language: settings.language.rawValue)
        } onChange: { [weak self] in
            Task { @MainActor in self?.startShareBridge() }
        }
    }
}
