import CoreImage
import XCTest
@testable import Blinder

/// "Take care, door about two steps ahead." (was "one meter"; 12-02, on an iPhone 15 + Apple Watch SE: the door was
/// never announced at 1 m). Within ~1.6 m a 2.03 m door is taller than the view, so its box is cut off
/// and only its width tells the distance; within ~1.2 m it is wider than the view too, so the box is
/// the whole picture. These tests walk up to a door with the iPhone 15's real field of view.
final class DoorOneMetreTests: XCTestCase {
    /// The iPhone 15's main camera at 1080p (70° on the sensor's long side, 10 % stabilization crop).
    private let optics = CameraOptics.typical
    /// Phone held level at chest height.
    private let cameraHeight = 1.3

    /// The box a 2.03 x 0.85 m door makes `metres` straight ahead, cut off by the frame where it is
    /// bigger than the view (top-left origin, portrait frame). `aimedAt`: the height the phone points
    /// at (its centre line).
    private func doorBox(at metres: Double, aimedAt aim: Double? = nil, offset: Double = 0) -> CGRect {
        let centre = aim ?? cameraHeight
        let halfHeight = optics.tanHalfHeight * metres
        let halfWidth = optics.tanHalfWidth * metres
        let top = 0.5 - (RealSize.door.height - centre) / (2 * halfHeight)
        let bottom = 0.5 + centre / (2 * halfHeight)
        let left = 0.5 + (offset - RealSize.door.width / 2) / (2 * halfWidth)
        let right = 0.5 + (offset + RealSize.door.width / 2) / (2 * halfWidth)
        let (y0, y1) = (max(0, top), min(1, bottom))
        let (x0, x1) = (max(0, left), min(1, right))
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    private func detection(_ box: CGRect, confidence: Double = 0.8) -> DoorAlertPolicy.Detection {
        DoorAlertPolicy.Detection(confidence: confidence, box: box)
    }

    // MARK: - Distance

    func testTheRealFieldOfView() {
        // tan 35° · 0.9 on the frame's height, 9:16 of it on the width.
        XCTAssertEqual(optics.tanHalfHeight, 0.630, accuracy: 0.001)
        XCTAssertEqual(optics.tanHalfWidth, 0.354, accuracy: 0.001)
        // So the view is 1.26 m tall and 0.71 m wide at 1 m: smaller than a door both ways.
        XCTAssertLessThan(2 * optics.tanHalfHeight * 1.0, RealSize.door.height)
        XCTAssertLessThan(2 * optics.tanHalfWidth * 1.0, RealSize.door.width)
    }

    func testAWholeDoorIsMeasuredByItsHeight() {
        // Aimed at the door's middle from 2 m, all of it is in the picture.
        let box = doorBox(at: 2.0, aimedAt: RealSize.door.height / 2)
        XCTAssertGreaterThan(box.minY, Distance.edgeMargin)
        XCTAssertLessThan(box.maxY, 1 - Distance.edgeMargin)
        XCTAssertEqual(Distance.metres(to: box, size: .door, optics: optics), 2.0, accuracy: 0.01)
    }

    func testACutOffDoorIsMeasuredByItsWidth() {
        for metres in [2.0, 1.3] {
            let box = doorBox(at: metres)
            XCTAssertTrue(box.maxY >= 1 - Distance.edgeMargin, "the bottom is out of the picture at \(metres) m")
            XCTAssertEqual(Distance.metres(to: box, size: .door, optics: optics), metres, accuracy: 0.01)
            // The cause of the 12-02 bug report: by its (cut-off) height it would look ≥ 1.6 m away.
            let byHeight = RealSize.door.height / (2 * optics.tanHalfHeight * box.height)
            XCTAssertGreaterThanOrEqual(byHeight, 1.6)
        }
    }

    func testABoxStoppingJustShortOfTheEdgeStillCountsAsCutOff() {
        // The door model on a door filling the picture: top 0.015, bottom 0.987, right 0.992.
        let policy = DoorAlertPolicy(optics: optics)
        let measured = detection(CGRect(x: 0.081, y: 0.015, width: 0.911, height: 0.972))
        XCTAssertLessThanOrEqual(policy.metres(to: measured), 0.8)
        // 4 % short at the top and bottom: still cut off, so the width counts (0.85 m is 0.8 of the
        // view's width at 1.5 m), not the height (0.92 of the picture would say 1.75 m).
        let shortOfTheEdges = detection(CGRect(x: 0.1, y: 0.04, width: 0.8, height: 0.92))
        XCTAssertEqual(policy.metres(to: shortOfTheEdges), 0.85 / (2 * optics.tanHalfWidth * 0.8), accuracy: 0.001)
    }

    func testCutOffBothWaysIsUnderOnePointThreeMetres() {
        for metres in [1.0, 0.8] {
            let box = doorBox(at: metres)
            XCTAssertEqual(box, CGRect(x: 0, y: 0, width: 1, height: 1), "the door fills the view at \(metres) m")
            XCTAssertLessThanOrEqual(Distance.metres(to: box, size: .door, optics: optics), 0.8)
        }
    }

    // MARK: - Walking up to a door

    /// Walks from `from` m to `to` m at 1 m/s, 5 door checks a second; returns each warning and the
    /// real distance it came at.
    private func walk(_ policy: inout DoorAlertPolicy, from: Double, to: Double, startingAt start: Double = 0,
                      offset: Double = 0) -> [(stage: DoorAlertPolicy.Stage, metres: Double)] {
        var alerts: [(stage: DoorAlertPolicy.Stage, metres: Double)] = []
        for step in 0...Int(((from - to) / 0.2).rounded()) {
            let metres = from - 0.2 * Double(step)
            let time = start + 0.2 * Double(step)
            if let alert = policy.update(detections: [detection(doorBox(at: metres, offset: offset))],
                                         sharpness: 200, at: time) {
                alerts.append((alert.stage, metres))
            }
        }
        return alerts
    }

    func testWalkingUpToADoorTheWatchTapsAtTwoMetresThenThePhoneSpeaksAtAboutOneMetre() {
        var policy = DoorAlertPolicy(optics: optics)
        let alerts = walk(&policy, from: 4.0, to: 0.4)
        XCTAssertEqual(alerts.map(\.stage), [.headsUp, .close])
        XCTAssertEqual(alerts[0].metres, 1.6, accuracy: 0.25) // 3 checks after it came within 2 m
        XCTAssertEqual(alerts[1].metres, 0.9, accuracy: 0.25) // 3 checks after it came within 1.3 m
    }

    func testTheSpokenWarningNeedsTwoOfTheLastThreePackets() {
        var policy = DoorAlertPolicy(optics: optics)
        let close = detection(doorBox(at: 1.0))
        XCTAssertNil(policy.update(detections: [close], sharpness: 200, at: 0.0))
        XCTAssertNil(policy.update(detections: [], sharpness: 200, at: 0.2)) // missed once
        XCTAssertNil(policy.update(detections: [], sharpness: 200, at: 0.4)) // twice: 1 of the last 3
        XCTAssertEqual(policy.close.streak, 1)
        XCTAssertNil(policy.update(detections: [], sharpness: 200, at: 0.6))
        XCTAssertEqual(policy.close.streak, 0)
        XCTAssertNil(policy.update(detections: [close], sharpness: 200, at: 0.8))
        XCTAssertNil(policy.update(detections: [], sharpness: 200, at: 1.0))
        let alert = policy.update(detections: [close], sharpness: 200, at: 1.2) // 2 of the last 3
        XCTAssertEqual(alert?.stage, .close)
        XCTAssertEqual(alert?.metres ?? 9, 0.8, accuracy: 0.01)
        // Reached at 1 m straight away (round a corner): the spoken warning, and no heads-up after it.
        XCTAssertNil(policy.update(detections: [detection(doorBox(at: 1.8))], sharpness: 200, at: 1.4))
    }

    func testRoughlyCentredOnly() {
        let policy = DoorAlertPolicy(optics: optics)
        // 0.15 m to the side at 1.3 m: well inside the middle 60 % of the picture.
        XCTAssertTrue(policy.qualifiesClose(detection(doorBox(at: 1.3, offset: 0.15))))
        // 0.65 m to the side: the door is off to the left; the person walks past it.
        let aside = doorBox(at: 1.3, offset: -0.65)
        XCTAssertLessThan(aside.midX, 0.2)
        XCTAssertFalse(policy.qualifiesClose(detection(aside)))
    }

    func testNotRepeatedWhileTheSameDoorStaysInView() {
        var policy = DoorAlertPolicy(optics: optics)
        let close = detection(doorBox(at: 1.0))
        var spoken = 0
        // Standing at the door for 30 s, the model sometimes missing it for a frame or two.
        for step in 0..<150 {
            let seen = step % 7 != 3
            if policy.update(detections: seen ? [close] : [], sharpness: 200, at: Double(step) * 0.2)?.stage == .close {
                spoken += 1
            }
        }
        XCTAssertEqual(spoken, 1)
    }

    func testAgainOnceTheDoorLeftTheViewForMoreThanThreeSecondsAndTheCooldownIsOver() {
        var policy = DoorAlertPolicy(optics: optics)
        XCTAssertEqual(walk(&policy, from: 1.2, to: 0.8).map(\.stage), [.close]) // spoken at 0.4 s
        // Turned away for 2 s: the same door, still no repeat.
        for step in 0..<10 {
            XCTAssertNil(policy.update(detections: [], sharpness: 200, at: 1.0 + Double(step) * 0.2))
        }
        XCTAssertTrue(walk(&policy, from: 1.2, to: 0.8, startingAt: 3.0).isEmpty)
        // Out of view for 4 s, back 7.6 s after the warning: a new door, but inside the 10 s cooldown.
        for step in 0..<20 {
            XCTAssertNil(policy.update(detections: [], sharpness: 200, at: 4.0 + Double(step) * 0.2))
        }
        XCTAssertTrue(walk(&policy, from: 1.2, to: 0.8, startingAt: 8.0).isEmpty)
        // Out of view for 4 s again; 13.4 s after the warning the next door is announced.
        for step in 0..<20 {
            XCTAssertNil(policy.update(detections: [], sharpness: 200, at: 9.2 + Double(step) * 0.2))
        }
        XCTAssertEqual(walk(&policy, from: 1.2, to: 0.8, startingAt: 13.4).map(\.stage), [.close])
    }

    func testTheOtherSourcesSpokenWarningCountsForBoth() {
        // The door model warned: the item detectors' boxes of the same door say nothing.
        var policy = DoorAlertPolicy(optics: optics)
        policy.rest(.close, from: 0)
        XCTAssertTrue(walk(&policy, from: 2.4, to: 0.4, startingAt: 0.2).isEmpty)
    }

    func testABlankWallFillingTheViewNeverSpeaks() {
        var policy = DoorAlertPolicy(optics: optics)
        let wall = detection(CGRect(x: 0, y: 0, width: 1, height: 1), confidence: 0.7)
        for step in 0..<20 {
            XCTAssertNil(policy.update(detections: [wall], sharpness: 5, at: Double(step) * 0.2))
        }
    }

    // MARK: - What the person hears and feels

    func testTheSentenceInEveryLanguage() throws {
        // In steps, not metres (12-02: "say it in steps"); one step ≈ 0.7 m.
        let phrases = Phrases.bundled
        XCTAssertEqual(phrases.text(.doorClose, .english), "Take care, door about two steps ahead.")
        XCTAssertEqual(phrases.text(.doorClose, .french), "Attention, porte à environ deux pas.")
        XCTAssertEqual(phrases.text(.doorClose, .arabic), "انتبه، باب على بعد خطوتين تقريبًا.")
        // The phone says its own count: 1.3 m → two steps, a door filling the view (0.8 m) → one step.
        XCTAssertEqual(DoorWarningText.close(metres: 1.3, .english), "Take care, door about two steps ahead.")
        XCTAssertEqual(DoorWarningText.close(metres: 1.3, .french), "Attention, porte à environ deux pas.")
        XCTAssertEqual(DoorWarningText.close(metres: 1.3, .arabic), "انتبه، باب على بعد خطوتين تقريبًا.")
        XCTAssertEqual(DoorWarningText.close(metres: 0.8, .english), "Take care, door about one step ahead.")
        XCTAssertEqual(DoorWarningText.close(metres: 0.8, .french), "Attention, porte à environ un pas.")
        XCTAssertEqual(DoorWarningText.close(metres: 0.8, .arabic), "انتبه، باب على بعد خطوة واحدة تقريبًا.")
        XCTAssertEqual(DoorWarningText.close(metres: nil, .english), phrases.text(.doorClose, .english))
        let safety = try XCTUnwrap(SafetyFilter.bundled)
        for language in AppLanguage.allCases {
            XCTAssertFalse(safety.isBlocked(phrases.text(.doorClose, language)), "\(language)")
            for metres in [0.5, 0.8, 1.3, 2.0, 2.8, 4.0] {
                let sentence = DoorWarningText.close(metres: metres, language)
                XCTAssertFalse(safety.isBlocked(sentence), sentence)
                XCTAssertFalse(sentence.lowercased().contains("met") || sentence.contains("متر"), sentence)
            }
        }
    }

    func testStepsAreWholeAndCountedRightInEveryLanguage() {
        XCTAssertEqual(Steps.count(metres: 0.3), 1)
        XCTAssertEqual(Steps.count(metres: 0.7), 1)
        XCTAssertEqual(Steps.count(metres: 1.0), 1)
        XCTAssertEqual(Steps.count(metres: 1.3), 2)
        XCTAssertEqual(Steps.count(metres: 2.0), 3)
        XCTAssertEqual(Steps.count(metres: 2.8), 4)
        XCTAssertEqual(Steps.count(metres: .nan), 1)
        XCTAssertEqual((1...5).map { Steps.words(steps: $0, .english) },
                       ["one step", "two steps", "three steps", "four steps", "a few steps"])
        XCTAssertEqual((1...5).map { Steps.words(steps: $0, .french) },
                       ["un pas", "deux pas", "trois pas", "quatre pas", "quelques pas"])
        // Arabic: one (singular + واحدة), the dual, 3–4 with the plural (ثلاث/أربع for a feminine noun), a few.
        XCTAssertEqual((1...5).map { Steps.words(steps: $0, .arabic) },
                       ["خطوة واحدة", "خطوتين", "ثلاث خطوات", "أربع خطوات", "بضع خطوات"])
        XCTAssertEqual(Steps.about(metres: 9, .english), "a few steps")
        XCTAssertEqual(Steps.about(metres: 9, .french), "à quelques pas")
        XCTAssertEqual(Steps.about(metres: 9, .arabic), "على بعد بضع خطوات")
    }

    func testOnlyTheOneMetreWarningSpeaks() {
        let box = CGRect(x: 0, y: 0, width: 1, height: 1)
        let close = DoorAlert(detection: detection(box), at: Date(), metres: 0.8, stage: .close)
        let headsUp = DoorAlert(detection: detection(box), at: Date(), metres: 1.8, stage: .headsUp)
        XCTAssertTrue(close.speaks)
        XCTAssertFalse(headsUp.speaks)
    }

    func testTheWatchGetsTheDoorAlertWithTheSpokenWarning() throws {
        let alert = DoorAlert(detection: detection(doorBox(at: 1.0)), at: Date(), metres: 0.8, stage: .close)
        let message = try XCTUnwrap(WatchLink.message(for: alert, doorWarnings: true))
        XCTAssertEqual(message, .doorAhead)
        XCTAssertEqual(WatchMessage(dictionary: message.dictionary), .doorAhead) // what the watch decodes
        // The 2 m heads-up taps the wrist too; nothing at all with door warnings off.
        let headsUp = DoorAlert(detection: detection(doorBox(at: 1.8)), at: Date(), metres: 1.8, stage: .headsUp)
        XCTAssertEqual(WatchLink.message(for: headsUp, doorWarnings: true), .doorAhead)
        XCTAssertNil(WatchLink.message(for: alert, doorWarnings: false))
    }

    // MARK: - The real door model on a door that fills the picture

    func testTheDoorModelOnANearDoorGivesTheSpokenWarning() throws {
        let detector = try XCTUnwrap(DoorDetector())
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "door-sample", withExtension: "jpg"))
        let photo = try XCTUnwrap(CIImage(contentsOf: url)) // 480 x 640, the doors cut off at the bottom
        // As if 1 m away: the door leaves (and their frame) fill the 9:16 picture.
        let crop = CGRect(x: 95, y: 0, width: 290, height: 516)
        let near = photo.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
        let buffer = try XCTUnwrap(Self.pixelBuffer(from: near))
        let doors = detector.detect(in: buffer)
        print("DoorYOLO on a near door:", doors.map { "\($0.confidence) \($0.box)" })
        var policy = DoorAlertPolicy(optics: optics)
        var alert: DoorAlertPolicy.Alert?
        for step in 0..<3 {
            alert = alert ?? policy.update(detections: doors, sharpness: 200, at: Double(step) * 0.2)
        }
        XCTAssertEqual(alert?.stage, .close)
    }

    private static func pixelBuffer(from image: CIImage) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        CVPixelBufferCreate(kCFAllocatorDefault, Int(image.extent.width), Int(image.extent.height),
                            kCVPixelFormatType_32BGRA, attributes, &buffer)
        guard let buffer else { return nil }
        CIContext().render(image, to: buffer)
        return buffer
    }
}
