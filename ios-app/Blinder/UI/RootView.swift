import SwiftUI

/// Disclaimer first (every launch), then signing in (when this phone is signed out), then
/// the main screen.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if !model.disclaimerAccepted {
                DisclaimerView()
            } else if !model.isSignedIn {
                AccountView()
            } else {
                MainView()
            }
        }
        // Blinder's own language setting wins over the phone's system language.
        .environment(\.locale, Locale(identifier: model.settings.language.rawValue))
        .environment(\.layoutDirection, model.settings.language.layoutDirection)
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                Task { await model.startSession() }
            case .background:
                // iOS stops the camera in the background anyway; release it cleanly.
                Task { await model.stopSession() }
            default:
                break
            }
        }
    }
}
