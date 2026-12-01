import SwiftUI

/// Covers the main screen while a danger alert is under way (Safety/DangerMonitor):
///
/// - "Are you OK?" (after a fall, or 15 minutes without moving): a tap anywhere means OK;
/// - "Alerting your family…" and "Family alerted": a double tap anywhere cancels.
///
/// The whole screen is one target, so it can be found without looking. VoiceOver: one element
/// that keeps the focus (modal); a double tap or the magic tap is the same as the tap above.
struct DangerOverlay: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let phase = model.danger.phase
        if phase != .idle {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                card(phase, now: context.date)
            }
            .contentShape(.rect)
            .onTapGesture(count: 2) { model.danger.personIsOK() }
            .onTapGesture {
                if case .checkingIn = model.danger.phase { model.danger.personIsOK() }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title(phase))
            .accessibilityHint(subtitle(phase))
            .accessibilityAddTraits([.isModal, .isButton])
            .accessibilityAction { model.danger.personIsOK() }
            .accessibilityAction(.magicTap) { model.danger.personIsOK() }
            .accessibilityIdentifier("main.danger")
            .transition(.opacity)
        }
    }

    private func card(_ phase: DangerMonitor.Phase, now: Date) -> some View {
        VStack(spacing: 20) {
            Image(systemName: symbol(phase))
                .font(.system(size: 64, weight: .bold))
                .symbolEffect(.pulse)
                .accessibilityHidden(true)  // the whole card is one element with its own label
            title(phase)
                .font(.largeTitle.weight(.bold))
            subtitle(phase)
                .font(.title3.weight(.medium))
            if let deadline = deadline(phase) {
                Text(verbatim: "\(max(0, Int(deadline.timeIntervalSince(now).rounded(.up))))")
                    .font(.system(size: 64, weight: .heavy).monospacedDigit())
            }
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(.white)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background((isCheckIn(phase) ? Color.orange : Color.red).opacity(0.94).ignoresSafeArea())
    }

    private func isCheckIn(_ phase: DangerMonitor.Phase) -> Bool {
        if case .checkingIn = phase { return true }
        return false
    }

    private func deadline(_ phase: DangerMonitor.Phase) -> Date? {
        switch phase {
        case let .checkingIn(_, deadline): deadline
        case let .alerted(_, cancelUntil): cancelUntil
        case .idle, .sending: nil
        }
    }

    private func symbol(_ phase: DangerMonitor.Phase) -> String {
        switch phase {
        case .checkingIn: "questionmark.circle.fill"
        case .sending: "antenna.radiowaves.left.and.right"
        case .alerted, .idle: "person.2.wave.2.fill"
        }
    }

    private func title(_ phase: DangerMonitor.Phase) -> Text {
        switch phase {
        case .checkingIn: Text("Are you OK?")
        case .sending, .idle: Text("Alerting your family…")
        case .alerted: Text("Family alerted")
        }
    }

    private func subtitle(_ phase: DangerMonitor.Phase) -> Text {
        switch phase {
        case .checkingIn: Text("Tap anywhere, or say I'm OK.")
        case .sending, .idle: Text("Double tap to cancel.")
        case .alerted: Text("Double tap, or say I'm OK, to cancel.")
        }
    }
}
