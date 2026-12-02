import Foundation
import Observation

/// How much live narration says (Settings → Live narration).
nonisolated enum NarrationVerbosity: String, CaseIterable, Sendable, Identifiable {
    /// Only what is near, people coming towards you, and new places. Every 5 s at most.
    case calm
    /// New things around, people counts and motion, new places. Every 3 s at most.
    case normal
    /// Also far things, people moving away and signs read aloud. Every 2 s at most.
    case detailed

    var id: String { rawValue }
}

/// Live narration's settings, in UserDefaults. The on/off switch is `feature.narration`, the key the
/// remote-switch layer may force to false at any time (~/blinder/.run/contracts/family-admin-contract.md):
/// it is read at every use, never cached, so a change applies at once.
@Observable
final class NarrationSettings {
    static let enabledKey = "feature.narration"
    static let verbosityKey = "narration.verbosity"
    static let clockKey = "narration.clockPositions"

    @ObservationIgnored private let defaults: UserDefaults

    var verbosity: NarrationVerbosity {
        didSet { defaults.set(verbosity.rawValue, forKey: Self.verbosityKey) }
    }
    /// "At 11 o'clock" instead of "on your left".
    var clockPositions: Bool {
        didSet { defaults.set(clockPositions, forKey: Self.clockKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        verbosity = defaults.string(forKey: Self.verbosityKey).flatMap(NarrationVerbosity.init(rawValue:)) ?? .normal
        clockPositions = defaults.bool(forKey: Self.clockKey)
    }

    /// The feature switch (on unless someone switched it off).
    var enabled: Bool {
        get { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.enabledKey) }
    }
}
