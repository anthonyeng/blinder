import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var deleteError: String?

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
                    .onChange(of: settings.language) {
                        model.languageChanged()
                        model.prefetchVoice() // the new language's fixed lines in the server's voice
                    }
                }

                Section {
                    NaturalVoiceToggle(language: settings.language)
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
                    ObstacleToggle() // Warnings/ObstacleAhead.swift, read live at every check
                } footer: {
                    if !model.stream.doorDetectionActive, settings.doorWarnings {
                        Text("The door model is not installed in this build.")
                    }
                }

                WatchSection() // feat/phone-door-watch: "Watch app open — alerts on" or what to do
                NativeVisionSection() // native-color: colours, light, traffic lights on the phone
                NarrationSection() // feat/native-narration
                PhotoSection() // feat/native-narration
                // feat/native-family: location sharing, family messages, Blinder support's remote switches
                FamilySettingsSection()
                ForcedFeaturesSection()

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

                NativeAudioSettings() // native-audio: Sound alerts, Find an object

                accountSection

                OnPhoneVisionSection() // native-vision: documents, pointing, depth switches

                OfflineSection()

                ServerAddressSection { model.restartStream() }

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
                    LabeledContent {
                        Text(verbatim: model.stream.itemDetectionStatus.isEmpty ? "—" : model.stream.itemDetectionStatus)
                    } label: {
                        Text("Item detection")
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
            .alert(Text("Delete your account?"), isPresented: $confirmDelete) {
                Button(role: .destructive, action: deleteAccount) {
                    Text("Delete account")
                }
                Button(role: .cancel) {} label: {
                    Text("Cancel")
                }
            } message: {
                Text("Deletes your account, the frames your camera sent, your questions and answers, and signs out every phone. This cannot be undone.")
            }
        }
    }

    /// Who is signed in, Sign out, and Delete account (Apple requires in-app deletion).
    private var accountSection: some View {
        Section {
            if let account = model.account {
                LabeledContent {
                    if let email = account.email {
                        Text(verbatim: email)
                    } else {
                        Text("Hidden by Apple")
                    }
                } label: {
                    Text("Email")
                }
                if let name = account.name, !name.isEmpty {
                    LabeledContent {
                        Text(verbatim: name)
                    } label: {
                        Text("Name")
                    }
                }
                LabeledContent {
                    Text(verbatim: planName(account.plan))
                } label: {
                    Text("Plan")
                }
            }
            Button {
                Task { await model.signOut() }
                dismiss()
            } label: {
                Text("Sign out")
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("settings.signout")
            Button(role: .destructive) {
                confirmDelete = true
            } label: {
                Group {
                    if deleting {
                        Text("Deleting…")
                    } else {
                        Text("Delete account")
                    }
                }
                .frame(minHeight: 44)
            }
            .disabled(deleting)
            .accessibilityIdentifier("settings.delete")
            if let deleteError {
                Text(deleteError)
                    .font(.body.bold())
            }
        } header: {
            Text("Account")
        }
    }

    private func planName(_ plan: String) -> String {
        plan == "free" ? L10n.string("Free", model.settings.language) : plan.capitalized
    }

    private func deleteAccount() {
        deleting = true
        deleteError = nil
        Task {
            do {
                try await model.deleteAccount()
                dismiss()
            } catch {
                let message = L10n.string("The account could not be deleted. Check the connection and try again.",
                                          model.settings.language)
                deleteError = message
                model.say(message)
            }
            deleting = false
        }
    }
}

/// Settings → Voice → "Natural voice for everything" (`feature.naturalVoice`, on by default): every
/// line in the server's ElevenLabs voice (Speech/ServerVoice.swift). Off: the phone's own voice says
/// everything the phone says by itself (answers still come in the server's voice).
private struct NaturalVoiceToggle: View {
    let language: AppLanguage
    @AppStorage(ServerVoice.enabledKey) private var naturalVoice = true

    private var title: String {
        switch language {
        case .english: "Natural voice for everything"
        case .french: "Voix naturelle pour tout"
        case .arabic: "الصوت الطبيعي لكل شيء"
        }
    }

    var body: some View {
        Toggle(isOn: $naturalVoice) {
            Text(verbatim: title)
        }
        .frame(minHeight: 44)
        .accessibilityIdentifier("settings.naturalVoice")
    }
}

/// "Obstacle warnings": "Careful, something right in front of you, about one step." (`feature.obstacleAhead`).
private struct ObstacleToggle: View {
    @AppStorage(ObstacleSwitch.key) private var obstacleAhead = ObstacleSwitch.defaultValue

    var body: some View {
        Toggle(isOn: $obstacleAhead) {
            Text("Obstacle warnings")
        }
        .frame(minHeight: 44)
        .accessibilityHint(Text("Warns when something is right in front of you, about one step away."))
    }
}
