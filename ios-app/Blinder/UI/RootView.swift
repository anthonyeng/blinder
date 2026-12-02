import SwiftUI

/// Disclaimer first (every launch), then signing in (when this phone is signed out), then
/// the main screen, or the plan screen when the plan for this account has ended.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    private var firstScreen: String {
        !model.disclaimerAccepted ? "disclaimer" : !model.isSignedIn ? "account" : model.planEnded ? "plan" : "main"
    }

    var body: some View {
        Group {
            if !model.disclaimerAccepted {
                DisclaimerView()
            } else if !model.isSignedIn {
                AccountView()
            } else if model.planEnded {
                PlanEndedView()
            } else {
                MainView()
                    .onAppear { LaunchTimeline.mark("main_ui") }
            }
        }
        // The first screen is up (launch timing, App/LaunchTimeline.swift).
        .onAppear { LaunchTimeline.mark("ui_ready", "screen=\(firstScreen)") }
        // Dark everywhere: yellow on black is the highest-contrast pairing for people with low
        // vision, and the camera screen is dark anyway, so the app reads as one thing.
        .preferredColorScheme(.dark)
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
