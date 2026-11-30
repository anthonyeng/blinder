import Foundation

/// A dirty or smudged camera lens makes every model worse, and a blind user cannot see it.
/// Apple's `DetectLensSmudgeRequest` (Vision, iOS 26) scores a frame 0…1; the item detector runs
/// it about every 10 seconds, and this policy decides when to tell the person: only after
/// `needed` dirty readings in a row (one blurry frame is not a dirty lens), and then at most once
/// every `repeatAfter` seconds.
nonisolated struct LensCheckPolicy: Sendable {
    static let interval: TimeInterval = 10
    var threshold: Float = 0.75
    var needed = 3
    var repeatAfter: TimeInterval = 600

    private(set) var streak = 0
    private(set) var lastWarning: Date?

    /// Records one reading; true when the person should be told now.
    mutating func record(_ smudge: Float, at now: Date) -> Bool {
        streak = smudge >= threshold ? streak + 1 : 0
        guard streak >= needed else { return false }
        if let lastWarning, now.timeIntervalSince(lastWarning) < repeatAfter { return false }
        lastWarning = now
        streak = 0
        return true
    }
}
