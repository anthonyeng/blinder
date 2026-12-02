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
        OnboardingScreen {
            BrandMark()
                .padding(.bottom, 28)

            OnboardingHeader(title: "Before you start", subtitle: nil)
                .padding(.bottom, 20)

            Text(notice)
                .font(.title3)
                .foregroundStyle(.white.opacity(0.85))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("disclaimer.text")
                .accessibilityFocused($noticeFocused)
        } actions: {
            Button(action: accept) {
                Text("Continue")
            }
            // A big target that is easy to find without sight: a third of the screen's height.
            .buttonStyle(PrimaryButtonStyle(minHeight: 180, font: .system(size: 40, weight: .bold), cornerRadius: 32))
            .accessibilityHint(model.isSignedIn
                ? Text("Starts the camera and the Ask button.")
                : Text("Then sign in or create your account."))
            .accessibilityIdentifier("disclaimer.continue")
        }
        .task {
            noticeFocused = true
            // VoiceOver reads the focused notice itself; otherwise the phone's voice reads it.
            if !UIAccessibility.isVoiceOverRunning {
                await model.voice.speak(notice, language: model.settings.language)
                // Read to the end: a "Hey Siri, open Blinder" that is waiting goes on from here.
                if !Task.isCancelled {
                    model.disclaimerReadAloud = true
                }
            }
        }
    }

    private func accept() {
        model.voice.stop()
        model.disclaimerAccepted = true
        Task { await model.startSession() }
    }
}
