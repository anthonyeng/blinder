import AuthenticationServices
import CryptoKit
import Foundation

/// What the app keeps from a Sign in with Apple answer.
nonisolated struct AppleCredential: Sendable, Equatable {
    /// Apple's signed identity token (a JWT). The server checks it with Apple's public keys.
    let identityToken: String
    /// Only given on the very first sign-in with this app, so it is sent to the server then.
    let name: String?
}

/// Sign in with Apple helpers.
///
/// The nonce ties Apple's identity token to this one sign-in: the app makes a random raw
/// nonce, gives Apple its SHA-256 (lowercase hex), and sends the raw nonce to the server,
/// which checks that the token's `nonce` claim is SHA-256(raw nonce). A copied identity token
/// is useless without the raw nonce that only this sign-in knew.
nonisolated enum AppleSignIn {
    private static let nonceCharacters = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-._")

    /// A random nonce from the system's cryptographically secure generator.
    static func randomNonce(length: Int = 32) -> String {
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in
            nonceCharacters[Int.random(in: 0..<nonceCharacters.count, using: &generator)]
        })
    }

    /// SHA-256 as lowercase hex — what goes into `ASAuthorizationAppleIDRequest.nonce`.
    static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Reads Apple's answer; nil when it is not an Apple ID credential with a token.
    static func credential(from authorization: ASAuthorization) -> AppleCredential? {
        guard let apple = authorization.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = apple.identityToken,
              let token = String(data: tokenData, encoding: .utf8), !token.isEmpty
        else { return nil }
        return AppleCredential(identityToken: token, name: displayName(apple.fullName))
    }

    /// "Maya Haddad" from Apple's name parts (≤ 120 characters, the server's limit); nil when empty.
    static func displayName(_ components: PersonNameComponents?) -> String? {
        guard let components else { return nil }
        let name = components.formatted(.name(style: .medium)).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : String(name.prefix(120))
    }
}
