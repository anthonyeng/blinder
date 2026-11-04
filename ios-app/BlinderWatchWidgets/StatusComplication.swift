import SwiftUI
import WidgetKit

/// The watch-face complication: is Blinder's camera live? Tapping it opens Blinder on the
/// watch, the quickest way to the Ask button. The watch app leaves the phone's status in the
/// App Group (WatchStatusStore) and reloads this when it changes.
@main
struct BlinderWidgets: WidgetBundle {
    var body: some Widget {
        StatusComplication()
    }
}

struct StatusComplication: Widget {
    static let kind = "BlinderStatus"

    var body: some WidgetConfiguration {
        let language = WatchText.language(Locale.current.language.languageCode?.identifier)
        return StaticConfiguration(kind: Self.kind, provider: StatusProvider()) { entry in
            StatusComplicationView(entry: entry)
        }
        .configurationDisplayName(Text(verbatim: WatchText.string(.complicationName, language)))
        .description(Text(verbatim: WatchText.string(.complicationDescription, language)))
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
    }
}

struct StatusEntry: TimelineEntry {
    let date: Date
    let status: WatchStatus?
}

struct StatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> StatusEntry {
        StatusEntry(date: Date(), status: WatchStatus(signedIn: true, camera: .live, phase: .idle, language: "en",
                                                      doorWarnings: true, updatedAt: Date()))
    }

    func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : StatusEntry(date: Date(), status: WatchStatusStore.load()))
    }

    /// Now, and the moment the status gets too old to trust (it then says "no news").
    func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
        let status = WatchStatusStore.load()
        var entries = [StatusEntry(date: Date(), status: status)]
        if let status {
            let stale = status.updatedAt.addingTimeInterval(WatchStatusStore.staleAfter)
            if stale > Date() { entries.append(StatusEntry(date: stale, status: status)) }
        }
        completion(Timeline(entries: entries, policy: .never))
    }
}

struct StatusComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StatusEntry

    private var line: (phrase: WatchPhrase, symbol: String) { WatchText.status(entry.status, now: entry.date) }
    private var language: String { WatchText.language(entry.status?.language) }
    private var text: String { WatchText.string(line.phrase, language) }
    private var isLive: Bool { line.phrase == .cameraLive }

    var body: some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "Blinder: \(text)"))
            .containerBackground(for: .widget) { Color.clear }
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryCorner:
            icon
                .font(.title2)
                .widgetLabel { Text(verbatim: text) }
        case .accessoryInline:
            Label {
                Text(verbatim: "Blinder · \(text)")
            } icon: {
                Image(systemName: line.symbol)
            }
        case .accessoryRectangular:
            HStack(spacing: 6) {
                icon.font(.title2)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: "Blinder").font(.headline).widgetAccentable()
                    Text(verbatim: text).font(.caption).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
        default:
            ZStack {
                AccessoryWidgetBackground()
                icon.font(.title3)
            }
        }
    }

    private var icon: some View {
        Image(systemName: line.symbol)
            .foregroundStyle(isLive ? .green : .secondary)
            .widgetAccentable()
            .accessibilityHidden(true) // the whole complication reads "Blinder: <status>"
    }
}
