import CoreImage
import XCTest
@testable import Blinder

/// PCM decoding of the server's `audio` events.
final class PCM16DecoderTests: XCTestCase {
    func testDecodesLittleEndianSamples() {
        var decoder = PCM16Decoder()
        // 0, +max, -max-1, 0x0100 (= 256)
        let bytes = Data([0x00, 0x00, 0xFF, 0x7F, 0x00, 0x80, 0x00, 0x01])
        let samples = decoder.samples(from: bytes)
        XCTAssertEqual(samples.count, 4)
        XCTAssertEqual(samples[0], 0)
        XCTAssertEqual(samples[1], 1, accuracy: 1e-6)
        XCTAssertEqual(samples[2], -32768.0 / 32767.0, accuracy: 1e-6)
        XCTAssertEqual(samples[3], 256.0 / 32767.0, accuracy: 1e-6)
    }

    func testOddByteIsCarriedToTheNextChunk() {
        var decoder = PCM16Decoder()
        XCTAssertEqual(decoder.samples(from: Data([0xFF, 0x7F, 0xFF])).count, 1)
        let next = decoder.samples(from: Data([0x7F]))
        XCTAssertEqual(next.count, 1)
        XCTAssertEqual(next[0], 1, accuracy: 1e-6, "0xFF + 0x7F reassembled across chunks")
    }

    func testSampleRateMatchesTheContract() {
        XCTAssertEqual(PCM16Decoder.sampleRate, 22_050) // pcm_s16le_22050_mono
    }
}

/// When a door earns a warning: the watch's heads-up within 2 m, then "Take care, door about one
/// meter ahead." on the phone and taps on the watch within 1.3 m (DoorOneMetreTests: the walk up).
final class DoorAlertPolicyTests: XCTestCase {
    /// tan(half the field of view) 0.6 across the frame's height, 0.3375 (9:16) across its width.
    private static let optics = CameraOptics(tanHalfHeight: 0.6, tanHalfWidth: 0.3375)
    /// Its top is out of the picture, so the width counts: 0.85 / (2 · 0.3375 · 0.7) = 1.8 m. Centred.
    private let nearDoor = DoorAlertPolicy.Detection(confidence: 0.8, box: CGRect(x: 0.15, y: 0, width: 0.7, height: 0.9))

    private func makePolicy() -> DoorAlertPolicy {
        DoorAlertPolicy(optics: Self.optics)
    }

    func testNeedsTwoOfTheLastThreeFrames() {
        var policy = makePolicy()
        XCTAssertNil(policy.update(detections: [nearDoor], sharpness: 200, at: 0.0)) // one lucky frame: nothing
        let alert = policy.update(detections: [nearDoor], sharpness: 200, at: 0.2)
        XCTAssertEqual(alert?.stage, .headsUp) // 1.8 m: the watch's heads-up, the phone stays quiet
        XCTAssertEqual(alert?.detection, nearDoor)
        XCTAssertEqual(policy.metres(to: nearDoor), 1.8, accuracy: 0.01)
    }

    func testAMissedFrameInBetweenStillCountsButSingleFramesDoNot() {
        var policy = makePolicy()
        XCTAssertNil(policy.update(detections: [nearDoor], sharpness: 200, at: 0.0))
        XCTAssertNil(policy.update(detections: [], sharpness: 200, at: 0.2))
        XCTAssertEqual(policy.update(detections: [nearDoor], sharpness: 200, at: 0.4)?.stage, .headsUp) // 2 of 3
        var lone = makePolicy()
        for step in 0..<30 { // a door in one frame out of three never warns
            XCTAssertNil(lone.update(detections: step % 3 == 0 ? [nearDoor] : [], sharpness: 200, at: Double(step) * 0.2))
        }
        XCTAssertLessThanOrEqual(lone.headsUp.streak, 1)
    }

    func testAPlainDoorAtTheNewThresholdsCounts() {
        // A plain door the model is less sure of (0.38), a little off centre, in a low-texture frame (sharpness 22).
        var policy = makePolicy()
        let plain = DoorAlertPolicy.Detection(confidence: 0.38, box: CGRect(x: 0.0, y: 0, width: 0.44, height: 0.9))
        XCTAssertEqual(plain.centerX, 0.22, accuracy: 0.001) // in the middle 60 %, not the middle half
        XCTAssertEqual(policy.verdict(plain, sharpness: 22), "close")
        XCTAssertNil(policy.update(detections: [plain], sharpness: 22, at: 0.0))
        XCTAssertEqual(policy.update(detections: [plain], sharpness: 22, at: 0.2)?.stage, .close)
        XCTAssertEqual(policy.verdict(plain, sharpness: 5), "flat_frame")
        // What the device log says for it (Console: edu.blinder.app / warnings).
        let line = policy.candidateLine(plain, source: "door_model", sharpness: 22, heat: "nominal")
        XCTAssertEqual(line, "door.candidate conf=0.38 dist_steps=1 dist_m=0.80 source=door_model cx=0.22 area=0.40 sharp=22 "
                       + "heat=nominal verdict=close")
        XCTAssertEqual(policy.verdict(DoorAlertPolicy.Detection(confidence: 0.3, box: plain.box), sharpness: 200), "low_conf")
        XCTAssertEqual(policy.verdict(DoorAlertPolicy.Detection(confidence: 0.9, box: CGRect(x: 0, y: 0, width: 0.3, height: 0.9)),
                                      sharpness: 200), "off_centre")
    }

