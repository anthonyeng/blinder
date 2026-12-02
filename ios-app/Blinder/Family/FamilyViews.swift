import SwiftUI

// The family link's screens: the Family section in Settings, the remote-switch toggle every feature can
// use, the Family messages screen, its button on the main screen and the one-time location question.
// Strings come from Family/Family.xcstrings (`tableName: "Family"`). Targets are at least 60 pt.

/// A Settings switch for `feature.<key>` that Blinder support can turn off remotely: while forced it
/// shows off, is disabled, and says "Turned off by Blinder support". Use it for every feature switch:
/// `FeatureToggle(key: "depth", defaultOn: true) { label }` (label: the switch's localized text view).
struct FeatureToggle<Label: View>: View {
    @Environment(AppModel.self) private var model
    let key: String
    let defaultOn: Bool
    var onChange: ((Bool) -> Void)?
    @ViewBuilder let label: () -> Label

    init(key: String, defaultOn: Bool, onChange: ((Bool) -> Void)? = nil, @ViewBuilder label: @escaping () -> Label) {
        self.key = key
        self.defaultOn = defaultOn
        self.onChange = onChange
        self.label = label
    }

    init(_ key: FeatureKey, onChange: ((Bool) -> Void)? = nil, @ViewBuilder label: @escaping () -> Label) {
        self.init(key: key.rawValue, defaultOn: key.defaultValue, onChange: onChange, label: label)
    }

    var body: some View {
        let board = model.family.switches
        let forced = board.isForced(key)
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(
                get: { board.isOn(key, default: defaultOn) },
                set: { on in
                    board.set(key, on: on)
                    onChange?(on)
                }
            )) {
                label()
            }
            .disabled(forced)
            .accessibilityHint(forced ? Text("Turned off by Blinder support", tableName: "Family") : Text(verbatim: ""))
            if forced {
                Text("Turned off by Blinder support", tableName: "Family")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true) // VoiceOver hears it as the switch's hint
            }
        }
        .frame(minHeight: 60)
    }
}

/// Settings → Family: location sharing, reading messages aloud, and the Family messages screen.
struct FamilySettingsSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        let link = model.family
        Section {
            FeatureToggle(.locationSharing, onChange: { link.locationSharingChanged(on: $0) }, label: {
                Text("Share my location with my family", tableName: "Family")
            })
            .accessibilityIdentifier("settings.locationSharing")
            if link.locationAccess == .denied, link.switches.isOn(.locationSharing) {
                Text("Location access is off for Blinder. Turn it on in the Settings app.", tableName: "Family")
                    .font(.body.weight(.semibold))
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: {
                    Text("Open the Settings app", tableName: "Family")
                        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                }
            }
            FeatureToggle(.familyMessages) {
                Text("Read family messages aloud", tableName: "Family")
            }
            .accessibilityIdentifier("settings.familyMessages")
            NavigationLink {
                FamilyMessagesView()
            } label: {
                Text("Family messages", tableName: "Family")
                    .frame(minHeight: 60)
            }
            .accessibilityIdentifier("settings.familyMessagesScreen")
        } header: {
            Text("Family", tableName: "Family")
        } footer: {
            Text("Your family sees your location on the Blinder website only while Blinder is open, never in the background.",
                 tableName: "Family")
        }
    }
}

/// Settings: the features Blinder support has turned off that have no switch of their own in this list.
struct ForcedFeaturesSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let shownAbove: Set<String> = [FeatureKey.locationSharing.rawValue, FeatureKey.familyMessages.rawValue]
        let forced = model.family.switches.forced.subtracting(shownAbove).sorted()
        if !forced.isEmpty {
            Section {
                ForEach(forced, id: \.self) { key in
                    Text(verbatim: FeatureKey(rawValue: key)?.name(model.settings.language) ?? key)
                        .frame(minHeight: 44)
                }
            } header: {
                Text("Turned off by Blinder support", tableName: "Family")
            } footer: {
                Text("Blinder support has turned these off for your account for now. They come back by themselves.",
                     tableName: "Family")
            }
        }
    }
}

