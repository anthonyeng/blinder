import CoreGraphics

/// Decides when a detected door deserves a warning ("Door, 2 meters ahead." on the phone, three
/// taps on the watch).
///
/// A door must be confident, roughly centred and estimated within 2 m (its box against a door's
/// real size, Detection/Distance.swift) for 3 processed frames in a row — one lucky detection is
/// not enough. After an alert, a cooldown stops Blinder from repeating itself while the user
/// walks through the same door.
///
/// Pure value type: fed with detections and a clock, fully unit-tested.
nonisolated struct DoorAlertPolicy: Sendable {
    struct Configuration: Sendable, Equatable {
        var minConfidence = 0.5
        /// Horizontal centre of the box must be in this range (0 = left edge, 1 = right edge).
        var centerRange: ClosedRange<Double> = 0.25...0.75
        /// Near: the door is estimated this many metres away, or nearer.
        var maxDistance = 2.0
        /// A box this big fills the whole view: from that close a door and a blank wall look the
        /// same to the model (and the cane already touches it), so it never counts.
        var maxArea = 0.9
        /// Frames flatter than this (Laplacian variance, same scale as the keep filter) cannot
        /// show a door frame or handle; the model sees "doors" in blank walls, so they never count.
        var minSharpness = 40.0
        var consecutiveFrames = 3
        /// Seconds of silence after an alert.
        var cooldown = 10.0
    }

    struct Detection: Sendable, Equatable {
        var confidence: Double
        /// Normalized box, origin top-left (the API's convention).
        var box: CGRect

        var area: Double { box.width * box.height }
        var centerX: Double { box.midX }
    }

    let configuration: Configuration
    /// The camera's field of view, for the distance (`CameraOptics.current` while it runs).
    var optics: CameraOptics
    private(set) var streak = 0
    private(set) var lastAlertAt: Double?

    init(configuration: Configuration = Configuration(), optics: CameraOptics = .typical) {
        self.configuration = configuration
        self.optics = optics
    }

    /// Feeds the detections of one processed frame. Returns the door to announce, or nil.
    /// `sharpness` is the frame's Metal score; a flat frame (wall, ceiling, covered lens) breaks
    /// the streak whatever the model says.
    mutating func update(detections: [Detection], sharpness: Double, at time: Double) -> Detection? {
        let candidate = sharpness < configuration.minSharpness
            ? nil
            : detections.filter(qualifies).min { metres(to: $0) < metres(to: $1) }

        guard let candidate else {
            streak = 0
            return nil
        }
        streak += 1
        guard streak >= configuration.consecutiveFrames else { return nil }
        if let lastAlertAt, time - lastAlertAt < configuration.cooldown {
            return nil
        }
        lastAlertAt = time
        streak = 0
        return candidate
    }

    /// The other door source (the door model or the item detectors) just warned: rest too, so
    /// one door gets one warning.
    mutating func rest(from time: Double) {
        lastAlertAt = max(lastAlertAt ?? time, time)
        streak = 0
    }

    /// The "door" boxes of an item-detection packet (Everyday owns doors there), as detections.
    static func detections(in packet: DetectionPacket) -> [Detection] {
        packet.items.compactMap { item in
            guard item.id == "door", let box = item.box else { return nil }
            return Detection(confidence: item.conf, box: box)
        }
    }

    /// How far the door is: its box against a door's real size (2.03 × 0.85 m).
    func metres(to detection: Detection) -> Double {
        Distance.metres(to: detection.box, size: .door, optics: optics)
    }

    func qualifies(_ detection: Detection) -> Bool {
        detection.confidence >= configuration.minConfidence
            && configuration.centerRange.contains(detection.centerX)
            && detection.area <= configuration.maxArea
            && metres(to: detection) <= configuration.maxDistance
    }
}
