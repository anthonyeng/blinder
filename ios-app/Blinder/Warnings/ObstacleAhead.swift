import CoreMedia
import Foundation
import Synchronization

/// "Something right in front of you" (12-02, the user: "tell me when I'm close to a wall or something,
/// so I don't hit anything"). Doors, vehicles, stairs and the detector classes warn on their own; a
/// wall or an unlabelled thing never did. This one needs no label: it reads where the camera's
/// autofocus put the lens (the iPhone 15 has no LiDAR), and warns when the lens says "about one step"
/// and the picture agrees that you are facing something.
///
/// Settings → "Obstacle warnings" (`feature.obstacleAhead`, on by default), read at every check.
nonisolated enum ObstacleSwitch {
    static let key = "feature.obstacleAhead"
    static let defaultValue = true

    static func isOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? defaultValue
    }
}

/// The autofocus lens position as a distance, for the iPhone 15's main (wide) camera.
///
/// AN ESTIMATE, to be tuned from the `obstacle.check` log lines: `AVCaptureDevice.lensPosition` runs
/// from 0 (the closest focus) to 1 (far). The lens is assumed to move linearly in dioptres (1 / metres)
/// between the closest focus distance (`minimumFocusDistance`, about 0.2 m on the iPhone 15's main
/// camera; 0.2 m when the device does not say) at 0 and infinity at 1:
///
///     metres = closest / (1 − lensPosition)
///
/// So with 0.2 m: 0.50 → 0.4 m, 0.75 → 0.8 m (about one step, `ObstaclePolicy.nearMetres`),
/// 0.87 → 1.5 m (`farMetres`), 0.95 → 4 m.
nonisolated enum LensDistance {
    /// When the device does not report its closest focus distance.
    static let defaultClosestMetres = 0.2

    static func metres(lensPosition: Float, closestMetres: Double = defaultClosestMetres) -> Double {
        let position = Double(min(max(lensPosition, 0), 1))
        guard position < 0.999 else { return .infinity }
        return max(closestMetres, 0.01) / (1 - position)
    }
}

/// The lens as the camera last reported it (CameraController publishes it by key-value observing).
nonisolated struct LensReading: Sendable, Equatable {
    var position: Float
    /// `isAdjustingFocus`: the lens is moving now.
    var adjusting: Bool
    /// Host-clock seconds (the frames' clock) when the lens last stopped adjusting; nil: not yet seen.
    var lastAdjustEndedAt: Double?
    var closestMetres: Double = LensDistance.defaultClosestMetres

    private static let latest = Mutex<LensReading?>(nil)

    /// The latest reading while the camera runs; nil before the first one.
    static var current: LensReading? { latest.withLock { $0 } }

    static func publish(_ update: (inout LensReading) -> Void, initial: LensReading) {
        latest.withLock { value in
            var reading = value ?? initial
            update(&reading)
            value = reading
        }
    }

    static func clear() {
        latest.withLock { $0 = nil }
    }

    /// The host clock the frames' timestamps use.
    static var hostNow: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }
}

