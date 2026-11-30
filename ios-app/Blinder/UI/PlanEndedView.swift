import SwiftUI

/// The plan for this account has ended (the server answers 402): it was canceled and the time
/// already paid for, or the free trial, is over. The family member who set Blinder up restarts
/// it on the website. The phone stays signed in with the camera off. Coming back to the app
/// checks again, and so does the big button.
struct PlanEndedView: View {
    @Environment(AppModel.self) private var model
    @AccessibilityFocusState private var titleFocused: Bool
    @State private var checking = false

    var body: some View {
        OnboardingScreen {
            Image(systemName: "pause.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.orange)
                .frame(width: 88, height: 88)
                .background(.orange.opacity(0.16), in: .rect(cornerRadius: 20, style: .continuous))
                .accessibilityHidden(true)
                .padding(.bottom, 28)

            OnboardingHeader(title: "Your Blinder plan has ended", subtitle: nil)
                .accessibilityFocused($titleFocused)
                .accessibilityIdentifier("plan.heading")
                .padding(.bottom, 16)

            // swiftlint:disable:next line_length
            Text("Blinder can't describe what's around you until the plan is restarted. Ask the family member who set it up to restart it on the Blinder website.")
                .font(.title3)
                .foregroundStyle(.white.opacity(0.85))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            if let notice = model.notice {
                NoticeCard(text: notice)
                    .padding(.top, 20)
                    .accessibilityIdentifier("plan.notice")
            }
        } actions: {
            Button(action: checkAgain) {
                if checking {
                    Text("Checking…")
                } else {
                    Text("Try again")
                }
            }
            .buttonStyle(PrimaryButtonStyle(working: checking))
            .disabled(checking)
            .accessibilityHint(Text("Checks whether the plan was restarted."))
            .accessibilityIdentifier("plan.retry")

            Button(action: signOut) {
                Text("Sign out")
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(checking)
            .accessibilityIdentifier("plan.signOut")
        }
        .onAppear { titleFocused = true }
    }

    private func checkAgain() {
        checking = true
        Task {
            await model.checkPlanAgain()
            checking = false
        }
    }

    private func signOut() {
        Task { await model.signOut() }
    }
}
