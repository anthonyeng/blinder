import Foundation

/// Checks the email form before it is sent, so a mistake is spoken right away instead of
/// after a round trip to the server. The server checks everything again.
nonisolated enum AccountForm {
    enum Mode: String, CaseIterable, Identifiable, Sendable {
        case signIn
        case createAccount

        var id: String { rawValue }
    }

    enum Problem: Equatable, Sendable {
        case invalidEmail
        case passwordMissing
        case passwordTooShort
        case nameTooLong
    }

    static let minimumPasswordLength = 8
    static let maximumNameLength = 120

    /// The server trims and lowercases emails too, so "Maya@Example.com " is the same account.
    static func normalizedEmail(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Something before one "@", a dot inside the domain, no spaces. Deliberately simple:
    /// the only real check of an email address is a message that arrives.
    static func isValidEmail(_ email: String) -> Bool {
        let email = normalizedEmail(email)
        guard email.count <= 254, !email.contains(where: \.isWhitespace) else { return false }
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return false }
        let domain = parts[1]
        guard let dot = domain.lastIndex(of: "."), dot != domain.startIndex,
              domain.index(after: dot) != domain.endIndex
        else { return false }
        return true
    }

    /// The first problem in reading order (one spoken message at a time), or nil.
    static func problem(email: String, password: String, name: String, mode: Mode) -> Problem? {
        if !isValidEmail(email) {
            return .invalidEmail
        }
        switch mode {
        case .signIn:
            if password.isEmpty {
                return .passwordMissing
            }
        case .createAccount:
            if password.count < minimumPasswordLength {
                return .passwordTooShort
            }
            if name.trimmingCharacters(in: .whitespacesAndNewlines).count > maximumNameLength {
                return .nameTooLong
            }
        }
        return nil
    }
}

/// Which way the person tried to sign in (the right error message depends on it).
nonisolated enum AccountAttempt: Sendable {
    case signIn
    case createAccount
    case apple
}

/// What to tell the person when signing in does not work (shown, and spoken or announced).
nonisolated enum AccountMessages {
    static func text(for problem: AccountForm.Problem, _ language: AppLanguage) -> String {
        switch problem {
        case .invalidEmail: L10n.string("Enter a valid email address.", language)
        case .passwordMissing: L10n.string("Enter your password.", language)
        case .passwordTooShort: L10n.string("The password must be at least 8 characters.", language)
        case .nameTooLong: L10n.string("The name can be at most 120 characters.", language)
        }
    }

    static func text(for error: any Error, attempt: AccountAttempt, _ language: AppLanguage) -> String {
        if let error = error as? APIError {
            return text(for: error, attempt: attempt, language)
        }
        if error is URLError {
            return L10n.string("The server could not be reached. Check the server address and the Wi-Fi.", language)
        }
        // Anything else from Apple's sheet (not a cancel: AccountView ignores those).
        return attempt == .apple ? appleFailed(language) : L10n.string("Something went wrong. Please try again.", language)
    }

    /// A family member signed in with the account they made on the website. The phone is for
    /// the person they help, who has an account of their own.
    static func familyAccount(_ language: AppLanguage) -> String {
        L10n.string("This is a family account, for the Blinder website. On this phone, sign in with the account you made for the person you help.", language)
    }

    static func appleFailed(_ language: AppLanguage) -> String {
        L10n.string("Sign in with Apple did not work. Try again, or use your email.", language)
    }

    private static func text(for error: APIError, attempt: AccountAttempt, _ language: AppLanguage) -> String {
        switch error {
        case .invalidServerURL:
            return L10n.string("The server address is not valid.", language)
        case .signedOut, .badResponse:
            return L10n.string("Something went wrong. Please try again.", language)
        case let .http(status, detail):
            switch status {
            case 401 where attempt == .apple:
                return appleFailed(language)
            case 401:
                return L10n.string("Wrong email or password.", language)
            case 403 where detail.lowercased().contains("disabled"):
                return L10n.string("This account is disabled. Ask the Blinder team for help.", language)
            case 403 where error.isFamilyAccount:
                return familyAccount(language)
            case 409:
                return L10n.string("An account with this email already exists. Sign in instead.", language)
            case 422:
                return L10n.string("Check your email and password, then try again.", language)
            case 429:
                return L10n.string("Too many tries. Wait a minute, then try again.", language)
            case 503 where attempt == .apple:
                return L10n.string("Sign in with Apple is not set up on this server. Use your email instead.", language)
            default:
                return L10n.string("Something went wrong. Please try again.", language)
            }
        }
    }
}
