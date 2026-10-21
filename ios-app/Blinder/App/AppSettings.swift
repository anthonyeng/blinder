import Foundation
import Observation

/// User settings, saved in UserDefaults. The device token is NOT here: it lives in the Keychain.
@Observable
final class AppSettings {
    private let defaults: UserDefaults

    /// Base URL of the Blinder server, e.g. http://172.16.186.59:8000 (set by pairing).
    var serverURL: String { didSet { defaults.set(serverURL, forKey: Keys.serverURL) } }
    /// Language the user speaks and hears.
    var language: AppLanguage { didSet { defaults.set(language.rawValue, forKey: Keys.language) } }
    /// AVSpeechSynthesizer rate multiplier for the offline voice (1.0 = normal).
    var speechRate: Double { didSet { defaults.set(speechRate, forKey: Keys.speechRate) } }
    /// Proactive "Door ahead" warnings (Phase 6 bonus).
    var doorWarnings: Bool { didSet { defaults.set(doorWarnings, forKey: Keys.doorWarnings) } }
    /// Test mode: record every walk to a .mov for the test set.
    var recordWalks: Bool { didSet { defaults.set(recordWalks, forKey: Keys.recordWalks) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        serverURL = defaults.string(forKey: Keys.serverURL) ?? ""
        language = defaults.string(forKey: Keys.language).flatMap(AppLanguage.init(rawValue:))
            ?? AppLanguage.fromSystem()
        speechRate = defaults.object(forKey: Keys.speechRate) as? Double ?? 1.0
        doorWarnings = defaults.object(forKey: Keys.doorWarnings) as? Bool ?? true
        recordWalks = defaults.bool(forKey: Keys.recordWalks)
    }

    private enum Keys {
        static let serverURL = "serverURL"
        static let language = "language"
        static let speechRate = "speechRate"
        static let doorWarnings = "doorWarnings"
        static let recordWalks = "recordWalks"
    }
}
