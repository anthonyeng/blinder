import Foundation

/// The family link's sentences live in their own string catalog, `Family/Family.xcstrings` (EN/FR/AR),
/// so this feature never edits the shared `Localizable.xcstrings`. SwiftUI views use
/// `Text("…", tableName: FamilyText.table)`; code that speaks uses `FamilyText.string`.
nonisolated enum FamilyText {
    static let table = "Family"

    /// A sentence from Family.xcstrings in Blinder's language (not the phone's system language).
    static func string(_ key: String.LocalizationValue, _ language: AppLanguage) -> String {
        String(localized: LocalizedStringResource(key, table: table, locale: Locale(identifier: language.rawValue)))
    }
}