/// The last messages from the family and the person's replies, newest first, with a big Reply button.
struct FamilyMessagesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let link = model.family
        List {
            Section {
                ReplyControls()
            }
            Section {
                if link.history.isEmpty {
                    Text("No messages from your family yet.", tableName: "Family")
                        .frame(minHeight: 60)
                }
                ForEach(link.history.reversed()) { entry in
                    FamilyMessageRow(entry: entry)
                }
            } header: {
                Text("Messages", tableName: "Family")
            }
        }
        .navigationTitle(Text("Family messages", tableName: "Family"))
        .onAppear {
            link.messagesScreenOpen = true
            link.markAllRead()
        }
        .onDisappear { link.messagesScreenOpen = false }
    }
}

/// Reply → listening (Send / Cancel) → sending → sent.
private struct ReplyControls: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let link = model.family
        switch link.reply.state {
        case let .listening(heard):
            VStack(alignment: .leading, spacing: 12) {
                Text("Listening…", tableName: "Family")
                    .font(.title2.bold())
                Text("Blinder stops listening 2 seconds after you stop talking, or tap Send.", tableName: "Family")
                    .font(.body)
                    .foregroundStyle(.secondary)
                if !heard.isEmpty {
                    Text(verbatim: heard)
                        .font(.title3)
                }
                HStack(spacing: 12) {
                    Button { link.reply.finishNow() } label: {
                        Text("Send", tableName: "Family").frame(maxWidth: .infinity, minHeight: 60)
                    }
                    .buttonStyle(.borderedProminent)
                    Button(role: .cancel) { link.reply.cancel() } label: {
                        Text("Cancel", tableName: "Family").frame(maxWidth: .infinity, minHeight: 60)
                    }
                    .buttonStyle(.bordered)
                }
                .font(.headline)
            }
            .padding(.vertical, 6)
        case let .sending(text):
            HStack(spacing: 12) {
                ProgressView()
                    .accessibilityHidden(true)
                Text("Sending: \(text)", tableName: "Family")
            }
            .frame(minHeight: 60)
            .accessibilityElement(children: .combine)
        case .idle, .sent, .failed:
            replyButton(link)
        }
    }

    @ViewBuilder
    private func replyButton(_ link: FamilyLink) -> some View {
        if let latest = link.latestFromFamily {
            VStack(alignment: .leading, spacing: 8) {
                Button { link.replyFromScreen() } label: {
                    Label {
                        if let name = latest.fromName, !name.isEmpty {
                            Text("Reply to \(name)", tableName: "Family")
                        } else {
                            Text("Reply", tableName: "Family")
                        }
                    } icon: {
                        Image(systemName: "mic.fill")
                    }
                    .font(.title3.bold())
                    .frame(maxWidth: .infinity, minHeight: 60)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityHint(Text("Say your reply. Blinder reads it back and sends it.", tableName: "Family"))
                .accessibilityIdentifier("family.reply")
                if link.reply.state == .sent {
                    Text("Reply sent.", tableName: "Family")
                        .font(.body.weight(.semibold))
                } else if link.reply.state == .failed {
                    Text("Your reply could not be sent. Check the internet connection and try again.", tableName: "Family")
                        .font(.body.weight(.semibold))
                }
            }
            .padding(.vertical, 6)
        } else {
            Text("No messages from your family yet.", tableName: "Family")
                .frame(minHeight: 60)
        }
    }
}

/// One message: who and when, then the text. VoiceOver reads it as one element, with "Read aloud".
private struct FamilyMessageRow: View {
    @Environment(AppModel.self) private var model
    let entry: FamilyHistoryEntry

    var body: some View {
        let language = model.settings.language
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: "\(author(language)) · \(time(language))")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(entry.direction == .fromFamily ? Color.accentColor : .secondary)
            Text(verbatim: entry.text)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("Read aloud", tableName: "Family")) { model.family.readAgain(entry) }
    }

    private func author(_ language: AppLanguage) -> String {
        switch entry.direction {
        case .toFamily:
            return FamilyText.string("You", language)
        case .fromFamily:
            let name = entry.fromName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return name.isEmpty ? FamilyText.string("Your family", language) : name
        }
    }

    private func time(_ language: AppLanguage) -> String {
        let locale = Locale(identifier: language.rawValue)
        let style = Calendar.current.isDateInToday(entry.at)
            ? Date.FormatStyle(date: .omitted, time: .shortened).locale(locale)
            : Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale)
        return entry.at.formatted(style)
    }
}

