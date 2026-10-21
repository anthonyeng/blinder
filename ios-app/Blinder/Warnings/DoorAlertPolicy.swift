import CoreGraphics

/// Decides when a detected door deserves a spoken "Door ahead" (Phase 6 bonus).
///
/// A door must be confident, roughly centred, and big in the frame (= close) for several
/// processed frames in a row — one lucky detection is not enough. After an alert, a cooldown
/// stops Blinder from repeating itself while the user walks through the same door.
///
/// Pure value type: fed with detections and a clock, fully unit-tested.
nonisolated struct DoorAlertPolicy: Sendable {
    struct Configuration: Sendable, Equatable {
        var minConfidence = 0.5
        /// Horizontal centre of the box must be in this range (0 = left edge, 1 = right edge).
        var centerRange: ClosedRange<Double> = 0.3...0.7
        /// Box area as a fraction of the frame; big = close.
        var minArea = 0.12
        /// A box this big fills the whole view: from that close a door and a blank wall look the
        /// same to the model (and the cane already touches it), so it never counts.
        var maxArea = 0.9
        /// Frames flatter than this (Laplacian variance, same scale as the keep filter) cannot
        /// show a door frame or handle; the model sees "doors" in blank walls, so they never count.
        var minSharpness = 40.0
        var consecutiveFrames = 4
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
    private(set) var streak = 0
    private(set) var lastAlertAt: Double?

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// Feeds the detections of one processed frame. Returns the door to announce, or nil.
    /// `sharpness` is the frame's Metal score; a flat frame (wall, ceiling, covered lens) breaks
    /// the streak whatever the model says.
    mutating func update(detections: [Detection], sharpness: Double, at time: Double) -> Detection? {
        let candidate = sharpness < configuration.minSharpness
            ? nil
            : detections.filter(qualifies).max { $0.area < $1.area }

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

    func qualifies(_ detection: Detection) -> Bool {
        detection.confidence >= configuration.minConfidence
            && configuration.centerRange.contains(detection.centerX)
            && detection.area >= configuration.minArea
            && detection.area <= configuration.maxArea
    }
}