/// Decides when to say "Careful, something right in front of you, about one step." Pure value type,
/// fed a check about five times a second (FramePipeline), fully unit-tested.
///
/// A check is a hit when the lens is still (not adjusting, and 0.5 s since it last moved), the lens
/// says `nearMetres` or nearer, and the picture agrees: the depth map says the centre is the nearest
/// thing (`depthAgrees`, when depth runs), or — without depth — the frame has been steady (low
/// novelty) for 0.6 s, i.e. you are facing something. It fires on 2 hits in the last 3 checks, once per
/// approach (it re-arms only after the lens has said farther than `farMetres` for 1.5 s), never within
/// 6 s of its last warning, and not within 3 s of a door warning (the door has its own sentence).
nonisolated struct ObstaclePolicy: Sendable {
    struct Configuration: Sendable, Equatable {
        /// "Near": about one step (Warnings/StepWords.swift, 0.7 m a step).
        var nearMetres = 0.8
        /// "Far" for re-arming: the lens must say farther than this …
        var farMetres = 1.5
        /// … for this long.
        var rearmAfter = 1.5
        /// The lens must have stopped moving this long ago.
        var lensSettle = 0.5
        /// Frame novelty (FrameScores, 0…1) under this counts as steady …
        var steadyNovelty = 0.04
        /// … for this long.
        var steadyFor = 0.6
        var hitsNeeded = 2
        var window = 3
        /// Seconds between two warnings.
        var cooldown = 6.0
        /// No warning this soon after a door warning.
        var doorQuiet = 3.0
    }

    /// One check's inputs.
    struct Check: Sendable, Equatable {
        var lens: LensReading?
        /// The frame's novelty (FrameScores.novelty).
        var novelty: Double
        /// The depth map's vote: true = the centre is the nearest large region, false = it is not,
        /// nil = no depth (off, hot phone, not loaded yet).
        var depthAgrees: Bool?
        /// The Settings switch, read live.
        var enabled: Bool
        var time: Double
    }

    /// What one check decided, for the log line and the tests.
    struct Outcome: Sendable, Equatable {
        var fire: Bool
        var verdict: String
        var metres: Double?
        var lensMoving: Bool
        var steady: Bool
    }

    let configuration: Configuration
    private(set) var recent: [Bool] = []
    private(set) var armed = true
    private(set) var lastFiredAt: Double?
    private var lastDoorAt: Double?
    private var steadySince: Double?
    private var farSince: Double?

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// A door warning was just given (DoorAlertPolicy `.close`): no obstacle warning for this approach.
    mutating func noteDoorWarning(at time: Double) {
        lastDoorAt = time
    }

    mutating func check(_ check: Check) -> Outcome {
        let config = configuration
        let time = check.time
        // Steady: low novelty, continuously.
        if check.novelty < config.steadyNovelty {
            steadySince = steadySince ?? time
        } else {
            steadySince = nil
        }
        let steady = steadySince.map { time - $0 >= config.steadyFor } ?? false
        guard check.enabled else {
            recent = []
            return Outcome(fire: false, verdict: "off", metres: nil, lensMoving: false, steady: steady)
        }
        guard let lens = check.lens else {
            push(false)
            return Outcome(fire: false, verdict: "no_lens", metres: nil, lensMoving: false, steady: steady)
        }
        let metres = LensDistance.metres(lensPosition: lens.position, closestMetres: lens.closestMetres)
        let moving = lens.adjusting || (lens.lastAdjustEndedAt.map { time - $0 < config.lensSettle } ?? false)

        // Re-arming: the lens has said "far" for a while (only still readings count).
        if !moving {
            if metres > config.farMetres {
                farSince = farSince ?? time
                if let farSince, time - farSince >= config.rearmAfter { armed = true }
            } else {
                farSince = nil
            }
        }

        let verdict: String
        if moving {
            verdict = "lens_moving"
        } else if metres > config.nearMetres {
            verdict = "far"
        } else if check.depthAgrees == false {
            verdict = "depth_disagrees"
        } else if check.depthAgrees == nil, !steady {
            verdict = "not_steady"
        } else {
            verdict = "hit"
        }
        let hit = verdict == "hit"
        push(hit)
        var outcome = Outcome(fire: false, verdict: verdict, metres: metres, lensMoving: moving, steady: steady)
        guard hit else { return outcome }
        if recent.filter(\.self).count < config.hitsNeeded {
            outcome.verdict = "hit_1_of_\(config.hitsNeeded)"
        } else if !armed {
            outcome.verdict = "wait_rearm"
        } else if let lastFiredAt, time - lastFiredAt < config.cooldown {
            outcome.verdict = "cooldown"
        } else if let lastDoorAt, time - lastDoorAt < config.doorQuiet {
            outcome.verdict = "door_recent"
            armed = false // the door's sentence covered this approach
        } else {
            outcome.verdict = "fire"
            outcome.fire = true
            lastFiredAt = time
            armed = false
            farSince = nil
            recent = []
        }
        return outcome
    }

    private mutating func push(_ hit: Bool) {
        recent.append(hit)
        if recent.count > configuration.window { recent.removeFirst(recent.count - configuration.window) }
    }

    /// The `obstacle.check` log line (Console: edu.blinder.app, category warnings) for tonight's tuning.
    static func logLine(_ check: Check, _ outcome: Outcome, depthCentreNearest: Double?) -> String {
        let lens = check.lens.map { String(format: "%.3f", $0.position) } ?? "none"
        let metres = outcome.metres.map { $0.isFinite ? String(format: "%.2f", $0) : "inf" } ?? "none"
        let depth = depthCentreNearest.map { String(format: "%.2f", $0) } ?? "none"
        return "obstacle.check lens=\(lens) est_m=\(metres) adjusting=\(outcome.lensMoving) "
            + "depth_centre_nearest=\(depth) steady=\(outcome.steady) novelty=\(String(format: "%.3f", check.novelty)) "
            + "verdict=\(outcome.verdict)"
    }
}

/// The spoken warning, EN/FR/AR (the distance in steps: one step, Warnings/StepWords.swift).
nonisolated enum ObstacleWarningText {
    static func sentence(_ language: AppLanguage) -> String {
        switch language {
        case .english: "Careful, something right in front of you, about one step."
        case .french: "Attention, quelque chose juste devant vous, à environ un pas."
        case .arabic: "انتبه، يوجد شيء أمامك مباشرة، على بعد خطوة تقريبًا."
        }
    }
}

extension AppModel {
    /// The pipeline's obstacle warning: three strong taps and the sentence at once (it cuts narration
    /// off, like the door warning; the finder's tone gives way in NativeAudio, the watch taps in
    /// WatchLink). Never during an SOS or "Are you OK?", and never "safe", "clear" or "go".
    func handleObstacleAhead(_ metres: Double) {
        guard ObstacleSwitch.isOn() else { return } // switched off since the check
        guard danger.phase == .idle else { return } // an SOS or "Are you OK?" owns the voice
        Log.warnings.notice("obstacle.alert est_m=\(String(format: "%.2f", metres), privacy: .public)")
        feedback.doorAhead()
        let language = settings.language
        Task { await voice.speak(ObstacleWarningText.sentence(language), language: language, priority: .alert) }
    }
}
