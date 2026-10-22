import SwiftUI

/// Rule 7: Blinder is a helper, not a replacement for a white cane or a guide dog.
/// Shown at every start, read aloud (or by VoiceOver, which gets focus), one big button.
struct DisclaimerView: View {
    @Environment(AppModel.self) private var model
    @AccessibilityFocusState private var noticeFocused: Bool

    private var notice: String {
        model.phrases.text(.disclaimer, model.settings.language)
    }

    var body: some View {
        VStack(spacing: 28) {
            Image(systemName: "figure.walk.motion")
                .font(.system(size: 72, weight: .semibold))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            Text("Before you start")
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)

            ScrollView {
                Text(notice)
                    .font(.title2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("disclaimer.text")
                    .accessibilityFocused($noticeFocused)
            }

            Button(action: accept) {
                Text("Continue")
                    .font(.title.bold())
                    .frame(maxWidth: .infinity, minHeight: 72)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(.black)
            .accessibilityHint(model.isSignedIn
                ? Text("Starts the camera and the Ask button.")
                : Text("Then sign in or create your account."))
            .accessibilityIdentifier("disclaimer.continue")
        }
        .padding(24)
        .task {
            noticeFocused = true
            // VoiceOver reads the focused notice itself; otherwise the phone's voice reads it.
            if !UIAccessibility.isVoiceOverRunning {
                await model.voice.speak(notice, language: model.settings.language)
            }
        }
    }

    private func accept() {
        model.voice.stop()
        model.disclaimerAccepted = true
        Task { await model.startSession() }
    }
}
