import Foundation
import Observation

/// Settings → Sound alerts. The master switch is the UserDefaults Bool `feature.soundAlerts` (the
/// name the remote feature switches use, ~/.run/contracts: another layer may force it off), read at
/// every use, so a change applies within a quarter of a second; off = the microphone is only used
/// for questions, nothing is listened to or logged. The per-sound switches only silence the alert.
@Observable
final class SoundSettings {
    static let enabledKey = "feature.soundAlerts"
    @ObservationIgnored private let defaults: UserDefaults

    /// Listen for sounds while the camera runs (on unless the key says false).
    var enabled: Bool {
        get { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.enabledKey) }
    }

    /// The sounds switched off (none at first: every kind is on by default).
    var off: Set<SoundKind> { didSet { defaults.set(off.map(\.rawValue).sorted(), forKey: Keys.off) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        off = Set((defaults.stringArray(forKey: Keys.off) ?? []).compactMap(SoundKind.init(rawValue:)))
    }

    func isOn(_ kind: SoundKind) -> Bool { !off.contains(kind) }

    func set(_ kind: SoundKind, on: Bool) {
        if on { off.remove(kind) } else { off.insert(kind) }
    }

    private enum Keys {
        static let off = "sound.off"
    }
}
