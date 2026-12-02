import Foundation

/// Who has the microphone. Questions (the Ask button, "I'm OK" after a fall) always win: every
/// `MicrophoneCapture` registers here right before its engine starts and leaves when it stops, and
/// sound awareness stops its own listening engine *synchronously* at that moment, so the two never
/// record at once. Sound awareness starts again once no question is being recorded.
enum MicrophoneSharing {
    /// Question recordings running now, by capture object, with when they started.
    private(set) static var questionCaptures: [ObjectIdentifier: Date] = [:]
    /// Called synchronously when the first question recording starts (stop listening now).
    static var questionWillRecord: () -> Void = {}

    static var questionIsRecording: Bool { !questionCaptures.isEmpty }

    static func captureWillStart(_ capture: AnyObject) {
        let first = questionCaptures.isEmpty
        questionCaptures[ObjectIdentifier(capture)] = Date()
        if first { questionWillRecord() }
    }

    static func captureDidStop(_ capture: AnyObject) {
        questionCaptures[ObjectIdentifier(capture)] = nil
    }

    /// A capture that never said it stopped (it should not happen: every path calls `stop()`) is
    /// forgotten after `staleAfter` seconds, so sound awareness can't stay off for the whole walk.
    static func forgetStale(now: Date = Date(), staleAfter: TimeInterval = 90) {
        questionCaptures = questionCaptures.filter { now.timeIntervalSince($0.value) < staleAfter }
    }
}
