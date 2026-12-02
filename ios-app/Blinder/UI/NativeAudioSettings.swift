import SwiftUI

/// Settings → Sound alerts and Find an object (App/NativeAudio.swift). The two master switches are
/// the UserDefaults Bools `feature.soundAlerts` and `feature.objectFinder` (`@AppStorage`, so a
/// remote switch that flips them shows here at once). Text comes from `SoundText` / `FinderText` in
/// the app's language, like the watch's.
struct NativeAudioSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(SoundSettings.enabledKey) private var soundAlerts = true
    @AppStorage(FinderSettings.enabledKey) private var objectFinder = true

    private var language: AppLanguage { model.settings.language }

    var body: some View {
        Section {
            Toggle(isOn: $soundAlerts) {
                Text(verbatim: SoundText.string(.mainToggle, language))
            }
            .frame(minHeight: 60)
            .accessibilityIdentifier("settings.soundAlerts")
            LabeledContent {
                Text(verbatim: statusText)
            } label: {
                Text(verbatim: SoundText.string(.microphone, language))
            }
            .accessibilityElement(children: .combine)
        } header: {
            Text(verbatim: SoundText.string(.sectionTitle, language))
        } footer: {
            Text(verbatim: SoundText.string(.mainFooter, language))
        }

        if soundAlerts {
            kindSection(SoundKind.allCases.filter(\.isDanger), header: .dangerHeader)
            kindSection(SoundKind.allCases.filter { !$0.isDanger }, header: .everydayHeader)
        }

        Section {
            Toggle(isOn: $objectFinder) {
                Text(verbatim: FinderText.settingsToggle(language))
            }
            .frame(minHeight: 60)
            .accessibilityIdentifier("settings.objectFinder")
        } header: {
            Text(verbatim: FinderText.settingsTitle(language))
        } footer: {
            Text(verbatim: FinderText.settingsFooter(language))
        }
    }

    private func kindSection(_ kinds: [SoundKind], header: SoundText.Key) -> some View {
        let settings = model.nativeAudio.soundSettings
        return Section {
            ForEach(kinds, id: \.self) { kind in
                Toggle(isOn: Binding(get: { settings.isOn(kind) }, set: { settings.set(kind, on: $0) })) {
                    Text(verbatim: SoundText.name(kind, language))
                }
                .frame(minHeight: 60)
            }
        } header: {
            Text(verbatim: SoundText.string(header, language))
        }
    }

    private var statusText: String {
        let key: SoundText.Key = switch model.nativeAudio.sound.status {
        case .off: .statusOff
        case .waiting: .statusWaiting
        case .listening: .statusListening
        case .paused: .statusPaused
        }
        return SoundText.string(key, language)
    }
}

/// While the finder runs: what it looks for, and a large Stop button (the magic tap and "Stop" do
/// the same). Nothing when it is off.
struct FinderChip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let language = model.settings.language
        if let target = model.nativeAudio.finder.target {
            HStack(spacing: 10) {
                Label {
                    Text(verbatim: FinderText.statusRunning(target, language))
                } icon: {
                    Image(systemName: "dot.radiowaves.left.and.right")
                }
                .font(.headline)
                .foregroundStyle(.white)
                .accessibilityElement(children: .combine)
                Button {
                    model.nativeAudio.finder.stop()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 60, height: 60)
                }
                .glassEffect(.regular.tint(.red.opacity(0.5)).interactive(), in: .circle)
                .accessibilityLabel(Text(verbatim: FinderText.stopButton(language)))
                .accessibilityIdentifier("main.finder.stop")
            }
            .padding(.leading, 14)
            .padding(.vertical, 4)
            .glassEffect(.regular.tint(.purple.opacity(0.35)), in: .capsule)
        }
    }
}
