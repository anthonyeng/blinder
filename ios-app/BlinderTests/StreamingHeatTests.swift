import CoreVideo
import XCTest
@testable import Blinder

/// The live video's heat ladder and the phone-side cost numbers (docs/STREAMING.md).
final class StreamingHeatTests: XCTestCase {
    func testHeatFollowsTheThermalStateInOrder() {
        XCTAssertEqual(Heat(.nominal), .nominal)
        XCTAssertEqual(Heat(.fair), .fair)
        XCTAssertEqual(Heat(.serious), .serious)
        XCTAssertEqual(Heat(.critical), .critical)
        XCTAssertTrue(Heat.nominal < .fair && Heat.fair < .serious && Heat.serious < .critical)
    }

    func testAReusedFaceBoxGrowsOnEverySideAndStaysInTheFrame() {
        let frame = CGSize(width: 1080, height: 1920)
        let box = FramePipeline.widened(CGRect(x: 100, y: 200, width: 200, height: 400), by: 0.25, within: frame)
        XCTAssertEqual(box, CGRect(x: 50, y: 100, width: 300, height: 600))
        let edge = FramePipeline.widened(CGRect(x: 0, y: 0, width: 100, height: 100), by: 0.25, within: frame)
        XCTAssertEqual(edge, CGRect(x: 0, y: 0, width: 125, height: 125))
    }

    func testTimingsAverageEachStepAndStartANewWindow() {
        let timings = PipelineTimings()
        timings.record(.face, milliseconds: 4)
        timings.record(.face, milliseconds: 6)
        timings.record(.render, milliseconds: 3)
        timings.setHeat("serious")
        let first = timings.snapshot()
        XCTAssertEqual(first.ms["face"], 5)
        XCTAssertEqual(first.runs["face"], 2)
        XCTAssertEqual(first.runs["detect"], 0)
        XCTAssertNil(first.ms["detect"])
        XCTAssertEqual(first.heat, "serious")
        let second = timings.snapshot()
        XCTAssertEqual(second.runs["face"], 0)
        XCTAssertEqual(second.heat, "serious", "the heat level carries over to the next window")
    }

    func testDetectionFramesRunEveryModelUnlessTheLadderSaysOtherwise() throws {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
        let pixels = try XCTUnwrap(buffer)
        let frame = DetectionFrame(buffer: pixels, capturedAt: Date(), runClip: true)
        XCTAssertTrue(frame.runOpen && frame.runEveryday && frame.runAppleVision)
        let hot = DetectionFrame(buffer: pixels, capturedAt: Date(), runClip: true, runOpen: false, runEveryday: false,
                                 runAppleVision: false)
        XCTAssertFalse(hot.runOpen || hot.runEveryday || hot.runAppleVision)
    }
}
