import AuthenticationServices
import SwiftUI

/// Shown after the notice when this phone is signed out: Sign in with Apple, or email and
/// password (sign in, or create an account). An account only ever hears answers from its own
/// camera, so a phone signs in before its camera starts.
struct AccountView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @State private var mode: AccountForm.Mode = .signIn
    @State private var name = ""
    @State private var email = ""
    @State private var password = ""
    @State private var working = false
    @State private var message: String?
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
        NavigationStack {
            Form {
                Section {
                    Text("Sign in so Blinder answers from your own camera. Nobody else hears your answers.")
                        .font(.body)
                    SignInWithAppleButton(.signIn) { request in
                        prepareApple(request)
                    } onCompletion: { result in
                        finishApple(result)
                    }
                    .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                    .frame(minHeight: 60)
                    .disabled(working)
                    .accessibilityHint(Text("Uses your Apple ID. No password to type."))
                    .accessibilityIdentifier("account.apple")
                }

                // Right above the form, so it stays in view once the keyboard is gone.
                if let shown = message ?? model.notice {
                    Section {
                        Text(shown)
                            .font(.body.bold())
                            .accessibilityIdentifier("account.message")
                    }
                }

                Section {
                    if mode == .createAccount {
                        TextField("Name (optional)", text: $name)
                            .textContentType(.name)
                            .submitLabel(.next)
                            .focused($focus, equals: .name)
                            .onSubmit { focus = .email }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("account.name")
                    }
                    TextField("Email", text: $email)
                        .textContentType(.username)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.next)
                        .focused($focus, equals: .email)
                        .onSubmit { focus = .password }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("account.email")
                    SecureField("Password", text: $password)
                        .textContentType(mode == .createAccount ? .newPassword : .password)
                        .submitLabel(.go)
                        .focused($focus, equals: .password)
                        .onSubmit(submit)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("account.password")
                    Button(action: submit) {
                        Text(submitTitle)
                            .font(.title3.bold())
                            .frame(maxWidth: .infinity, minHeight: 60)
                    }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)
                    .disabled(working)
                    .accessibilityIdentifier("account.submit")
                } header: {
                    Text("Or use your email")
                } footer: {
                    if mode == .createAccount {
                        Text("At least 8 characters.")
                    }
                }

                Section {
                    Button(action: switchMode) {
                        Group {
                            if mode == .signIn {
                                Text("New to Blinder? Create an account")
                            } else {
                                Text("Already have an account? Sign in")
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .disabled(working)
                    .accessibilityIdentifier("account.switch")
                }

                ServerAddressSection()
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(Text("Your account"))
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
