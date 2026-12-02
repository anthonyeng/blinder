import XCTest
@testable import Blinder

/// Distances from box sizes (a pinhole camera: the iPhone 15 has no LiDAR) and the wrist alerts
/// that use them: vehicles within 4 m, bicycles and scooters 2.5 m, people 2 m, the box rule for
/// things without a reliable size.
final class DistanceTests: XCTestCase {
    /// tan(half the field of view) 0.6 across the portrait frame's height, 0.3375 (9:16) across
    /// its width.
    private let optics = CameraOptics(tanHalfHeight: 0.6, tanHalfWidth: 0.3375)

    func testTheFieldOfViewIsTheSensorsLandscapeWidthOnThePortraitHeight() {
        let exact = CameraOptics(landscapeHorizontalFOV: 90, stabilizationCrop: 0)
        XCTAssertEqual(exact.tanHalfHeight, 1, accuracy: 1e-9) // tan 45°
        XCTAssertEqual(exact.tanHalfWidth, 9.0 / 16.0, accuracy: 1e-9)
        let stabilized = CameraOptics(landscapeHorizontalFOV: 90) // about 10 % cropped off
        XCTAssertEqual(stabilized.tanHalfHeight, 0.9, accuracy: 1e-9)
        XCTAssertEqual(stabilized.tanHalfWidth, 0.9 * 9.0 / 16.0, accuracy: 1e-9)
    }

    func testDistanceFromTheBoxHeight() {
        // A whole door 0.564 of the frame tall: 2.03 / (2 · 0.6 · 0.564) = 3.0 m.
        let door = CGRect(x: 0.4, y: 0.2, width: 0.25, height: 0.564)
        XCTAssertEqual(Distance.metres(to: door, size: .door, optics: optics), 3.0, accuracy: 0.01)
        // One and a half times as tall in the picture: two thirds as far.
        let nearer = CGRect(x: 0.4, y: 0.1, width: 0.25, height: 0.564 * 1.5)
        XCTAssertEqual(Distance.metres(to: nearer, size: .door, optics: optics), 2.0, accuracy: 0.01)
    }

    func testTheWidthCountsWhenTheTopOrBottomIsCutOff() {
        // 0.85 / (2 · 0.3375 · 0.7) = 1.8 m, whichever end is out of the picture.
        let topCut = CGRect(x: 0.15, y: 0, width: 0.7, height: 0.9)
        let bottomCut = CGRect(x: 0.15, y: 0.3, width: 0.7, height: 0.7)
        XCTAssertEqual(Distance.metres(to: topCut, size: .door, optics: optics), 1.8, accuracy: 0.01)
        XCTAssertEqual(Distance.metres(to: bottomCut, size: .door, optics: optics), 1.8, accuracy: 0.01)
    }

    func testCutOffBothWaysIsUnderAMetre() {
        XCTAssertLessThan(Distance.metres(to: CGRect(x: 0, y: 0, width: 1, height: 1), size: .car, optics: optics), 1)
        let cornerCut = CGRect(x: 0, y: 0.5, width: 0.6, height: 0.5) // left and bottom
        XCTAssertLessThan(Distance.metres(to: cornerCut, size: .person, optics: optics), 1)
    }

    func testRealSizesByVocabularyID() {
        XCTAssertEqual(RealSize.of("door"), RealSize(height: 2.03, width: 0.85))
        XCTAssertEqual(RealSize.of("car"), RealSize(height: 1.5, width: 1.8))
        XCTAssertEqual(RealSize.of("taxi"), RealSize.car)
        XCTAssertEqual(RealSize.of("bus"), RealSize(height: 3.0, width: 2.5))
        XCTAssertEqual(RealSize.of("truck"), RealSize.busOrTruck)
        XCTAssertEqual(RealSize.of("motorcycle"), RealSize(height: 1.2, width: 0.8))
        XCTAssertEqual(RealSize.of("bicycle"), RealSize(height: 1.0, width: 0.6))
        XCTAssertEqual(RealSize.of("scooter"), RealSize.bicycle)
        XCTAssertEqual(RealSize.of("person"), RealSize(height: 1.7, width: 0.5))
        for id in ["stairs", "pole", "barrier", "chair"] {
            XCTAssertNil(RealSize.of(id), "\(id) has no reliable size: the box rule")
        }
    }

