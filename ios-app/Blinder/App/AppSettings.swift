import Foundation
import Observation

/// User settings, saved in UserDefaults. The account token is NOT here: it lives in the Keychain.
@Observable
final class AppSettings {
    private let defaults: UserDefaults

    /// Settings → Advanced → Server address. Empty: use the address built into the app.
    var serverOverride: String { didSet { defaults.set(serverOverride, forKey: Keys.serverOverride) } }
    /// Language the user speaks and hears.
    var language: AppLanguage { didSet { defaults.set(language.rawValue, forKey: Keys.language) } }
    /// AVSpeechSynthesizer rate multiplier for the offline voice (1.0 = normal).
    var speechRate: Double { didSet { defaults.set(speechRate, forKey: Keys.speechRate) } }
    /// Proactive "Door ahead" warnings (Phase 6 bonus).
    var doorWarnings: Bool { didSet { defaults.set(doorWarnings, forKey: Keys.doorWarnings) } }
    /// Test mode: record every walk to a .mov for the test set.
    var recordWalks: Bool { didSet { defaults.set(recordWalks, forKey: Keys.recordWalks) } }

    /// The server address built into this build: `BLINDER_SERVER_URL` in Config/*.xcconfig,
    /// copied into Info.plist as `BlinderServerURL`.
    @ObservationIgnored let builtInServerURL: String

    /// Where the app sends its requests.
    var serverAddress: String {
        let override = serverOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        return override.isEmpty ? builtInServerURL : override
    }

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        self.defaults = defaults
        // The address that QR pairing used to store: it pointed at one Wi-Fi network and would
        // now silently override the built-in address, so it is dropped.
        defaults.removeObject(forKey: Keys.legacyServerURL)
        serverOverride = defaults.string(forKey: Keys.serverOverride) ?? ""
        builtInServerURL = (bundle.object(forInfoDictionaryKey: "BlinderServerURL") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        language = defaults.string(forKey: Keys.language).flatMap(AppLanguage.init(rawValue:))
            ?? AppLanguage.fromSystem()
        speechRate = defaults.object(forKey: Keys.speechRate) as? Double ?? 1.0
        doorWarnings = defaults.object(forKey: Keys.doorWarnings) as? Bool ?? true
        recordWalks = defaults.bool(forKey: Keys.recordWalks)
    }

    private enum Keys {
        static let serverOverride = "serverOverride"
        static let legacyServerURL = "serverURL"
        static let language = "language"
        static let speechRate = "speechRate"
        static let doorWarnings = "doorWarnings"
        static let recordWalks = "recordWalks"
    }
}
