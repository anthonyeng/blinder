import Foundation

/// Who may cut whom off on the phone's own voice (`LocalVoice`). Live narration
/// (Narration/) is the only thing that talks without being asked, so it always gives way:
///
/// - `.narration` — "Chair on your left." Never queued behind anything: dropped when the voice
///   is busy, and stopped the moment anything else wants to speak.
/// - `.normal` — answers in the phone's voice, "Listening.", notices. Queued as before.
/// - `.alert` — door, car, stairs, "Are you OK?", SOS lines (Warnings/, Safety/). Also stop a
///   narration sentence at once, and keep narration quiet for a few seconds after them.
///
/// Answers in the server's voice go through `PCMStreamPlayer`, not `LocalVoice`: narration waits
/// for them because `Narrator` only speaks while the Ask flow is idle.
nonisolated enum SpeechPriority: Int, Sendable, Comparable {
    case narration = 0
    case normal = 1
    case alert = 2

    static func < (lhs: SpeechPriority, rhs: SpeechPriority) -> Bool { lhs.rawValue < rhs.rawValue }

    /// Whether a new utterance must silence what is being said: only narration is ever cut off,
    /// and only when everything still queued is narration (an answer queued behind it is kept).
    static func interrupts(_ incoming: SpeechPriority, queued: [SpeechPriority]) -> Bool {
        incoming > .narration && !queued.isEmpty && queued.allSatisfy { $0 == .narration }
    }

    /// Narration never waits in the queue: by the time it would be spoken it may be stale.
    static func drops(_ incoming: SpeechPriority, voiceBusy: Bool) -> Bool {
        incoming == .narration && voiceBusy
    }
}
