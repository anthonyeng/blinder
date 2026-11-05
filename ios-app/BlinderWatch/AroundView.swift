import SwiftUI

/// "What's around": what the phone's camera sees right now, one thing at a time. Turning the
/// Digital Crown steps through them with a tick on the wrist; VoiceOver reads each one
/// ("person, ahead, close"), and with VoiceOver on a swipe up or down does the same.
struct AroundView: View {
    @Environment(WatchModel.self) private var model
    @State private var crown = 0.0
    @State private var index = 0

    private var items: [WatchItem] { model.around }
    private var current: WatchItem? { items.isEmpty ? nil : items[min(index, items.count - 1)] }

    var body: some View {
        VStack(spacing: 6) {
            if let current {
                Text(verbatim: "\(min(index, items.count - 1) + 1) / \(items.count)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Image(systemName: Self.symbol(current.position))
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(current.close ? .yellow : .primary)
                    .accessibilityHidden(true)
                Text(verbatim: current.name)
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.7)
                Text(verbatim: detail(current))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Text(verbatim: model.text(.aroundEmpty))
                    .multilineTextAlignment(.center)
            }
            Text(verbatim: model.text(.aroundHint))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusable()
        .digitalCrownRotation($crown, from: 0, through: Double(max(items.count - 1, 0)), by: 1,
                              sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
        .onChange(of: crown) { _, value in
            move(to: Int(value.rounded()))
        }
        .onChange(of: items.count) { _, count in
            // The list follows the camera: keep the position inside it.
            if index >= count { index = max(count - 1, 0) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: current.map { WatchText.describe($0, model.language) } ?? model.text(.aroundEmpty)))
        .accessibilityHint(Text(verbatim: model.text(.aroundHint)))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: move(to: index + 1)
            case .decrement: move(to: index - 1)
            @unknown default: break
            }
        }
        .navigationTitle(Text(verbatim: model.text(.aroundTitle)))
    }

    private func move(to newIndex: Int) {
        guard !items.isEmpty else { return }
        let clamped = min(max(newIndex, 0), items.count - 1)
        guard clamped != index else { return }
        index = clamped
        crown = Double(clamped)
        AccessibilityNotification.Announcement(WatchText.describe(items[clamped], model.language)).post()
    }

    private func detail(_ item: WatchItem) -> String {
        let full = WatchText.describe(item, model.language)
        // Everything after the name: "ahead, close".
        return String(full.dropFirst(item.name.count)).trimmingCharacters(in: CharacterSet(charactersIn: ",، "))
    }

    static func symbol(_ position: WatchItem.Position) -> String {
        switch position {
        case .left: "arrow.up.left"
        case .ahead: "arrow.up"
        case .right: "arrow.up.right"
        case .around: "circle.dashed"
        }
    }
}
