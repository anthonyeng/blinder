import SwiftUI

/// Settings on the watch: repeat the last answer, the language and door warnings (both
/// changed on the phone, which owns them), which things tap the wrist (kept on the watch),
/// and the phone's battery.
struct WatchSettingsView: View {
    @Environment(WatchModel.self) private var model

    /// Language and door warnings live on the phone: only offered while it answers.
    private var phoneHere: Bool { model.freshStatus?.signedIn == true }

    var body: some View {
        List {
            Section {
                Button {
                    model.repeatLast()
                } label: {
                    Label { Text(verbatim: model.text(.repeatLast)) } icon: { Image(systemName: "arrow.counterclockwise") }
                }
                .disabled(!phoneHere)
            }

            Section {
                ForEach(WatchText.languages, id: \.self) { code in
                    Button {
                        model.setLanguage(code)
                    } label: {
                        HStack {
                            Text(verbatim: WatchText.languageName(code))
                            Spacer()
                            if model.language == code {
                                Image(systemName: "checkmark").accessibilityHidden(true)
                            }
                        }
                    }
                    .accessibilityAddTraits(model.language == code ? .isSelected : [])
                    .disabled(!phoneHere)
                }
            } header: {
                Text(verbatim: model.text(.language))
            }

            Section {
                Toggle(isOn: Binding(get: { model.status?.doorWarnings ?? true },
                                     set: { model.setDoorWarnings($0) })) {
                    Text(verbatim: model.text(.doorWarnings))
                }
                .disabled(!phoneHere)
            }

            Section {
                ForEach(WatchObject.allCases, id: \.self) { object in
                    Toggle(isOn: Binding(get: { model.wristAlerts.contains(object) },
                                         set: { on in
                                             if on { model.wristAlerts.insert(object) } else { model.wristAlerts.remove(object) }
                                         })) {
                        Text(verbatim: model.text(WatchText.setting(object)))
                    }
                }
            } header: {
                Text(verbatim: model.text(.wristAlerts))
            }

            if let battery = model.freshStatus?.battery {
                Section {
                    Label {
                        Text(verbatim: batteryText(battery))
                    } icon: {
                        Image(systemName: model.status?.charging == true ? "battery.100.bolt" : Self.batterySymbol(battery))
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .navigationTitle(Text(verbatim: model.text(.settings)))
    }

    private func batteryText(_ percent: Int) -> String {
        var text = "\(model.text(.iPhoneBattery)): \(percent) %"
        if model.status?.charging == true { text += " (\(model.text(.charging)))" }
        return text
    }

    static func batterySymbol(_ percent: Int) -> String {
        switch percent {
        case ..<13: "battery.0"
        case ..<38: "battery.25"
        case ..<63: "battery.50"
        case ..<88: "battery.75"
        default: "battery.100"
        }
    }
}
