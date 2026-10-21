import CoreImage
import XCTest
@testable import Blinder

/// The real door model, bundled from models/door-yolo/export, loaded and run through Vision
/// exactly as the frame pipeline does (Core ML runs on the CPU in the simulator).
final class DoorModelTests: XCTestCase {
    func testTheBundledModelLoads() {
        XCTAssertNotNil(DoorDetector(), "DoorYOLO.mlmodelc is missing from the app bundle")
    }

    func testItFindsTheDoorInAHeldOutPhoto() throws {
        let detector = try XCTUnwrap(DoorDetector())
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "door-sample", withExtension: "jpg"))
        let image = try XCTUnwrap(CIImage(contentsOf: url))
        let buffer = try XCTUnwrap(Self.pixelBuffer(from: image))

        let doors = detector.detect(in: buffer)
        let best = try XCTUnwrap(doors.max { $0.confidence < $1.confidence }, "no door found")
        XCTAssertGreaterThan(best.confidence, 0.5)
        // Ground truth for this photo (Open Images box, top-left origin): centre x ≈ 0.50, y ≈ 0.60
        XCTAssertEqual(best.box.midX, 0.50, accuracy: 0.12)
        XCTAssertEqual(best.box.midY, 0.60, accuracy: 0.15)
    }

    func testABlankFrameNeverBecomesAWarning() throws {
        // Known model weakness: it reports a "door" in a flat grey frame (a blank wall). The
        // alert policy's texture guard is what keeps that from ever reaching the user.
        let detector = try XCTUnwrap(DoorDetector())
        let grey = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: 640, height: 480))
        let buffer = try XCTUnwrap(Self.pixelBuffer(from: grey))
        var policy = DoorAlertPolicy()
        for step in 0..<10 {
            let detections = detector.detect(in: buffer)
            XCTAssertNil(policy.update(detections: detections, sharpness: 0, at: Double(step) * 0.2))
        }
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
