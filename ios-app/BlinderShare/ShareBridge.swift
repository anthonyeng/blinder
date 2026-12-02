import Foundation
import Security

/// What the Blinder app shares with its Share extension ("Share → Blinder"), in the share build only
/// (project-share.tmp.yml): the account token in a shared Keychain access group, and the server
/// address and language in the App Group's defaults. The extension never signs in by itself.
nonisolated enum ShareBridge {
    /// `$(AppIdentifierPrefix)$(BLINDER_BUNDLE_ID).shared`, from Info.plist.
    static var keychainGroup: String? { Bundle.main.object(forInfoDictionaryKey: "BlinderKeychainGroup") as? String }
    /// `group.$(BLINDER_BUNDLE_ID)` (the same App Group as the Apple Watch app), from Info.plist.
    static var appGroup: String? { Bundle.main.object(forInfoDictionaryKey: "BlinderAppGroup") as? String }

    private static let service = "edu.blinder.share"
    private static let tokenAccount = "account-token"
    private static let serverKey = "share.serverAddress"
    private static let languageKey = "share.language"

    // MARK: - The app writes

    /// Called by the app whenever the sign-in, the server address or the language changes;
    /// a nil token (signed out) removes the shared copy.
    static func publish(token: String?, server: String, language: String) {
        guard let group = keychainGroup else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: tokenAccount,
            kSecAttrAccessGroup as String: group,
        ]
        SecItemDelete(query as CFDictionary)
        if let token {
            var attributes = query
            attributes[kSecValueData as String] = Data(token.utf8)
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(attributes as CFDictionary, nil)
        }
        let defaults = appGroup.flatMap(UserDefaults.init(suiteName:))
        defaults?.set(server, forKey: serverKey)
        defaults?.set(language, forKey: languageKey)
    }

    // MARK: - The extension reads

    static func token() -> String? {
        guard let group = keychainGroup else { return nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: tokenAccount,
            kSecAttrAccessGroup as String: group,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func serverURL() -> URL? {
        let address = appGroup.flatMap(UserDefaults.init(suiteName:))?.string(forKey: serverKey) ?? ""
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), url.host != nil else { return nil }
        return url
    }

    static func language() -> AppLanguage {
        appGroup.flatMap(UserDefaults.init(suiteName:))?.string(forKey: languageKey).flatMap(AppLanguage.init(rawValue:))
            ?? AppLanguage.fromSystem()
    }
}