    func testTheSameDoorInViewWarnsOnce() {
        var policy = makePolicy()
        var alerts = 0
        // The same door in view for 25 s at 5 checks per second.
        for step in 0..<125 where policy.update(detections: [nearDoor], sharpness: 200, at: Double(step) * 0.2) != nil {
            alerts += 1
        }
        XCTAssertEqual(alerts, 1)
    }

    func testOnlyDoorsWithinTwoMetresAndStraightAheadCount() {
        let policy = makePolicy()
        // A whole door 0.564 of the frame tall: 3 m away.
        let threeMetres = DoorAlertPolicy.Detection(confidence: 0.9, box: CGRect(x: 0.4, y: 0.2, width: 0.25, height: 0.564))
        // Cut off at the top and the left: under 1 m, but its centre (0.15) is off to the side.
        let left = DoorAlertPolicy.Detection(confidence: 0.9, box: CGRect(x: 0.0, y: 0.0, width: 0.3, height: 0.9))
        let unsure = DoorAlertPolicy.Detection(confidence: 0.3, box: nearDoor.box)
        XCTAssertEqual(policy.metres(to: threeMetres), 3.0, accuracy: 0.01)
        XCTAssertFalse(policy.qualifiesHeadsUp(threeMetres))
        XCTAssertFalse(policy.qualifiesHeadsUp(left))
        XCTAssertFalse(policy.qualifiesClose(left))
        XCTAssertFalse(policy.qualifiesHeadsUp(unsure))
        XCTAssertTrue(policy.qualifiesHeadsUp(nearDoor))
        XCTAssertFalse(policy.qualifiesClose(nearDoor)) // 1.8 m is not 1 m yet
        // From a fifth to four fifths across counts as ahead (the middle 60 %).
        let quarter = DoorAlertPolicy.Detection(confidence: 0.9, box: CGRect(x: 0.0, y: 0.0, width: 0.5, height: 0.9))
        XCTAssertTrue(policy.qualifiesHeadsUp(quarter))
        XCTAssertTrue(policy.qualifiesClose(quarter))
    }

    func testBlankWallsNeverTriggerAWarning() {
        // The model sees a confident "door" in a flat wall or a covered lens (measured: 0.57-0.76
        // on uniform frames). Such frames are textureless, so the policy ignores them, also when
        // the "door" fills the whole view.
        var policy = makePolicy()
        let wholeView = DoorAlertPolicy.Detection(confidence: 0.9, box: CGRect(x: 0, y: 0, width: 1, height: 1))
        for step in 0..<20 {
            XCTAssertNil(policy.update(detections: [nearDoor, wholeView], sharpness: 3, at: Double(step) * 0.2))
        }
        XCTAssertEqual(policy.headsUp.streak, 0)
        XCTAssertEqual(policy.close.streak, 0)
    }

    func testABoxFillingTheWholeViewIsTheSpokenWarningNotTheHeadsUp() {
        // A door at 1 m is wider and taller than the view: its box is the whole picture.
        let policy = makePolicy()
        let wholeView = DoorAlertPolicy.Detection(confidence: 0.9, box: CGRect(x: 0.0, y: 0.0, width: 0.98, height: 0.97))
        XCTAssertFalse(policy.qualifiesHeadsUp(wholeView))
        XCTAssertTrue(policy.qualifiesClose(wholeView))
    }

    func testTheOtherDoorSourceWarningRestsThisOne() {
        // The door model and the item detectors watch the same door: one warning, not two.
        var policy = makePolicy()
        policy.rest(.headsUp, from: 0)
        for step in 1...60 { // the same door, 12 s in view
            XCTAssertNil(policy.update(detections: [nearDoor], sharpness: 200, at: Double(step) * 0.2))
        }
        // It leaves the view for 4 s, then a door is there again: that one may warn.
        for step in 61...80 {
            XCTAssertNil(policy.update(detections: [], sharpness: 200, at: Double(step) * 0.2))
        }
        XCTAssertNil(policy.update(detections: [nearDoor], sharpness: 200, at: 16.2))
        XCTAssertEqual(policy.update(detections: [nearDoor], sharpness: 200, at: 16.4)?.stage, .headsUp)
    }

    func testVisionBoxesAreFlippedToTopLeft() {
        let vision = CGRect(x: 0.2, y: 0.1, width: 0.3, height: 0.4) // origin bottom-left
        XCTAssertEqual(DoorDetector.topLeft(vision), CGRect(x: 0.2, y: 0.5, width: 0.3, height: 0.4))
    }
}

