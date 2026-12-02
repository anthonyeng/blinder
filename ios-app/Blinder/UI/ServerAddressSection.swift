import SwiftUI

/// Advanced → Server address: where this phone sends its requests. Empty uses the address
/// built into the app (`BLINDER_SERVER_URL`, Config/*.xcconfig). Shown on the sign-in
/// screen too, so a new Wi-Fi address can be typed before signing in.
struct ServerAddressSection: View {
    @Environment(AppModel.self) private var model
    /// Called after a new address is saved (Settings restarts the stream with it).
    var onSave: @MainActor () -> Void = {}
    @State private var draft = ""
    @State private var invalid = false
    @State private var expanded = false

    var body: some View {
        Section {
            // Closed by default: only developers and demo set-ups need it.
            DisclosureGroup(isExpanded: $expanded) {
                TextField(text: $draft, prompt: Text(verbatim: model.settings.builtInServerURL)) {
                    Text("Server address")
                }
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit(save)
                .frame(minHeight: 44)
                .accessibilityLabel(Text("Server address"))
                .accessibilityIdentifier("settings.server")
                if invalid {
                    Text("The server address is not valid.")
                        .font(.body.bold())
                }
                Text("Leave empty to use the address built into the app: \(model.settings.builtInServerURL)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } label: {
                Text("Server address")
            }
        } header: {
            Text("Advanced")
        }
        .onAppear {
            draft = model.settings.serverOverride
            expanded = !draft.isEmpty
        }
    }

    private func save() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty || (try? APIClient(serverAddress: trimmed, token: nil)) != nil else {
            invalid = true
            model.say(L10n.string("The server address is not valid.", model.settings.language))
            return
        }
        invalid = false
        let address = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        draft = address
        guard address != model.settings.serverOverride else { return }
        model.settings.serverOverride = address
        model.say(L10n.string("Server address saved.", model.settings.language))
        onSave()
    }
}
