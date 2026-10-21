import Foundation
import SwiftUI

/// The three languages Blinder speaks and understands (hard rule 6).
nonisolated enum AppLanguage: String, CaseIterable, Codable, Sendable, Identifiable {
    case english = "en"
    case french = "fr"
    case arabic = "ar"

    var id: String { rawValue }

    /// Locale used for speech-to-text and text-to-speech.
    var speechLocale: Locale {
        switch self {
        case .english: Locale(identifier: "en-US")
        case .french: Locale(identifier: "fr-FR")
        case .arabic: Locale(identifier: "ar-SA")
        }
    }

    /// BCP-47 voice language for AVSpeechSynthesizer.
    var voiceLanguage: String { speechLocale.identifier(.bcp47) }

    /// Arabic is written right to left.
    var layoutDirection: LayoutDirection { self == .arabic ? .rightToLeft : .leftToRight }

    /// The language's own name, shown in the picker so each user can find theirs.
    var nativeName: String {
        switch self {
        case .english: "English"
        case .french: "Français"
        case .arabic: "العربية"
        }
    }

    /// The language chosen in Settings (read straight from UserDefaults, for code that has no
    /// access to `AppSettings`, such as error messages).
    static var current: AppLanguage {
        UserDefaults.standard.string(forKey: "language").flatMap(AppLanguage.init(rawValue:)) ?? fromSystem()
    }

    /// Best match for the phone's preferred languages; English when none of ours is preferred.
    static func fromSystem(_ preferred: [String] = Locale.preferredLanguages) -> AppLanguage {
        for identifier in preferred {
            let code = Locale(identifier: identifier).language.languageCode?.identifier ?? ""
            if let match = AppLanguage(rawValue: code) {
                return match
            }
        }
        return .english
    }
}

/// Looks up a string from Localizable.xcstrings in a specific language, independent of the
/// phone's system language (the user can pick Blinder's language in Settings).
nonisolated enum L10n {
    static func string(_ key: String.LocalizationValue, _ language: AppLanguage) -> String {
        var resource = LocalizedStringResource(key)
        resource.locale = Locale(identifier: language.rawValue)
        return String(localized: resource)
    }
}