/// Main screen, under the status: "Messages" (or "New: 2"), shown once there is a family message.
struct FamilyMessagesButton: View {
    @Environment(AppModel.self) private var model
    @State private var showMessages = false

    var body: some View {
        let link = model.family
        if !link.history.isEmpty {
            Button { showMessages = true } label: {
                Label {
                    if link.unread > 0 {
                        Text("New: \(link.unread)", tableName: "Family")
                    } else {
                        Text("Messages", tableName: "Family")
                    }
                } icon: {
                    Image(systemName: link.unread > 0 ? "envelope.badge.fill" : "envelope.fill")
                }
                .font(.headline)
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(minHeight: 60)
            }
            .glassEffect(link.unread > 0 ? .regular.tint(.blue.opacity(0.5)).interactive() : .regular.interactive(),
                         in: .capsule)
            .accessibilityLabel(Text("Family messages", tableName: "Family"))
            .accessibilityValue(link.unread > 0 ? Text("New: \(link.unread)", tableName: "Family") : Text(verbatim: ""))
            .accessibilityIdentifier("main.familyMessages")
            .sheet(isPresented: $showMessages) {
                NavigationStack {
                    FamilyMessagesView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button { showMessages = false } label: {
                                    Text("Done", tableName: "Family").bold()
                                }
                            }
                        }
                }
                .environment(model)
                .environment(\.locale, Locale(identifier: model.settings.language.rawValue))
                .environment(\.layoutDirection, model.settings.language.layoutDirection)
            }
        }
    }
}

/// "Share your location with your family?", once: the top half of the screen shares, the bottom half
/// is "Not now" (said aloud too, so it works without VoiceOver).
struct LocationSharingPrompt: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let link = model.family
        VStack(spacing: 12) {
            Button { link.answerLocationPrompt(share: true) } label: {
                VStack(alignment: .leading, spacing: 14) {
                    Image(systemName: "location.fill")
                        .font(.system(size: 40, weight: .semibold))
                        .accessibilityHidden(true)
                    Text("Share your location with your family?", tableName: "Family")
                        .font(.title.bold())
                    Text("They see where you are on the Blinder website, only while Blinder is open.", tableName: "Family")
                        .font(.title3)
                    Text("Share my location", tableName: "Family")
                        .font(.title2.bold())
                        .padding(.top, 6)
                }
                .minimumScaleFactor(0.5)
                .multilineTextAlignment(.leading)
                .foregroundStyle(.white)
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(Color.accentColor, in: .rect(cornerRadius: 28, style: .continuous))
                .contentShape(.rect(cornerRadius: 28, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("family.share")

            Button { link.answerLocationPrompt(share: false) } label: {
                VStack(spacing: 10) {
                    Text("Not now", tableName: "Family")
                        .font(.title.bold())
                    Text("You can change this at any time in Settings.", tableName: "Family")
                        .font(.body)
                        .opacity(0.8)
                }
                .minimumScaleFactor(0.5)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(white: 0.2), in: .rect(cornerRadius: 28, style: .continuous))
                .contentShape(.rect(cornerRadius: 28, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("family.notNow")
        }
        .padding(16)
        .background(Color.black.ignoresSafeArea())
    }
}

/// The family link's full-screen question over the main screen (`MainView`).
private struct FamilyPrompts: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        @Bindable var link = model.family
        content
            .fullScreenCover(isPresented: $link.showLocationPrompt) {
                LocationSharingPrompt()
                    .environment(model)
                    .environment(\.locale, Locale(identifier: model.settings.language.rawValue))
                    .environment(\.layoutDirection, model.settings.language.layoutDirection)
                    .preferredColorScheme(.dark)
            }
    }
}

extension View {
    /// Adds the family link's location question (Family/FamilyViews.swift).
    func familyLinkPrompts() -> some View {
        modifier(FamilyPrompts())
    }
}
