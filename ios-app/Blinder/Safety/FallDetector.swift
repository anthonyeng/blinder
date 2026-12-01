import Foundation

/// One CoreMotion device-motion reading, reduced to what the detectors need (in g and rad/s).
nonisolated struct MotionSample: Sendable, Equatable {
    /// Seconds (CoreMotion's timestamp: time since boot).
    let t: Double
    /// |userAcceleration|: the phone's own acceleration, gravity removed. About 0 when still.
    let userG: Double
    /// |userAcceleration + gravity|: about 1 when still or moving steadily, about 0 in free fall.
    let totalG: Double
    /// |rotationRate|
    let rotation: Double

    init(t: Double, userG: Double, totalG: Double, rotation: Double = 0) {
        self.t = t
        self.userG = userG
        self.totalG = totalG
        self.rotation = rotation
    }
}

/// A fall: an impact, then the phone lay (mostly) still.
nonisolated struct FallEvent: Sendable, Equatable {
    /// The strongest acceleration around the impact, in g.
    let impactG: Double
    /// How long it was still afterwards, in seconds.
    let stillSeconds: Double
}

/// Finds falls in device motion (50 readings per second), with no ML and no permission:
///
/// 1. **Impact**: |userAcceleration| ≥ 2.5 g within 1 s after a free fall (total < 0.3 g for at
///    least 0.15 s, a drop of 11 cm or more), or ≥ 3.5 g with no free fall at all (a fall with
///    the phone in a pocket is not a clean free fall).
/// 2. **Then still**: after 1 s for the bounces, 10 s in which the phone moved for less than 1 s
///    in total (moving = more than 0.1 g, or turning faster than 0.6 rad/s).
///
/// What does not fire: walking and running (peaks, but never still afterwards), sitting down
/// (about 1.5–2.5 g with no free fall), putting the phone on a table (well under 1 g), and a
/// short drop onto a table from under 11 cm (too short a free fall for 2.5 g to count).
nonisolated struct FallDetector: Sendable {
    nonisolated struct Configuration: Sendable {
        var impactG = 2.5
        var hardImpactG = 3.5
        var freeFallG = 0.3
        var minFreeFall = 0.15
        /// The impact must come within this long after the free fall ended.
        var freeFallToImpact = 1.0
        var settle = 1.0
        var stillDuration = 10.0
        var stillUserG = 0.1
        var stillRotation = 0.6
        var maxMovingTime = 1.0
    }

    var configuration = Configuration()

    private var freeFallStart: Double?
    private var freeFallLast: Double?
    private var lastFreeFallEnd: Double?
    // swiftlint:disable:next large_tuple
    private var impact: (at: Double, peak: Double, moving: Double)?
    private var lastT: Double?

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// Whether an impact was seen and the detector is waiting to see if the phone stays still.
    var isWatchingImpact: Bool { impact != nil }

    /// Feeds one reading; returns a fall once its still period is complete.
    mutating func add(_ sample: MotionSample) -> FallEvent? {
        let dt = lastT.map { min(max(sample.t - $0, 0), 0.1) } ?? 0
        lastT = sample.t
        let config = configuration

        // Free-fall runs: remember when the last long-enough one ended.
        if sample.totalG < config.freeFallG {
            if freeFallStart == nil { freeFallStart = sample.t }
            freeFallLast = sample.t
        } else if let start = freeFallStart, let last = freeFallLast {
            if last - start >= config.minFreeFall { lastFreeFallEnd = last }
            freeFallStart = nil
            freeFallLast = nil
        }

        if let current = impact {
            let sinceImpact = sample.t - current.at
            if sinceImpact < config.settle {
                impact?.peak = max(current.peak, sample.userG)
                return nil
            }
            let moving = sample.userG > config.stillUserG || sample.rotation > config.stillRotation
            let movingTime = current.moving + (moving ? dt : 0)
            if movingTime > config.maxMovingTime {
                impact = nil // up and moving: not a fall that needs help
                return nil
            }
            impact?.moving = movingTime
            if sinceImpact >= config.settle + config.stillDuration {
                impact = nil
                lastFreeFallEnd = nil
                return FallEvent(impactG: (current.peak * 10).rounded() / 10, stillSeconds: config.stillDuration)
            }
            return nil
        }

        let afterFreeFall = lastFreeFallEnd.map { sample.t - $0 <= config.freeFallToImpact } ?? false
        if sample.userG >= config.hardImpactG || (sample.userG >= config.impactG && afterFreeFall) {
            impact = (sample.t, sample.userG, 0)
        }
        return nil
    }

    /// Forget everything (after a check-in, or when motion restarts).
    mutating func reset() {
        freeFallStart = nil
        freeFallLast = nil
        lastFreeFallEnd = nil
        impact = nil
        lastT = nil
    }
}

/// "Not moving": no significant movement (above 0.1 g or 0.6 rad/s: a step, a turn, picking the
/// phone up) for 15 minutes while the camera runs. Steps come from the same readings: every step
/// shakes the phone well above 0.1 g, so no pedometer (and no Motion permission) is needed.
nonisolated struct StillnessDetector: Sendable {
    var limit: Double = 15 * 60
    var movingUserG = 0.1
    var movingRotation = 0.6

    private var stillSince: Double?
    private var fired = false

    init(limit: Double = 15 * 60) {
        self.limit = limit
    }

    /// Feeds one reading; returns the minutes without moving, once, when the limit is reached.
    mutating func add(_ sample: MotionSample) -> Double? {
        if sample.userG > movingUserG || sample.rotation > movingRotation {
            stillSince = sample.t
            fired = false
            return nil
        }
        guard let since = stillSince else {
            stillSince = sample.t
            return nil
        }
        guard !fired, sample.t - since >= limit else { return nil }
        fired = true
        return ((sample.t - since) / 60).rounded()
    }

    /// Start counting again from this reading (camera started, or the person said "I'm OK").
    mutating func reset() {
        stillSince = nil
        fired = false
    }
}