/// Rule 4 helpers that do not need a real face.
final class FaceBlurrerTests: XCTestCase {
    func testPaddingGrowsTheBoxAndStaysInsideTheImage() {
        let rect = FaceBlurrer.padded(CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2), by: 0.5,
                                      imageWidth: 100, imageHeight: 100)
        XCTAssertEqual(rect, CGRect(x: 30, y: 30, width: 40, height: 40))
        let corner = FaceBlurrer.padded(CGRect(x: 0, y: 0, width: 0.2, height: 0.2), by: 0.5,
                                        imageWidth: 100, imageHeight: 100)
        XCTAssertEqual(corner, CGRect(x: 0, y: 0, width: 30, height: 30))
    }

    func testCloseFacesGetBlocksSizedByTheFace() {
        let frame = CGRect(x: 0, y: 0, width: 720, height: 1280)
        // A small face far away: the frame rule wins (1280 / 24 ≈ 53 px blocks).
        let far = FaceBlurrer.strength(for: [CGRect(x: 300, y: 600, width: 60, height: 70)], in: frame)
        XCTAssertEqual(far.blockSize, 1280.0 / 24, accuracy: 0.001)
        // A face filling half the frame: at most 6 blocks across it.
        let near = FaceBlurrer.strength(for: [CGRect(x: 100, y: 300, width: 500, height: 640)], in: frame)
        XCTAssertGreaterThanOrEqual(near.blockSize, 640.0 / 6)
        XCTAssertGreaterThanOrEqual(near.blurRadius, near.blockSize / 2)
    }

    func testBlurChangesOnlyTheFaceRegion() throws {
        // Left half black, right half white; a "face" over the boundary gets blurred.
        let extent = CGRect(x: 0, y: 0, width: 200, height: 100)
        let black = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 100))
        let white = CIImage(color: .white).cropped(to: CGRect(x: 100, y: 0, width: 100, height: 100))
        let image = white.composited(over: black).cropped(to: extent)
        let face = CGRect(x: 80, y: 30, width: 40, height: 40)
        let output = FaceBlurrer().blur([face], in: image)
        XCTAssertEqual(output.extent, extent)

        let context = CIContext()
        func pixel(_ point: CGPoint, in picture: CIImage) -> UInt8 {
            var rgba = [UInt8](repeating: 0, count: 4)
            context.render(picture, toBitmap: &rgba, rowBytes: 4,
                           bounds: CGRect(origin: point, size: CGSize(width: 1, height: 1)),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return rgba[0]
        }
        // Inside the face, the hard black/white edge is gone: a grey-ish mix.
        let inside = pixel(CGPoint(x: 99, y: 50), in: output)
        XCTAssertGreaterThan(inside, 20)
        XCTAssertLessThan(inside, 235)
        // Far from the face, nothing changed.
        XCTAssertEqual(pixel(CGPoint(x: 10, y: 50), in: output), 0)
        XCTAssertEqual(pixel(CGPoint(x: 190, y: 50), in: output), 255)
    }

    func testNoFacesMeansTheSameImage() {
        let image = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 10, height: 10))
        XCTAssertTrue(FaceBlurrer().blur([], in: image) === image)
    }
}

/// The once-per-second `stats` packet.
final class StreamStatsCollectorTests: XCTestCase {
    func testOneSecondWindow() throws {
        var stats = StreamStatsCollector()
        for frame in 0..<30 {
            let time = Double(frame) / 30
            stats.cameraFrame(at: time)
            if frame.isMultiple(of: 3) {
                stats.sent(FrameScores(sharpness: 100, brightness: 0.5, novelty: 0.1), faces: 1, enhanced: frame == 0)
            } else if frame.isMultiple(of: 2) {
                stats.dropped(.blurry)
            } else {
                stats.dropped(.repeated)
            }
        }
        XCTAssertNil(stats.snapshotIfDue(at: 0.99, thermal: "nominal"))
        stats.cameraFrame(at: 1.0)
        let packet = try XCTUnwrap(stats.snapshotIfDue(at: 1.0, thermal: "fair"))
        XCTAssertEqual(packet.cameraFps, 31)
        XCTAssertEqual(packet.sentFps, 10)
        XCTAssertEqual(packet.facesBlurred, 10)
        XCTAssertEqual(packet.enhanced, 1)
        XCTAssertEqual(packet.droppedBlurry + packet.droppedRepeat, 20)
        XCTAssertEqual(packet.avgSharpness, 100)
        XCTAssertEqual(packet.thermal, "fair")
    }

    func testPacketUsesTheContractFieldNames() throws {
        let packet = StreamStatsPacket(t: 1, cameraFps: 30, sentFps: 9.5, droppedBlurry: 1, droppedRepeat: 2,
                                       facesBlurred: 0, avgSharpness: 1, avgBrightness: 0.5, enhanced: 0, thermal: "nominal")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder.api.encode(packet)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["t", "camera_fps", "sent_fps", "dropped_blurry", "dropped_repeat",
                                        "faces_blurred", "avg_sharpness", "avg_brightness", "enhanced", "thermal"])
    }
}
