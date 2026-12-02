import SwiftUI

/// Settings → Apple Watch: can the wrist tap right now? (Watch/WatchAlertRoute.swift; WatchLink
/// keeps `WatchConnectionState` current.) Built in code in the app's language, like the watch's text.
struct WatchSection: View {
    @Environment(AppModel.self) private var model
    private let state = WatchConnectionState.shared

    var body: some View {
        let connection = state.connection
        Section {
            Label {
                Text(verbatim: connection.text(model.settings.language))
            } icon: {
                Image(systemName: connection.symbol)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
        } header: {
            Text(verbatim: "Apple Watch")
        }
    }
}
