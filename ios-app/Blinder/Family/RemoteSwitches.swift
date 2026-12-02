import Foundation
import Observation

/// The phone's feature switches (contract: GET /api/device/features). Each is a UserDefaults Bool named
/// `feature.<key>`; the code of each feature reads it, and its Settings switch writes it.
nonisolated enum FeatureKey: String, CaseIterable, Sendable {
    case soundAlerts, objectFinder
    case depth, pointing, documents
    case colors, light, pedestrianLight
    case narration, photoDescribe
    case locationSharing, familyMessages

    var defaultsKey: String { RemoteSwitches.defaultsKey(rawValue) }

    /// The value a switch has before the person ever touches it (only the family link's two are
    /// known here: the other features set their own).
    var defaultValue: Bool {
        self != .locationSharing // location sharing starts OFF, everything else ON
    }

    /// The feature's name in Settings → "Turned off by Blinder support".
    func name(_ language: AppLanguage) -> String {
        switch self {
        case .soundAlerts: FamilyText.string("Sound alerts", language)
        case .objectFinder: FamilyText.string("Object finder", language)
        case .depth: FamilyText.string("Distances", language)
        case .pointing: FamilyText.string("What am I pointing at", language)
        case .documents: FamilyText.string("Reading documents", language)
        case .colors: FamilyText.string("Colors", language)
        case .light: FamilyText.string("Light detector", language)
        case .pedestrianLight: FamilyText.string("Pedestrian lights", language)
        case .narration: FamilyText.string("Narration", language)
        case .photoDescribe: FamilyText.string("Photo descriptions", language)
        case .locationSharing: FamilyText.string("Location sharing", language)
        case .familyMessages: FamilyText.string("Family messages", language)
        }
    }
}

