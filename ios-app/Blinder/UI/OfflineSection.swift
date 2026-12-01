import SwiftUI
import Translation

/// Settings → Offline descriptions: download (or delete) FastVLM, "always on the phone", and
/// the French / Arabic translation the phone needs to speak offline answers in those languages.
struct OfflineSection: View {
    @Environment(AppModel.self) private var model
    @State private var translation: TranslationSession.Configuration?

    var body: some View {
        @Bindable var offline = model.offline
        Section {
            switch offline.status {
            case .unavailable:
                Text("Not available in the simulator.")
            case .notDownloaded:
                Button("Download the offline model") { offline.download() }
                    .frame(minHeight: 44)
            case let .downloading(fraction):
                ProgressView(value: fraction) {
                    Text("Downloading the offline model")
                }
                .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
                Button("Cancel download", role: .cancel) { offline.cancelDownload() }
                    .frame(minHeight: 44)
            case let .failed(reason):
                Text("The download failed.")
                    .font(.body.bold())
                Text(verbatim: reason)
                Button("Try again") { offline.download() }
                    .frame(minHeight: 44)
            case .ready:
                Toggle(isOn: $offline.offlineOnly) {
                    Text("Always describe on the phone")
                }
                .frame(minHeight: 44)
                if model.settings.language != .english {
                    Button("Download the translation for offline answers") {
                        translation = .init(source: Locale.Language(identifier: "en"),
                                            target: Locale.Language(identifier: model.settings.language.rawValue))
                    }
                    .frame(minHeight: 44)
                }
                if !offline.lastTiming.isEmpty {
                    LabeledContent {
                        Text(verbatim: offline.lastTiming)
                    } label: {
                        Text("Last offline description")
                    }
                }
                Button("Delete the offline model", role: .destructive) {
                    Task { await offline.deleteModel() }
                }
                .frame(minHeight: 44)
            }
        } header: {
            Text("Offline descriptions")
        } footer: {
            // swiftlint:disable:next line_length
            Text("When the server can't be reached, the phone describes what the camera sees by itself, more slowly and less accurately. About 1.3 GB, downloaded once: use Wi-Fi and keep Blinder open until it finishes.")
        }
        // Shows Apple's download sheet for the language pack (Translation framework).
        .translationTask(translation) { session in
            // The session lives only in this closure; the SDK's call is not main-actor isolated.
            nonisolated(unsafe) let session = session
            try? await session.prepareTranslation()
        }
    }
}
