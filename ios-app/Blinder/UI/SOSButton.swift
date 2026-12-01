import SwiftUI

/// "SOS · Call for help": held for 1.5 s, it alerts the family (Safety/DangerMonitor). A short tap
/// only says how to use it, so it is not set off by accident; a white fill shows the hold. It sits
/// at the top of the screen, far from the Ask button, so holding Ask to talk can never reach it.
///
/// VoiceOver: one button, "Call for help"; a double tap (or its action) sends the alert at once.
struct SOSButton: View {
    @Environment(AppModel.self) private var model
    @State private var pressedAt: Date?

    static let holdSeconds = 1.5

    var body: some View {
        VStack(spacing: 0) {
            Text("SOS")
                .font(.title2.weight(.heavy))
            Text("Call for help")
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(minWidth: 92, minHeight: 60)
        .background {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Color.red
                    Color.white.opacity(0.35)
                        .frame(width: pressedAt == nil ? 0 : geometry.size.width)
                        .animation(pressedAt == nil ? .easeOut(duration: 0.15) : .linear(duration: Self.holdSeconds),
                                   value: pressedAt == nil)
                }
            }
            .clipShape(.capsule)
        }
        .contentShape(.capsule)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .onLongPressGesture(minimumDuration: Self.holdSeconds, maximumDistance: 40) {
            pressedAt = nil
            model.danger.sos(trigger: "long_press")
        } onPressingChanged: { pressing in
            if pressing {
                pressedAt = Date()
                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            } else if let started = pressedAt {
                pressedAt = nil
                if Date().timeIntervalSince(started) < Self.holdSeconds - 0.1 {
                    model.say(L10n.string("Hold the SOS button to call for help.", model.settings.language))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Call for help"))
        .accessibilityHint(Text("Alerts your family with your location and a picture."))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.danger.sos(trigger: "long_press") }
        .accessibilityIdentifier("main.sos")
    }
}
