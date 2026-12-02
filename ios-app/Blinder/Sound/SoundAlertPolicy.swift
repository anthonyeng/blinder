import Foundation

/// One analysis window from the classifier: the confidence of every class it reported (0…1).
nonisolated struct SoundWindow: Sendable, Equatable {
    let confidences: [String: Double]

    /// A kind's confidence: its best class in this window.
    func confidence(of kind: SoundKind) -> Double {
        kind.classifierIDs.map { confidences[$0] ?? 0 }.max() ?? 0
    }
}

/// Something the policy recognised in the windows so far.
nonisolated struct SoundEvent: Sendable, Equatable {
    let kind: SoundKind
    let confidence: Double
    /// Seconds (the caller's clock).
    let time: Double
    /// Reached the kind's threshold for enough windows in a row; false = a weak hint only (logged
    /// for "What did I just hear?", which then starts with "I'm not sure").
    let confident: Bool
    /// Tell the person now: confident, the kind is switched on and it is not cooling down.
    let alert: Bool
}

/// Decides when a sound deserves an alert: like `DoorAlertPolicy`, one lucky window is not enough.
///
/// - A kind's confidence must reach its threshold in `windows` windows in a row (`SoundKind.rule`).
///   With the windows half overlapping, a short knock is in two of them; when the phone is hot the
///   windows stop overlapping (`overlapping: false`) and half as many in a row are asked for.
/// - After an alert the kind is quiet for its cooldown; a sound that goes on is logged, not repeated.
/// - Windows heard while the phone itself is talking or beeping on its speaker are thrown away
///   (`suppressed`), streaks included, so Blinder never alerts about its own voice.
/// - A confidence between `weakThreshold` and the kind's threshold is logged once per streak as a
///   weak hint, never told. So is a strong sound that stops before enough windows in a row (one knock
///   heard in a single window): "What did I just hear?" then says "I'm not sure" instead of nothing.
///
/// Pure value type: fed with windows and a clock, fully unit-tested.
nonisolated struct SoundAlertPolicy: Sendable {
    var weakThreshold = 0.35
    /// Kinds switched off in Settings: still logged, never told.
    var disabled: Set<SoundKind> = []

    private(set) var streaks: [SoundKind: Int] = [:]
    private var best: [SoundKind: Double] = [:]
    private var weakLogged: Set<SoundKind> = []
    private(set) var lastAlert: [SoundKind: Double] = [:]

    /// Windows in a row needed for `kind` (at least one).
    static func required(_ kind: SoundKind, overlapping: Bool) -> Int {
        overlapping ? kind.rule.windows : max(1, (kind.rule.windows + 1) / 2)
    }

    /// Feeds one window; returns what was recognised in it (at most one event per kind).
    mutating func update(_ window: SoundWindow, at time: Double, overlapping: Bool = true,
                         suppressed: Bool = false) -> [SoundEvent] {
        guard !suppressed else {
            reset()
            return []
        }
        var events: [SoundEvent] = []
        for kind in SoundKind.allCases {
            let confidence = window.confidence(of: kind)
            let rule = kind.rule
            let needed = Self.required(kind, overlapping: overlapping)
            guard confidence >= weakThreshold else {
                if let hint = unfinishedStreak(kind, needed: needed, at: time) { events.append(hint) }
                endStreak(kind)
                continue
            }
            guard confidence >= rule.threshold else {
                // A hint: logged once until the sound stops, never told.
                let unfinished = unfinishedStreak(kind, needed: needed, at: time)
                streaks[kind] = 0
                best[kind] = nil
                if weakLogged.insert(kind).inserted {
                    events.append(unfinished
                        ?? SoundEvent(kind: kind, confidence: confidence, time: time, confident: false, alert: false))
                }
                continue
            }
            let streak = (streaks[kind] ?? 0) + 1
            streaks[kind] = streak
            best[kind] = max(best[kind] ?? 0, confidence)
            guard streak >= needed else { continue }
            let rested = lastAlert[kind].map { time - $0 >= rule.cooldown } ?? true
            let alert = rested && !disabled.contains(kind)
            if alert { lastAlert[kind] = time }
            // Reported when the streak first qualifies, then on every window while it lasts (the log
            // keeps "last heard" fresh), but only the first one of a cooldown alerts.
            events.append(SoundEvent(kind: kind, confidence: best[kind] ?? confidence, time: time, confident: true, alert: alert))
        }
        return events
    }

    /// Forget the streaks (the microphone stopped, or the phone was talking). Cooldowns stay.
    mutating func reset() {
        streaks.removeAll()
        best.removeAll()
        weakLogged.removeAll()
    }

    /// A streak above the threshold that ended before it was long enough: a hint (its best confidence),
    /// once per streak, never told.
    private func unfinishedStreak(_ kind: SoundKind, needed: Int, at time: Double) -> SoundEvent? {
        guard let streak = streaks[kind], streak > 0, streak < needed, let peak = best[kind], !weakLogged.contains(kind)
        else { return nil }
        return SoundEvent(kind: kind, confidence: peak, time: time, confident: false, alert: false)
    }

    private mutating func endStreak(_ kind: SoundKind) {
        streaks[kind] = 0
        best[kind] = nil
        weakLogged.remove(kind)
    }
}
