import SwiftUI

/// feat/native-narration: Settings → Live narration (on/off, how much to say, clock positions).
/// The switch is the `feature.narration` UserDefaults key, which the family's remote switch may
/// force off; switching it off stops narration at once.
struct NarrationSection: View {
    @Environment(AppModel.self) private var model
    @AppStorage(NarrationSettings.enabledKey) private var enabled = true

    var body: some View {
        let language = model.settings.language
        @Bindable var settings = model.narrator.settings
        Section {
            Toggle(isOn: $enabled) {
                Text(verbatim: NarrationText.text(.sectionToggle, language))
            }
            .frame(minHeight: 44)
            .accessibilityIdentifier("settings.narration")
            .onChange(of: enabled) { _, isOn in
                if !isOn { model.narrator.stop(remotely: true) }
            }
            if enabled {
                Picker(selection: $settings.verbosity) {
                    ForEach(NarrationVerbosity.allCases) { verbosity in
                        Text(verbatim: NarrationText.verbosityName(verbosity, language)).tag(verbosity)
                    }
                } label: {
                    Text(verbatim: NarrationText.text(.verbosity, language))
                }
                .frame(minHeight: 44)
                Toggle(isOn: $settings.clockPositions) {
                    Text(verbatim: NarrationText.text(.clockPositions, language))
                }
                .frame(minHeight: 44)
            }
        } header: {
            Text(verbatim: NarrationText.text(.sectionTitle, language))
        } footer: {
            Text(verbatim: NarrationText.text(.sectionFooter, language))
        }
    }
}

/// feat/native-narration: Settings → Photo descriptions (on/off). The switch is the
/// `feature.photoDescribe` UserDefaults key, read by PhotoDescriber at every use.
struct PhotoSection: View {
    @Environment(AppModel.self) private var model
    @AppStorage(PhotoDescriber.enabledKey) private var enabled = true

    var body: some View {
        let language = model.settings.language
        Section {
            Toggle(isOn: $enabled) {
                Text(verbatim: PhotoText.text(.sectionToggle, language))
            }
            .frame(minHeight: 44)
            .accessibilityIdentifier("settings.photoDescribe")
            .onChange(of: enabled) { _, isOn in
                if !isOn { model.photos.cancel() }
            }
        } header: {
            Text(verbatim: PhotoText.text(.sectionTitle, language))
        } footer: {
            Text(verbatim: PhotoText.text(.sectionFooter, language))
        }
    }
}
