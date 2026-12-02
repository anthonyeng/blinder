import AVFoundation
import XCTest
@testable import Blinder

/// 12-02, on the iPhone: with Sound alerts on, asking a question did nothing. Questions, the SOS
/// "help" and the "I'm OK" listening must always get the microphone; sound listening pauses for
/// them and comes back after.
final class MicrophoneHandoffTests: XCTestCase {
    private typealias Move = SoundAwareness.ListenerMove

    /// One tick of the handoff with the feature on and the camera running.
    private func move(running: Bool, question: Bool, now: Double = 10, retryAt: Double = 0,
                      wanted: Bool = true, overlappingChanged: Bool = false) -> Move {
        SoundAwareness.move(running: running, wanted: wanted, questionHasMicrophone: question,
                            overlappingChanged: overlappingChanged, retryDue: now >= retryAt)
    }

    func testAQuestionTakesTheMicrophoneAndListeningComesBackAfterTheAnswer() {
        XCTAssertEqual(move(running: false, question: false), .start) // listening
        XCTAssertEqual(move(running: true, question: false), .none)
        // Ask pressed: from "Listening." through the recording, the thinking and the answer.
        XCTAssertEqual(move(running: true, question: true), .stop)
        for _ in 0..<20 {
            XCTAssertEqual(move(running: false, question: true), .none, "never under a question or its answer")
        }
        // The answer ended: back as soon as the pause asked by the recording is over.
        XCTAssertEqual(move(running: false, question: false, now: 10, retryAt: 10.5), .none)
        XCTAssertEqual(move(running: false, question: false, now: 10.5, retryAt: 10.5), .start)
    }

    func testAnSOSOrAreYouOKKeepsTheMicrophoneWithSoundAlertsOn() {
        // "help" is a question (the danger monitor intercepts it), then the SOS flow owns the
        // microphone for "I'm OK": listening stays off throughout.
        XCTAssertEqual(move(running: true, question: true), .stop)
        XCTAssertEqual(move(running: false, question: true, now: 100, retryAt: 0), .none)
    }

    func testOffOrNoCameraStopsAndAHotPhoneRestarts() {
        XCTAssertEqual(move(running: true, question: false, wanted: false), .stop)
        XCTAssertEqual(move(running: false, question: false, wanted: false), .none)
        XCTAssertEqual(move(running: true, question: false, overlappingChanged: true), .restart)
        XCTAssertEqual(move(running: true, question: false, now: 1, retryAt: 2, overlappingChanged: true), .stop)
    }

    private struct NoEngine: Error {}

    @MainActor
    func testTheListenerLetsGoBeforeTheQuestionsEngineReadsTheMicrophone() throws {
        let saved = MicrophoneSharing.questionWillRecord
        defer { MicrophoneSharing.questionWillRecord = saved }
        var listenerStopped = false
        MicrophoneSharing.questionWillRecord = { listenerStopped = true }

        let capture = MicrophoneCapture()
        var formatsRead = 0
        var readBeforeStop = false
        XCTAssertThrowsError(try capture.start { _ in
            formatsRead += 1
            if !listenerStopped { readBeforeStop = true }
            throw NoEngine() // stop here: no engine starts in the test
        })
        XCTAssertTrue(listenerStopped, "sound listening is stopped as the question takes the microphone")
        XCTAssertFalse(readBeforeStop, "the question's format is read only once the listener let go")
        XCTAssertTrue(formatsRead == 0 || formatsRead == 2, "a failed start is retried once (\(formatsRead))")
        XCTAssertFalse(capture.isRunning)
        XCTAssertFalse(MicrophoneSharing.questionIsRecording, "a failed start gives the microphone back")
    }
}