/// Blinder support's remote switches, applied to UserDefaults.
///
/// While the server says `false` for a key, `feature.<key>` is forced to false and the person's own
/// value is kept in `feature.<key>.ownValue` (absent when they never set one). When the server stops
/// forcing it (`true`, or the key is missing), the own value comes back (or the key is removed again,
/// so the feature's own default applies). Works for any key, also for features whose code is not in
/// this build yet: they only ever read `feature.<key>`.
nonisolated struct RemoteSwitches {
    /// The keys forced off right now. Outside the `feature.` names, so no feature key can collide.
    static let forcedListKey = "featureSwitches.forcedBySupport"

    let defaults: UserDefaults

    static func defaultsKey(_ key: String) -> String { "feature.\(key)" }
    static func ownValueKey(_ key: String) -> String { "feature.\(key).ownValue" }

    /// Keys look like the contract's (`pedestrianLight`): letters, digits and `_`, at most 50.
    static func isValidKey(_ key: String) -> Bool {
        !key.isEmpty && key.count <= 50 && key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    var forcedKeys: Set<String> {
        Set(defaults.stringArray(forKey: Self.forcedListKey) ?? [])
    }

    /// Applies the server's answer: forces the `false` keys, restores the ones no longer forced.
    /// Returns what changed.
    @discardableResult
    func apply(_ features: [String: Bool]) -> (forced: Set<String>, restored: Set<String>) {
        let wanted = Set(features.filter { !$0.value }.keys.filter(Self.isValidKey))
        let current = forcedKeys
        let newlyForced = wanted.subtracting(current)
        let restored = current.subtracting(wanted)
        for key in newlyForced {
            if let own = defaults.object(forKey: Self.defaultsKey(key)) as? Bool {
                defaults.set(own, forKey: Self.ownValueKey(key))
            } else {
                defaults.removeObject(forKey: Self.ownValueKey(key))
            }
        }
        // The list first: anything watching for changes sees the new list with the new values.
        defaults.set(wanted.sorted(), forKey: Self.forcedListKey)
        for key in restored {
            restore(key)
        }
        reassert()
        return (newlyForced, restored)
    }

    /// Every forced key back to false. A `true` found there was written while it was forced (an
    /// older Settings switch, or a feature's own code): it becomes the person's own value.
    func reassert() {
        for key in forcedKeys {
            let name = Self.defaultsKey(key)
            let value = defaults.object(forKey: name) as? Bool
            guard value != false else { continue }
            // False first: every write is announced at once (UserDefaults.didChangeNotification), and
            // whoever listens must already find the switch off.
            defaults.set(false, forKey: name)
            if value == true {
                defaults.set(true, forKey: Self.ownValueKey(key))
            }
        }
    }

    /// The person changed a switch: while it is forced, only the own value changes.
    func setOwnValue(_ key: String, _ on: Bool) {
        if forcedKeys.contains(key) {
            defaults.set(on, forKey: Self.ownValueKey(key))
        } else {
            defaults.set(on, forKey: Self.defaultsKey(key))
        }
    }

    /// The person's own value: what `feature.<key>` says, or what it will say again once support
    /// stops forcing it. Nil when they never chose.
    func ownValue(_ key: String) -> Bool? {
        let name = forcedKeys.contains(key) ? Self.ownValueKey(key) : Self.defaultsKey(key)
        return defaults.object(forKey: name) as? Bool
    }

    /// Whether the feature may run: false while forced, else the stored value or `defaultValue`.
    func isOn(_ key: String, default defaultValue: Bool) -> Bool {
        if forcedKeys.contains(key) { return false }
        return defaults.object(forKey: Self.defaultsKey(key)) as? Bool ?? defaultValue
    }

    private func restore(_ key: String) {
        if let own = defaults.object(forKey: Self.ownValueKey(key)) as? Bool {
            defaults.set(own, forKey: Self.defaultsKey(key))
        } else {
            defaults.removeObject(forKey: Self.defaultsKey(key))
        }
        defaults.removeObject(forKey: Self.ownValueKey(key))
    }
}

/// The switches for SwiftUI: which keys support has turned off, and the value of each switch.
/// Re-forces a forced key at once when anything writes `true` to it (any UserDefaults change).
@Observable
final class FeatureSwitchBoard {
    private(set) var forced: Set<String>
    /// Bumped on every UserDefaults change, so views bound to a switch re-read it.
    private(set) var revision = 0

    @ObservationIgnored let switches: RemoteSwitches
    @ObservationIgnored private var observer: (any NSObjectProtocol)?
    @ObservationIgnored private var applying = false

    init(defaults: UserDefaults = .standard) {
        switches = RemoteSwitches(defaults: defaults)
        forced = switches.forcedKeys
        switches.reassert()
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.defaultsChanged() }
        }
    }

    func isForced(_ key: String) -> Bool { forced.contains(key) }
    func isForced(_ key: FeatureKey) -> Bool { isForced(key.rawValue) }

    func isOn(_ key: String, default defaultValue: Bool) -> Bool {
        _ = revision
        return switches.isOn(key, default: defaultValue)
    }

    func isOn(_ key: FeatureKey) -> Bool { isOn(key.rawValue, default: key.defaultValue) }

    /// The person's choice in Settings (kept aside while support forces the switch off).
    func set(_ key: String, on: Bool) {
        switches.setOwnValue(key, on)
        revision += 1
    }

    func set(_ key: FeatureKey, on: Bool) { set(key.rawValue, on: on) }

    /// GET /api/device/features answered.
    @discardableResult
    func apply(_ features: [String: Bool]) -> (forced: Set<String>, restored: Set<String>) {
        applying = true
        defer { applying = false }
        let changes = switches.apply(features)
        forced = switches.forcedKeys
        revision += 1
        if !changes.forced.isEmpty || !changes.restored.isEmpty {
            let forcedNames = changes.forced.sorted().joined(separator: ","), restoredNames = changes.restored.sorted().joined(separator: ",")
            Log.app.notice("Remote switches: forced [\(forcedNames, privacy: .public)], restored [\(restoredNames, privacy: .public)]")
        }
        return changes
    }

    private func defaultsChanged() {
        guard !applying else { return } // our own writes (they announce themselves synchronously)
        applying = true
        defer { applying = false }
        switches.reassert()
        let now = switches.forcedKeys
        if now != forced { forced = now }
        revision += 1
    }
}
