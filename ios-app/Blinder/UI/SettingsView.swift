import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            Form {
                Section("Language") {
                    Picker(selection: $settings.language) {
                        ForEach(AppLanguage.allCases) { language in
                            Text(verbatim: language.nativeName).tag(language)
                        }
                    } label: {
                        Text("Language")
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .onChange(of: settings.language) { model.restartStream() }
                }

                Section {
                    LabeledContent {
                        Slider(value: $settings.speechRate, in: 0.6...1.6, step: 0.1)
                            .accessibilityValue(Text(settings.speechRate, format: .percent.precision(.fractionLength(0))))
                            .onChange(of: settings.speechRate) { model.speechRateChanged() }
                    } label: {
                        Text("Offline voice speed")
                    }
                } header: {
                    Text("Voice")
                } footer: {
                    Text("Used when the server's voice is not available.")
                }

                Section {
                    Toggle(isOn: $settings.doorWarnings) {
                        Text("Door warnings")
                    }
                    .frame(minHeight: 44)
                    .onChange(of: settings.doorWarnings) { model.restartStream() }
                } footer: {
                    if !model.stream.doorDetectionActive, settings.doorWarnings {
                        Text("The door model is not installed in this build.")
                    }
                }

                Section {
                    Toggle(isOn: $settings.recordWalks) {
                        Text("Record walks for the test set")
                    }
                    .frame(minHeight: 44)
                    .onChange(of: settings.recordWalks) { model.recordingChanged() }
                } header: {
                    Text("Test mode")
                } footer: {
                    Text("Recordings are saved in the Files app: On My iPhone › Blinder › Walks. Faces are blurred in recordings too.")
                }

                Section("Server") {
                    Text(verbatim: model.settings.serverURL.isEmpty ? "—" : model.settings.serverURL)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                    Button(role: .destructive) {
                        model.unpair()
                        dismiss()
                    } label: {
                        Text("Unpair this phone")
                            .frame(minHeight: 44)
                    }
                }

                Section("Status") {
                    LabeledContent {
                        Text(verbatim: model.stream.gpuAPI.isEmpty ? "—" : model.stream.gpuAPI)
                    } label: {
                        Text("GPU quick filter")
                    }
                    LabeledContent {
                        Text(verbatim: model.ask.speechEngine.isEmpty ? "—" : model.ask.speechEngine)
                    } label: {
                        Text("Speech recognition")
                    }
                    if let stats = model.stream.lastStats {
                        LabeledContent {
                            Text(verbatim: "\(stats.sentFps) / \(stats.cameraFps)")
                        } label: {
                            Text("Frames sent per second")
                        }
                        LabeledContent {
                            Text(verbatim: "\(stats.facesBlurred)")
                        } label: {
                            Text("Faces blurred (last second)")
                        }
                    }
                    if let recording = model.stream.lastRecording {
                        LabeledContent {
                            Text(verbatim: recording.lastPathComponent)
                        } label: {
                            Text("Last recording")
                        }
                    }
                }

                Section {
                    Button {
                        Task {
                            await model.voice.speak(model.phrases.text(.disclaimer, settings.language),
                                                    language: settings.language)
                        }
                    } label: {
                        Text("Hear the notice again")
                            .frame(minHeight: 44)
                    }
                }
            }
            .navigationTitle(Text("Settings"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Text("Done").bold()
                    }
                    .accessibilityIdentifier("settings.done")
                }
            }
        }
    }
}
