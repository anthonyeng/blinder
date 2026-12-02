import Foundation

/// The on/off switches of the three on-phone vision features (Settings → On-phone vision), each a
/// UserDefaults Bool named `feature.<key>` (the family-admin contract: a remote switch layer may force
/// one to false while the server says so). Every feature reads its switch at the moment it is used,
/// so a change applies at once, live, without restarting the camera.
nonisolated enum VisionFeature: String, CaseIterable, Sendable {
    /// Distances and drop-off / head-height warnings from Depth Anything (Depth/). Off until it has
    /// been measured on the phone (`-depthBenchmark`): it is the newest model on the Neural Engine.
    case depth
    /// "What am I pointing at?" (Pointing/).
    case pointing
    /// "Read this", barcodes (Documents/).
    case documents

    var key: String { "feature.\(rawValue)" }

    var defaultValue: Bool {
        switch self {
        case .depth: false
        case .pointing, .documents: true
        }
    }

    func isOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? defaultValue
    }
}
