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
        VStack(spacing: 28) {
            Image(systemName: "pause.circle")
                .font(.system(size: 72, weight: .semibold))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            Text("Your Blinder plan has ended")
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
                .accessibilityIdentifier("plan.heading")

            ScrollView {
                VStack(spacing: 16) {
                    // swiftlint:disable:next line_length
                    Text("Blinder can't describe what's around you until the plan is restarted. Ask the family member who set it up to restart it on the Blinder website.")
                        .font(.title2)
                    if let notice = model.notice {
                        Text(notice)
                            .font(.body.bold())
                            .accessibilityIdentifier("plan.notice")
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            }

            Button(action: checkAgain) {
                Group {
                    if checking {
                        Text("Checking…")
                    } else {
                        Text("Try again")
                    }
                }
                .font(.title.bold())
                .frame(maxWidth: .infinity, minHeight: 72)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(.black)
            .disabled(checking)
            .accessibilityHint(Text("Checks whether the plan was restarted."))
            .accessibilityIdentifier("plan.retry")

            Button(action: signOut) {
                Text("Sign out")
                    .font(.title3)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .disabled(checking)
            .accessibilityIdentifier("plan.signOut")
        }
        .padding(24)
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
