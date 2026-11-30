import AuthenticationServices
import SwiftUI

/// Shown after the notice when this phone is signed out: Sign in with Apple, or email and
/// password (sign in, or create an account). An account only ever hears answers from its own
/// camera, so a phone signs in before its camera starts.
struct AccountView: View {
    @Environment(AppModel.self) private var model
    @State private var mode: AccountForm.Mode = .signIn
    @State private var name = ""
    @State private var email = ""
    @State private var password = ""
    @State private var working = false
    @State private var message: String?
    @State private var showServer = false
    /// The raw nonce of the Sign in with Apple request in progress (Apple only sees its hash).
    @State private var appleNonce = ""
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case name
        case email
        case password
    }

    private var language: AppLanguage { model.settings.language }

    var body: some View {
        OnboardingScreen {
            BrandMark()
                .padding(.bottom, 28)

            OnboardingHeader(
                title: mode == .signIn ? "Welcome to Blinder" : "Create your account",
                subtitle: "Sign in so Blinder answers from your own camera. Nobody else hears your answers."
            )
            .padding(.bottom, 32)

            SignInWithAppleButton(.continue) { request in
                prepareApple(request)
            } onCompletion: { result in
                finishApple(result)
            }
            .signInWithAppleButtonStyle(.white)
            .frame(height: 56)
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
            .disabled(working)
            .accessibilityHint(Text("Uses your Apple ID. No password to type."))
            .accessibilityIdentifier("account.apple")

            OrDivider()
                .padding(.vertical, 24)

            FieldCard {
                if mode == .createAccount {
                    FieldRow(symbol: "person") {
                        TextField("Name (optional)", text: $name)
                            .textContentType(.name)
                            .submitLabel(.next)
                            .focused($focus, equals: .name)
                            .onSubmit { focus = .email }
                            .accessibilityIdentifier("account.name")
                    }
                }
                FieldRow(symbol: "envelope") {
                    TextField("Email", text: $email)
                        .textContentType(.username)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.next)
                        .focused($focus, equals: .email)
                        .onSubmit { focus = .password }
                        .accessibilityIdentifier("account.email")
                }
                FieldRow(symbol: "lock") {
                    SecureField("Password", text: $password)
                        .textContentType(mode == .createAccount ? .newPassword : .password)
                        .submitLabel(.go)
                        .focused($focus, equals: .password)
                        .onSubmit(submit)
                        .accessibilityIdentifier("account.password")
                }
            }

            if mode == .createAccount {
                Text("At least 8 characters.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }

            if let shown = message ?? model.notice {
                NoticeCard(text: shown)
                    .padding(.top, 16)
                    .accessibilityIdentifier("account.message")
            }

            Button {
                showServer = true
            } label: {
                Label("Server address", systemImage: "network")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(minHeight: 44)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 28)
            .accessibilityIdentifier("account.server")
        } actions: {
            Button(action: submit) {
                Text(submitTitle)
            }
            .buttonStyle(PrimaryButtonStyle(working: working))
            .disabled(working)
            .accessibilityIdentifier("account.submit")

            Button(action: switchMode) {
                if mode == .signIn {
                    Text("New to Blinder? Create an account")
                } else {
                    Text("Already have an account? Sign in")
                }
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(working)
            .accessibilityIdentifier("account.switch")
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.9), value: mode)
        .sheet(isPresented: $showServer) {
            NavigationStack {
                Form {
                    ServerAddressSection()
                }
                .navigationTitle(Text("Server address"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showServer = false }
                    }
                }
            }
            .presentationDetents([.medium])
        }
    }

    private var submitTitle: LocalizedStringKey {
        switch (mode, working) {
        case (.signIn, false): "Sign in"
        case (.signIn, true): "Signing in…"
        case (.createAccount, false): "Create account"
        case (.createAccount, true): "Creating your account…"
        }
    }

    private func switchMode() {
        mode = mode == .signIn ? .createAccount : .signIn
        message = nil
    }

    // MARK: - Email and password

    private func submit() {
        guard !working else { return }
        if let problem = AccountForm.problem(email: email, password: password, name: name, mode: mode) {
            // Hide the keyboard so the message is visible; it is also spoken or announced.
            focus = nil
            show(AccountMessages.text(for: problem, language))
            return
        }
        let (email, password, name) = (email, password, name)
        if mode == .signIn {
            run(.signIn) { try await model.signIn(email: email, password: password) }
        } else {
            run(.createAccount) { try await model.createAccount(email: email, password: password, name: name) }
        }
    }

    // MARK: - Sign in with Apple

    private func prepareApple(_ request: ASAuthorizationAppleIDRequest) {
        message = nil
        appleNonce = AppleSignIn.randomNonce()
        request.requestedScopes = [.fullName, .email]
        request.nonce = AppleSignIn.sha256(appleNonce)
    }

    private func finishApple(_ result: Result<ASAuthorization, any Error>) {
        switch result {
        case let .success(authorization):
            guard let credential = AppleSignIn.credential(from: authorization) else {
                show(AccountMessages.appleFailed(language))
                return
            }
            let nonce = appleNonce
            run(.apple) { try await model.signInWithApple(credential, rawNonce: nonce) }
        case let .failure(error):
            // Closing Apple's sheet is a choice, not an error worth announcing.
            if (error as? ASAuthorizationError)?.code == .canceled { return }
            show(AccountMessages.text(for: error, attempt: .apple, language))
        }
    }

    // MARK: - Helpers

    /// One sign-in attempt. Success switches to the main screen (RootView); a failure is
    /// shown and spoken.
    private func run(_ attempt: AccountAttempt, _ operation: @escaping @MainActor () async throws -> Void) {
        working = true
        message = nil
        focus = nil
        Task {
            do {
                try await operation()
                model.say(L10n.string("Signed in.", language))
            } catch {
                show(AccountMessages.text(for: error, attempt: attempt, language))
            }
            working = false
        }
    }

    private func show(_ text: String) {
        message = text
        model.say(text)
    }
}

/// "or" between Sign in with Apple and the email form, with hairlines either side.
private struct OrDivider: View {
    var body: some View {
        HStack(spacing: 14) {
            line
            Text("or")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white.opacity(0.45))
            line
        }
        .accessibilityHidden(true)
    }

    private var line: some View {
        Rectangle()
            .fill(.white.opacity(0.18))
            .frame(height: 1 / 3)
    }
}