    // MARK: - Wrist alerts by distance

    /// A thing of `size` seen whole, centred, `metres` away.
    private func box(_ size: RealSize, at metres: Double) -> CGRect {
        let height = size.height / (2 * optics.tanHalfHeight * metres)
        return CGRect(x: 0.45, y: 0.5 - height / 2, width: 0.1, height: height)
    }

    /// What three packets in a row with this one box bring.
    private func alerts(_ id: String, _ box: CGRect) -> [WatchObject] {
        var policy = ObjectAlertPolicy()
        policy.optics = optics
        let start = Date()
        var result: [WatchObject] = []
        for step in 0..<3 {
            let item = DetectionPacket.Item(id: id, conf: 0.9, box: box, src: .yolo)
            result = policy.update([item], at: start.addingTimeInterval(Double(step) * 0.2))
        }
        return result
    }

    func testVehiclesBuzzFromFourMetres() {
        XCTAssertEqual(alerts("car", box(.car, at: 3.8)), [.car])
        XCTAssertEqual(alerts("car", box(.car, at: 4.5)), [])
        XCTAssertEqual(alerts("bus", box(.busOrTruck, at: 3.9)), [.car])
        XCTAssertEqual(alerts("motorcycle", box(.motorcycle, at: 4.2)), [])
    }

    func testBicyclesAndScootersFromTwoAndAHalfMetres() {
        XCTAssertEqual(alerts("bicycle", box(.bicycle, at: 2.3)), [.bicycle])
        XCTAssertEqual(alerts("scooter", box(.bicycle, at: 2.8)), [])
    }

    func testPeopleFromTwoMetres() {
        XCTAssertEqual(alerts("person", box(.person, at: 1.8)), [.person])
        XCTAssertEqual(alerts("person", box(.person, at: 2.4)), [])
    }

    func testThingsWithoutASizeKeepTheBoxRule() {
        XCTAssertEqual(alerts("stairs", CGRect(x: 0.4, y: 0.3, width: 0.2, height: 0.5)), [.stairs])
        XCTAssertEqual(alerts("pole", CGRect(x: 0.45, y: 0.4, width: 0.1, height: 0.1)), [])
        XCTAssertEqual(ObjectAlertPolicy.alertDistance(.car), 4.0)
        XCTAssertEqual(ObjectAlertPolicy.alertDistance(.bicycle), 2.5)
        XCTAssertNil(ObjectAlertPolicy.alertDistance(.obstacle))
    }

    // MARK: - Doors

    func testTheDoorWarningSaysTheDistanceToTheNearestMetre() {
        XCTAssertEqual(Phrases.Key.door(metres: 1.8), .doorTwoMetres)
        XCTAssertEqual(Phrases.Key.door(metres: 0.7), .doorOneMetre)
        XCTAssertEqual(Phrases.Key.door(metres: nil), .doorAhead)
        // Said in steps (12-02): about 2 m is three steps, about 1 m one.
        XCTAssertEqual(Phrases.bundled.text(.doorTwoMetres, .english), "Door, about three steps ahead.")
        XCTAssertEqual(Phrases.bundled.text(.doorOneMetre, .french), "Porte à environ un pas devant vous.")
        XCTAssertEqual(Phrases.bundled.text(.doorTwoMetres, .arabic), "باب أمامك على بعد ثلاث خطوات تقريبًا.")
    }

    func testTheItemDetectorsDoorBoxesBecomeDoorDetections() {
        let door = CGRect(x: 0.1, y: 0, width: 0.8, height: 0.9)
        let packet = DetectionPacket(capturedAt: Date(), language: .english, items: [
            DetectionPacket.Item(id: "door", conf: 0.7, box: door, src: .yolo),
            DetectionPacket.Item(id: "door_handle", conf: 0.9, box: CGRect(x: 0.5, y: 0.5, width: 0.05, height: 0.05), src: .yolo),
            DetectionPacket.Item(id: "door", conf: 0.6, box: nil, src: .clip),
        ])
        XCTAssertEqual(DoorAlertPolicy.detections(in: packet), [DoorAlertPolicy.Detection(confidence: 0.7, box: door)])
    }
}
