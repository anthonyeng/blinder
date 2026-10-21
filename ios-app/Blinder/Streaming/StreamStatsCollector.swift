import Foundation

/// Counts what the frame pipeline did during the last second and turns it into the `stats`
/// packet the phone publishes on LiveKit (docs/API.md) and shows on its status screen.
nonisolated struct StreamStatsCollector: Sendable {
    private var windowStart: Double?
    private var cameraFrames = 0
    private var sentFrames = 0
    private var droppedBlurry = 0
    private var droppedRepeat = 0
    private var droppedPrivacy = 0
    private var facesBlurred = 0
    private var enhanced = 0
    private var sharpnessSum = 0.0
    private var brightnessSum = 0.0

    mutating func cameraFrame(at time: Double) {
        if windowStart == nil { windowStart = time }
        cameraFrames += 1
    }

    mutating func dropped(_ reason: KeepPolicy.DropReason) {
        switch reason {
        case .blurry: droppedBlurry += 1
        case .repeated: droppedRepeat += 1
        case .tooSoon: break // expected: the camera runs faster than we send
        }
    }

    /// A frame was dropped because face detection failed (privacy: fail closed).
    mutating func droppedForPrivacy() {
        droppedPrivacy += 1
    }

    mutating func sent(_ scores: FrameScores, faces: Int, enhanced wasEnhanced: Bool) {
        sentFrames += 1
        facesBlurred += faces
        if wasEnhanced { enhanced += 1 }
        sharpnessSum += scores.sharpness
        brightnessSum += scores.brightness
    }

    /// Returns a packet once at least a second has passed, and starts a new window.
    mutating func snapshotIfDue(at time: Double, wallClock: Date = Date(), thermal: String) -> StreamStatsPacket? {
        guard let windowStart, time - windowStart >= 1 else { return nil }
        let seconds = time - windowStart
        let packet = StreamStatsPacket(
            t: Int64(wallClock.timeIntervalSince1970 * 1000),
            cameraFps: Self.round(Double(cameraFrames) / seconds),
            sentFps: Self.round(Double(sentFrames) / seconds),
            droppedBlurry: droppedBlurry,
            droppedRepeat: droppedRepeat,
            facesBlurred: facesBlurred,
            avgSharpness: Self.round(sentFrames > 0 ? sharpnessSum / Double(sentFrames) : 0),
            avgBrightness: Self.round(sentFrames > 0 ? brightnessSum / Double(sentFrames) : 0, places: 3),
            enhanced: enhanced,
            thermal: thermal
        )
        self = StreamStatsCollector()
        self.windowStart = time
        return packet
    }

    var privacyDrops: Int { droppedPrivacy }

    private static func round(_ value: Double, places: Int = 1) -> Double {
        let factor = pow(10, Double(places))
        return (value * factor).rounded() / factor
    }
}

nonisolated extension ProcessInfo.ThermalState {
    /// The names used in the `stats` packet.
    var apiName: String {
        switch self {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}
