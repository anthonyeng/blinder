import SwiftUI

/// Settings → "Answers on the phone": one switch per on-phone answer (NativeVision/). The switches are
/// the UserDefaults Bools `feature.colors`, `feature.light` and `feature.pedestrianLight` (the remote
/// switches can force them off); the light-change alert has its own key and is off at first.
struct NativeVisionSection: View {
    @Environment(AppModel.self) private var model
    @AppStorage(NativeFeature.colors.key) private var colors = true
    @AppStorage(NativeFeature.light.key) private var light = true
    @AppStorage(NativeFeature.pedestrianLight.key) private var pedestrianLight = true
    @AppStorage(NativeFeature.changeAlertKey) private var changeAlert = false

    var body: some View {
        let language = model.settings.language
        Section {
            toggle($colors, .colorsSwitch, language, id: "settings.native.colors")
            toggle($light, .lightSwitch, language, id: "settings.native.light")
                .onChange(of: light) { if !light { model.nativeVision.stopTone() } }
            toggle($pedestrianLight, .trafficSwitch, language, id: "settings.native.traffic")
            toggle($changeAlert, .changeAlertSwitch, language, id: "settings.native.changeAlert")
                .disabled(!pedestrianLight)
        } header: {
            Text(verbatim: NativeVisionText.text(.settingsHeader, language))
        } footer: {
            Text(verbatim: NativeVisionText.text(.settingsFooter, language))
        }
    }

    private func toggle(_ isOn: Binding<Bool>, _ label: NativeVisionText.Key, _ language: AppLanguage,
                        id: String) -> some View {
        Toggle(isOn: isOn) {
            Text(verbatim: NativeVisionText.text(label, language))
        }
        .frame(minHeight: 44)
        .accessibilityIdentifier(id)
    }
}

/// The light detector on the main screen: a round 60 pt button under Settings. A tap starts or stops
/// the tone (also "light detector" / "stop" by voice). Hidden when the light switch is off.
struct LightDetectorButton: View {
    @Environment(AppModel.self) private var model
    @AppStorage(NativeFeature.light.key) private var light = true

    var body: some View {
        if light {
            let language = model.settings.language
            let on = model.nativeVision.detectorOn
            Button {
                model.nativeVision.toggleDetector()
            } label: {
                Image(systemName: on ? "lightbulb.max.fill" : "lightbulb")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(on ? .yellow : .white)
                    .frame(width: 60, height: 60)
                    .symbolEffect(.pulse, isActive: on)
            }
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel(Text(verbatim: NativeVisionText.text(.detectorButton, language)))
            .accessibilityValue(Text(verbatim: NativeVisionText.text(on ? .on : .off, language)))
            .accessibilityHint(Text(verbatim: NativeVisionText.text(.detectorButtonHint, language)))
            .accessibilityIdentifier("main.lightDetector")
        }
    }
}
