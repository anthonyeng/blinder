import CoreGraphics

/// Decides when a detected door deserves a warning, in two steps as the person walks up to it:
///
/// - `.headsUp`: estimated within 2 m — three taps on the watch only, the phone stays quiet.
/// - `.close`: estimated within 1.3 m (so it lands at about 1 m at walking pace) — the phone says
///   "Take care, door about two steps ahead." (DoorWarningText, in steps), vibrates, and the watch taps too.
///
/// A door must be confident enough, roughly centred and near (its box against a door's real size,
/// Detection/Distance.swift: the box's height, or its width when the top or bottom is cut off, as
/// it always is within ~1.6 m) in 2 of the last 3 processed frames — one lucky detection is not
/// enough, one missed frame no longer starts it over (12-02 device test at home: "the AI is not
/// detecting doors"; the door model finds 38 % of doors at 0.5, and a plain door close up is a
/// low-texture frame). Every door box is logged as `door.candidate … verdict=…`.
/// Each step warns once per door: not again while that door stays in view, only after it has been
/// out of view for more than 3 s, and never within 10 s of the last warning of that step.
///
/// Pure value type: fed with detections and a clock, fully unit-tested.
nonisolated struct DoorAlertPolicy: Sendable {
    enum Stage: Sendable, Equatable {
        /// Within `headsUpDistance`: the watch taps, the phone stays quiet.
        case headsUp
        /// Within `closeDistance`: the phone speaks and vibrates, the watch taps.
        case close
    }

    struct Configuration: Sendable, Equatable {
        /// From either source: the door model or Everyday's door class (was 0.5: the door model
        /// finds 38 % of doors at 0.5, models/door-yolo/README.md).
        var minConfidence = 0.35
        /// Horizontal centre of the box must be in this range (0 = left edge, 1 = right edge):
        /// the middle 60 % of the picture (was the middle half).
        var centerRange: ClosedRange<Double> = 0.2...0.8
        /// The heads-up: the door is estimated this many metres away, or nearer.
        var headsUpDistance = 2.0
        /// The spoken warning: this near or nearer. Within ~1.2 m a door is wider than the view,
        /// so its box fills the picture and counts as under 1 m (Distance.fillsTheView).
        var closeDistance = 1.3
        /// For the heads-up only: a box this big fills the whole view, too close for a heads-up
        /// (the spoken `.close` warning takes it, behind the texture guard below).
        var maxArea = 0.9
        /// Frames flatter than this (Laplacian variance, same scale as the keep filter) cannot
        /// show a door frame or handle; the model sees "doors" in blank walls and a covered lens
        /// (sharpness 0–5), so they never count. Was 40, the keep filter's "blurry" line: a plain
        /// white door filling the view in a dim room scores below it.
        var minSharpness = 15.0
        /// A step fires when `hitsNeeded` of the last `window` processed frames had its door.
        var hitsNeeded = 2
        var window = 3
        /// Seconds of silence after a warning (per step).
        var cooldown = 10.0
        /// The door counts as gone after this many seconds without any door box: a new door
        /// (or the same one, approached again) may warn again.
        var forgetAfter = 3.0
        /// A door box this confident keeps the door "in view" (lower than `minConfidence`: the
        /// model is less sure of a door that fills the picture).
        var inViewConfidence = 0.3
    }

    struct Detection: Sendable, Equatable {
        var confidence: Double
        /// Normalized box, origin top-left (the API's convention).
        var box: CGRect

        var area: Double { box.width * box.height }
        var centerX: Double { box.midX }
    }

    /// A door to warn about now.
    struct Alert: Sendable, Equatable {
        var stage: Stage
        var detection: Detection
        /// The estimated distance in metres.
        var metres: Double
    }

    /// One step's state: which of the last frames had a qualifying door, its last warning, and
    /// whether it has already warned about the door now in view.
    struct StepState: Sendable, Equatable {
        /// The last `window` frames, oldest first: true when that frame had a qualifying door.
        var recent: [Bool] = []
        var lastAlertAt: Double?
        var warnedThisDoor = false

        /// Qualifying frames among the last few.
        var streak: Int { recent.filter(\.self).count }
    }

    let configuration: Configuration
    /// The camera's field of view, for the distance (`CameraOptics.current` while it runs).
    var optics: CameraOptics
    private(set) var headsUp = StepState()
    private(set) var close = StepState()
    /// The last time a door box was in a sharp frame.
    private(set) var lastSeenAt: Double?

    init(configuration: Configuration = Configuration(), optics: CameraOptics = .typical) {
        self.configuration = configuration
        self.optics = optics
    }

    /// Feeds the detections of one processed frame. Returns the warning to give now, or nil.
    /// `sharpness` is the frame's Metal score; a flat frame (wall, ceiling, covered lens) breaks
    /// the streaks whatever the model says.
    mutating func update(detections: [Detection], sharpness: Double, at time: Double) -> Alert? {
        if let lastSeenAt, time - lastSeenAt > configuration.forgetAfter {
            // The door left the view: the next one (or this one, approached again) may warn.
            headsUp.warnedThisDoor = false
            close.warnedThisDoor = false
        }
        let sharp = sharpness >= configuration.minSharpness
        if sharp, detections.contains(where: { $0.confidence >= configuration.inViewConfidence }) {
            lastSeenAt = time
        }

        // The spoken warning first: when both would fire, the close one wins and the heads-up
        // for that door is no longer needed.
        let closeDoor = sharp ? nearest(detections.filter(qualifiesClose)) : nil
        if let door = Self.step(&close, closeDoor, at: time, configuration: configuration) {
            headsUp.warnedThisDoor = true
            headsUp.recent = []
            return Alert(stage: .close, detection: door, metres: metres(to: door))
        }
        if close.warnedThisDoor {
            headsUp.recent = []
            return nil
        }
        let nearDoor = sharp ? nearest(detections.filter(qualifiesHeadsUp)) : nil
        if let door = Self.step(&headsUp, nearDoor, at: time, configuration: configuration) {
            return Alert(stage: .headsUp, detection: door, metres: metres(to: door))
        }
        return nil
    }

    private func nearest(_ doors: [Detection]) -> Detection? {
        doors.min { metres(to: $0) < metres(to: $1) }
    }

    /// Advances one step's window; returns the door when that step warns now.
    private static func step(_ state: inout StepState, _ candidate: Detection?, at time: Double,
                             configuration: Configuration) -> Detection? {
        state.recent.append(candidate != nil)
        if state.recent.count > configuration.window { state.recent.removeFirst(state.recent.count - configuration.window) }
        guard let candidate, state.streak >= configuration.hitsNeeded, !state.warnedThisDoor else { return nil }
        if let lastAlertAt = state.lastAlertAt, time - lastAlertAt < configuration.cooldown {
            return nil
        }
        state.lastAlertAt = time
        state.warnedThisDoor = true
        state.recent = []
        return candidate
    }

    /// The other door source (the door model or the item detectors) just gave `stage`'s warning:
    /// this one counts it as given too, so one door gets one warning of each kind.
    mutating func rest(_ stage: Stage, from time: Double) {
        switch stage {
        case .close:
            Self.rest(&close, from: time)
            Self.rest(&headsUp, from: time)
        case .headsUp:
            Self.rest(&headsUp, from: time)
        }
        lastSeenAt = max(lastSeenAt ?? time, time)
    }

    private static func rest(_ state: inout StepState, from time: Double) {
        state.lastAlertAt = max(state.lastAlertAt ?? time, time)
        state.warnedThisDoor = true
        state.recent = []
    }

    /// The "door" boxes of an item-detection packet (Everyday owns doors there), as detections.
    static func detections(in packet: DetectionPacket) -> [Detection] {
        packet.items.compactMap { item in
            guard item.id == "door", let box = item.box else { return nil }
            return Detection(confidence: item.conf, box: box)
        }
    }

    /// A door box edge this near the frame's edge is cut off: the door model stops its boxes a
    /// little short of the edge (measured 0.015 on a door filling the picture), and a cut-off door
    /// read by its height looks at least 1.6 m away, so doors get a wider margin than other things.
    static let edgeMargin = 0.05

    /// How far the door is: its box against a door's real size (2.03 × 0.85 m).
    func metres(to detection: Detection) -> Double {
        Distance.metres(to: detection.box, size: .door, optics: optics, margin: Self.edgeMargin)
    }

    /// Confident enough and in the middle 60 % of the picture.
    func isAhead(_ detection: Detection) -> Bool {
        detection.confidence >= configuration.minConfidence && configuration.centerRange.contains(detection.centerX)
    }

    /// Why a door box does or doesn't count, for the `door.candidate` log line: "close", "heads_up",
    /// or the first rule it fails ("flat_frame", "low_conf", "off_centre", "far", "fills_view").
    func verdict(_ detection: Detection, sharpness: Double) -> String {
        if sharpness < configuration.minSharpness { return "flat_frame" }
        if detection.confidence < configuration.minConfidence { return "low_conf" }
        if !configuration.centerRange.contains(detection.centerX) { return "off_centre" }
        if qualifiesClose(detection) { return "close" }
        if qualifiesHeadsUp(detection) { return "heads_up" }
        return detection.area > configuration.maxArea ? "fills_view" : "far"
    }

    /// The `door.candidate` log line for one door box: what the next device test reads in Console
    /// (edu.blinder.app, category warnings) to see why a door did or didn't warn.
    func candidateLine(_ detection: Detection, source: String, sharpness: Double, heat: String) -> String {
        let distance = metres(to: detection)
        return "door.candidate conf=\(Self.fixed(detection.confidence)) dist_steps=\(Steps.count(metres: distance)) "
            + "dist_m=\(Self.fixed(distance)) source=\(source) cx=\(Self.fixed(detection.centerX)) "
            + "area=\(Self.fixed(detection.area)) sharp=\(Int(sharpness.rounded())) heat=\(heat) "
            + "verdict=\(verdict(detection, sharpness: sharpness))"
    }

    private static func fixed(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    /// Near enough for the watch's heads-up (and not a box filling the whole view).
    func qualifiesHeadsUp(_ detection: Detection) -> Bool {
        isAhead(detection) && detection.area <= configuration.maxArea
            && metres(to: detection) <= configuration.headsUpDistance
    }

    /// Near enough for the spoken warning. A box filling the whole view counts here (a door at
    /// 1 m is wider and taller than the view); blank walls are kept out by the texture guard.
    func qualifiesClose(_ detection: Detection) -> Bool {
        isAhead(detection) && metres(to: detection) <= configuration.closeDistance
    }
}

/// The door from Apple Vision's scene label (12-02 walk test: an OPEN doorway, a door frame and the open
/// leaf, got no box from DoorYOLO or Everyday; only Apple's scene classification said "door", 0.39 →
/// 0.58 → 0.80 → 0.78 → 0.72 while walking up to it). No box means no distance, so it says
/// "Take care, door ahead." (phrases.json `door_take_care`).
///
/// Fed one fresh classification at a time (about twice a second). It counts only when no door box
/// exists (a box keeps the box rules and their steps), needs `inARow` classifications in a row at
/// `minConfidence` or more, warns once per door (again only after the label has been gone for
/// `forgetAfter`), and never within `cooldown` of any spoken door warning: the box rules and this one
/// rest each other (FramePipeline.announce / checkSceneDoor), so a door is never said twice.
nonisolated struct SceneDoorPolicy: Sendable {
    struct Configuration: Sendable, Equatable {
        /// The walk test's doorway: 0.80, 0.78, 0.72 at one to two steps; 0.39–0.58 farther away.
        var minConfidence = 0.6
        var inARow = 3
        /// Shared with the box rules' spoken warning (DoorAlertPolicy.Configuration.cooldown).
        var cooldown = 10.0
        var forgetAfter = 3.0
        /// The label this sure (or a door box) keeps the door "in view" after its warning.
        var inViewConfidence = 0.3
    }

    let configuration: Configuration
    private(set) var streak = 0
    private(set) var lastAlertAt: Double?
    private(set) var warnedThisDoor = false
    private var lastSeenAt: Double?

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    /// One fresh classification: the "door" label's confidence (nil when it was not among the labels)
    /// and whether a door box exists now. True: warn now.
    mutating func update(sceneConfidence: Double?, doorBox: Bool, at time: Double) -> Bool {
        let confidence = sceneConfidence ?? 0
        if let lastSeenAt, time - lastSeenAt > configuration.forgetAfter {
            warnedThisDoor = false // the door left the view: the next one may warn
        }
        if doorBox || confidence >= configuration.inViewConfidence { lastSeenAt = time }
        guard !doorBox, confidence >= configuration.minConfidence else {
            streak = 0
            return false
        }
        streak += 1
        guard streak >= configuration.inARow, !warnedThisDoor else { return false }
        if let lastAlertAt, time - lastAlertAt < configuration.cooldown { return false }
        rest(from: time)
        return true
    }

    /// A spoken door warning was just given (this one, or the box rules' `.close`): once per door.
    mutating func rest(from time: Double) {
        lastAlertAt = max(lastAlertAt ?? time, time)
        lastSeenAt = max(lastSeenAt ?? time, time)
        warnedThisDoor = true
        streak = 0
    }

    /// Apple Vision's "door" scene label in a packet (no box), its confidence.
    static func confidence(in packet: DetectionPacket) -> Double? {
        packet.items.filter { $0.id == "door" && $0.src == .vision && $0.box == nil }.map(\.conf).max()
    }

    /// The `door.scene` log line (Console: edu.blinder.app, category warnings).
    func logLine(confidence: Double?, doorBox: Bool, fired: Bool) -> String {
        let conf = confidence.map { String(format: "%.2f", $0) } ?? "none"
        let verdict: String
        if fired {
            verdict = "fire"
        } else if doorBox {
            verdict = "box_owns_it"
        } else if (confidence ?? 0) < configuration.minConfidence {
            verdict = "low_conf"
        } else if streak < configuration.inARow {
            verdict = "streak_\(streak)_of_\(configuration.inARow)"
        } else {
            verdict = warnedThisDoor ? "warned_this_door" : "cooldown"
        }
        return "door.scene conf=\(conf) box=\(doorBox) streak=\(streak) verdict=\(verdict)"
    }
}
