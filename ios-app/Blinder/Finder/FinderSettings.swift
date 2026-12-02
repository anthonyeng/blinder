import Foundation

/// Settings → Find an object: the UserDefaults Bool `feature.objectFinder` (the remote feature
/// switches' name; another layer may force it off). Read at every use: off = "Find my cup" goes to
/// the server like any question, and a finder that is running stops at its next step.
nonisolated struct FinderSettings: Sendable {
    static let enabledKey = "feature.objectFinder"

    static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }
}
