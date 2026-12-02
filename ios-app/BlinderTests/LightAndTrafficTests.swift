import CoreGraphics
import CoreVideo
import XCTest
@testable import Blinder

/// "Are the lights on?" and the light detector (NativeVision/LightMeter, LightTone), and "What does the
/// light show?" (TrafficLightReader on synthetic lamps and real photo crops, TrafficLightTracker).
final class LightAndTrafficTests: XCTestCase {
    // MARK: - Light

    func testExposureValueFromTheCamerasSettings() throws {
        // f/1.6, 1/60 s, ISO 100: log2(1.6² × 60) = 7.26; eight times the ISO is three stops less light.
        XCTAssertEqual(try XCTUnwrap(CameraExposure(iso: 100, seconds: 1.0 / 60, fNumber: 1.6).ev100), 7.26, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(CameraExposure(iso: 800, seconds: 1.0 / 60, fNumber: 1.6).ev100), 4.26, accuracy: 0.01)
        XCTAssertNil(CameraExposure(iso: 0, seconds: 1.0 / 60, fNumber: 1.6).ev100)
    }

    func testExposureIsReadFromTheFramesExif() throws {
        let exif: [String: Any] = ["ISOSpeedRatings": [NSNumber(value: 400)], "ExposureTime": NSNumber(value: 1.0 / 60),
                                   "FNumber": NSNumber(value: 1.6), "BrightnessValue": NSNumber(value: 1.2)]
        let exposure = try XCTUnwrap(CameraExposure(exif: exif))
        XCTAssertEqual(exposure.iso, 400)
        XCTAssertEqual(exposure.brightnessValue, 1.2)
        XCTAssertNil(CameraExposure(exif: ["FNumber": NSNumber(value: 1.6)]))
    }

    func testSceneBrightnessCorrectsForAPictureThatIsTooDark() throws {
        let exposure = CameraExposure(iso: 100, seconds: 1.0 / 60, fNumber: 1.6) // EV 7.26
        // A picture of middle grey (luma ≈ 0.46, linear 0.18): the scene is exactly the exposure.
        XCTAssertEqual(try XCTUnwrap(LightMeter.ev(exposure, luma: 0.4614)), 7.26, accuracy: 0.05)
        // The camera ran out of exposure and the picture is 4 times darker in linear light: 2 stops less.
        let darker = ColorScience.gamma(0.045)
        XCTAssertEqual(try XCTUnwrap(LightMeter.ev(exposure, luma: darker)), 5.26, accuracy: 0.05)
    }

    func testLevels() {
        func sample(iso: Double, luma: Double) -> LightSample {
            LightSample(exposure: CameraExposure(iso: iso, seconds: 1.0 / 60, fNumber: 1.6), meanLuma: luma,
                        centreLuma: luma, clippedShare: [0, 0, 0], at: 0)
        }
        XCTAssertEqual(LightMeter.reading(sample(iso: 100, luma: 0.46)).level, .bright) // EV 7.3, an office
        XCTAssertEqual(LightMeter.reading(sample(iso: 800, luma: 0.46)).level, .dim)    // EV 4.3, a lamp-lit room
        XCTAssertEqual(LightMeter.reading(sample(iso: 3200, luma: 0.3)).level, .dark)   // EV 1.0
        XCTAssertEqual(LightMeter.reading(sample(iso: 3200, luma: 0.02)).level, .veryDark)
        let noExposure = LightSample(exposure: nil, meanLuma: 0.5, centreLuma: 0.5, clippedShare: [0, 0, 0], at: 0)
        XCTAssertNil(LightMeter.reading(noExposure).level)
        XCTAssertTrue(LightMeter.sentence(LightMeter.reading(noExposure), language: .english).hasPrefix("I'm not sure"))
    }

    func testTheBrightLightsSide() {
        XCTAssertEqual(LightMeter.brightSide([0.08, 0.01, 0]), .left)
        XCTAssertEqual(LightMeter.brightSide([0, 0.05, 0.01]), .ahead)
        XCTAssertEqual(LightMeter.brightSide([0, 0, 0.03]), .right)
        XCTAssertNil(LightMeter.brightSide([0.05, 0.04, 0]), "two bright sides: no single light")
        XCTAssertNil(LightMeter.brightSide([0.01, 0, 0]), "too little to be a lamp")
    }

    func testAWindowOnTheLeftOfARealFrame() throws {
        // A dim room (dark grey) with a blown-out window on the left third.
        var bytes: [UInt8] = []
        for _ in 0..<192 {
            for x in 0..<108 {
                let value: UInt8 = x < 25 ? 255 : 50
                bytes += [value, value, value, 255]
            }
        }
        let image = PixelImage(width: 108, height: 192, bytes: bytes)
        let sample = LightMeter.sample(image, exposure: CameraExposure(iso: 640, seconds: 1.0 / 60, fNumber: 1.6))
        XCTAssertGreaterThan(sample.clippedShare[0], 0.5)
        XCTAssertEqual(sample.clippedShare[2], 0)
        let reading = LightMeter.reading(sample)
        XCTAssertEqual(reading.brightLight, .left)
        let english = LightMeter.sentence(reading, language: .english)
        XCTAssertTrue(english.hasSuffix("There is a bright light on your left."), english)
        XCTAssertTrue(LightMeter.sentence(reading, language: .french).hasSuffix("Il y a une lumière vive à votre gauche."))
        XCTAssertTrue(LightMeter.sentence(reading, language: .arabic).hasSuffix("يوجد ضوء قوي على يسارك."))
    }

    func testSamplingACameraBuffer() throws {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 108, 192, kCVPixelFormatType_32BGRA, nil, &buffer)
        let pixelBuffer = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixelBuffer)).assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
        for y in 0..<192 {
            for x in 0..<108 {
                let pixel = base + y * rowBytes + x * 4
                pixel[0] = 200 // blue
                pixel[1] = 20
                pixel[2] = 10 // red
                pixel[3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        let sample = try XCTUnwrap(LightMeter.sample(pixelBuffer: pixelBuffer, exposure: nil, at: 3))
        XCTAssertEqual(sample.meanLuma, (0.2126 * 10 + 0.7152 * 20 + 0.0722 * 200) / 255, accuracy: 1e-6)
        XCTAssertEqual(sample.at, 3)
        // The camera's BGRA copy reads as RGB the right way round.
        let copy = try XCTUnwrap(PixelImage(pixelBuffer: pixelBuffer, normalizedCrop: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)))
        XCTAssertEqual(copy.width, 54)
        XCTAssertEqual(copy.height, 96)
        XCTAssertEqual(copy.rgb(3, 3), RGB8(10, 20, 200))
    }

    func testTonePitchFollowsTheLight() {
        XCTAssertEqual(LightTone.frequency(pointEV: -3, centreLuma: 0), 160, accuracy: 0.01)
        XCTAssertEqual(LightTone.frequency(pointEV: 20, centreLuma: 0), 2000, accuracy: 0.01)
        var last = 0.0
        for ev in stride(from: 0.0, through: 14, by: 1) {
            let frequency = LightTone.frequency(pointEV: ev, centreLuma: 0)
            XCTAssertGreaterThan(frequency, last)
            last = frequency
        }
        // Without exposure data: the picture's own brightness.
        XCTAssertLessThan(LightTone.frequency(pointEV: nil, centreLuma: 0.1), LightTone.frequency(pointEV: nil, centreLuma: 0.9))
    }

    // MARK: - Traffic lights: synthetic lamps

    func testSyntheticLamps() {
        XCTAssertEqual(TrafficLightReader.read(Self.housing(lamp: RGB8(255, 40, 30), at: .top)), LampReading(color: .red, shape: .round))
        XCTAssertEqual(TrafficLightReader.read(Self.housing(lamp: RGB8(40, 255, 160), at: .bottom)),
                       LampReading(color: .green, shape: .round))
        XCTAssertEqual(TrafficLightReader.read(Self.housing(lamp: RGB8(255, 170, 0), at: .middle)).color, .amber)
        XCTAssertNil(TrafficLightReader.read(Self.housing(lamp: nil, at: .top)).color, "nothing lit")
    }

    func testAnOrangeLitAmberLampIsAmberAndADimRedLensIsNothing() {
        // Measured on real photos (tools/native-eval, 2026-12-02): amber lamps light up at 10–30° (orange), and an
        // unlit signal's deep-red lens gives only dim "halo" pixels.
        XCTAssertEqual(TrafficLightReader.read(Self.housing(lamp: RGB8(255, 90, 20), at: .middle)).color, .amber)
        XCTAssertNil(TrafficLightReader.read(Self.housing(lamp: RGB8(120, 15, 20), at: .top)).color, "nothing is lit")
    }

    func testAGreenLampAtTheTopIsNotTrusted() {
        // Upright housing, green in the red lamp's place: a reflection or a wrong box, not an answer.
        XCTAssertNil(TrafficLightReader.read(Self.housing(lamp: RGB8(40, 255, 160), at: .top)).color)
        XCTAssertNil(TrafficLightReader.read(Self.housing(lamp: RGB8(255, 40, 30), at: .bottom)).color)
    }

    func testAWalkingFigureIsAFigure() {
        let reading = TrafficLightReader.read(Self.housing(figure: RGB8(40, 255, 160), at: .bottom))
        XCTAssertEqual(reading, LampReading(color: .green, shape: .figure))
        XCTAssertEqual(TrafficLightReader.read(Self.housing(figure: RGB8(255, 40, 30), at: .top)),
                       LampReading(color: .red, shape: .figure))
    }

    // MARK: - Traffic lights: real photos

    func testRealPedestrianLights() throws {
        XCTAssertEqual(TrafficLightReader.read(try NativeVisionTests.photo("traffic-red-figure")),
                       LampReading(color: .red, shape: .figure), "LED red standing figure, upper lamp")
        XCTAssertEqual(TrafficLightReader.read(try NativeVisionTests.photo("traffic-green-figures")),
                       LampReading(color: .green, shape: .figure), "Vienna's green figures, lower lamp")
        XCTAssertEqual(TrafficLightReader.read(try NativeVisionTests.photo("traffic-red-overexposed")).color, .red,
                       "an over-exposed red figure looks orange in the middle")
        XCTAssertEqual(TrafficLightReader.read(try NativeVisionTests.photo("traffic-green-small")).color, .green,
                       "41 x 79 pixels, across the street")
        XCTAssertNil(TrafficLightReader.read(try NativeVisionTests.photo("traffic-dark-housing")).color, "no lamp lit")
        XCTAssertNil(TrafficLightReader.read(try NativeVisionTests.photo("color-trees")).color, "leaves are not a lamp")
        XCTAssertNil(TrafficLightReader.read(try NativeVisionTests.photo("color-sky")).color, "the sky is not a lamp")
    }

    // MARK: - Several frames in a row

    func testThreeFramesInARowMakeAnAnswer() {
        var tracker = TrafficLightTracker()
        let green = LampReading(color: .green, shape: .figure)
        XCTAssertEqual(tracker.status(now: 0), .notSeen)
        _ = tracker.add(green, at: 0.0)
        _ = tracker.add(green, at: 0.2)
        XCTAssertEqual(tracker.status(now: 0.2), .unsure, "two frames are not enough")
        _ = tracker.add(nil, at: 0.4) // a frame where YOLO missed it does not break the run
        _ = tracker.add(green, at: 0.6)
        XCTAssertEqual(tracker.status(now: 0.6), .stable(.green, .figure))
        XCTAssertEqual(TrafficLightTracker.sentence(tracker.status(now: 0.6), language: .english),
                       "The pedestrian light shows the green walking figure. Listen to the traffic before you cross.")
        XCTAssertEqual(tracker.status(now: 3), .notSeen, "too old")
    }

    func testDisagreeingFramesAreUnsure() {
        var tracker = TrafficLightTracker()
        _ = tracker.add(LampReading(color: .red, shape: .round), at: 0)
        _ = tracker.add(LampReading(color: .green, shape: .round), at: 0.2)
        _ = tracker.add(LampReading(color: .red, shape: .round), at: 0.4)
        XCTAssertEqual(tracker.status(now: 0.4), .unsure)
        _ = tracker.add(LampReading(color: nil, shape: .unknown), at: 0.6)
        XCTAssertEqual(tracker.status(now: 0.6), .unsure)
        XCTAssertTrue(TrafficLightTracker.sentence(.unsure, language: .english).hasPrefix("I'm not sure"))
        // Three frames spread over more than 2 s are not "in a row".
        var slow = TrafficLightTracker()
        for time in [0.0, 1.2, 2.4] { _ = slow.add(LampReading(color: .red, shape: .round), at: time) }
        XCTAssertEqual(slow.status(now: 2.4), .unsure)
    }

    func testTheLightChanging() {
        var tracker = TrafficLightTracker()
        let red = LampReading(color: .red, shape: .figure), green = LampReading(color: .green, shape: .figure)
        var changes: [LampColor] = []
        for (index, reading) in ([red, red, red, red, green, green, green, green] as [LampReading]).enumerated() {
            if let change = tracker.add(reading, at: Double(index) * 0.2) { changes.append(change) }
        }
        XCTAssertEqual(changes, [.green], "the first red is not a change; red → green is, once")
        // Vehicle lights: green → amber → red still says red.
        var vehicle = TrafficLightTracker()
        changes = []
        let amber = LampReading(color: .amber, shape: .round)
        let sequence: [LampReading] = [green, green, green, amber, amber, amber, red, red, red]
        for (index, reading) in sequence.enumerated() {
            if let change = vehicle.add(reading, at: Double(index) * 0.4) { changes.append(change) }
        }
        XCTAssertEqual(changes, [.red])
    }

    func testSentencesForEachState() {
        let expected: [(TrafficLightTracker.Status, String)] = [
            (.stable(.red, .figure), "The pedestrian light shows the red standing figure."),
            (.stable(.red, .round), "The traffic light shows red."),
            (.stable(.green, .unknown), "The traffic light shows green. Listen to the traffic before you cross."),
            (.stable(.amber, .round), "The traffic light shows amber."),
        ]
        for (status, sentence) in expected {
            XCTAssertEqual(TrafficLightTracker.sentence(status, language: .english), sentence)
        }
        XCTAssertEqual(TrafficLightTracker.sentence(.stable(.green, .figure), language: .french),
                       "Le feu piéton montre le bonhomme vert qui marche. Écoutez la circulation avant de traverser.")
        XCTAssertEqual(TrafficLightTracker.sentence(.stable(.red, .round), language: .arabic), "إشارة المرور حمراء.")
    }

    // MARK: - Helpers

    enum Place { case top, middle, bottom }

    /// A dark 60 x 150 housing with one lit round lamp (or nothing) in the top, middle or bottom third.
    static func housing(lamp: RGB8?, at place: Place) -> PixelImage {
        draw { x, y in
            guard let lamp else { return nil }
            let centreY = place == .top ? 25.0 : place == .middle ? 75.0 : 125.0
            return hypot(Double(x) - 30, Double(y) - centreY) <= 18 ? lamp : nil
        }
    }

    /// The same housing with a lit stick figure: head, body, arms and two legs apart.
    static func housing(figure color: RGB8, at place: Place) -> PixelImage {
        let top = place == .top ? 6 : 81
        return draw { x, y in
            let row = y - top
            guard (0..<60).contains(row) else { return nil }
            let head = hypot(Double(x) - 30, Double(row) - 6) <= 5
            let body = (27...33).contains(x) && (11...38).contains(row)
            let arms = (19...41).contains(x) && (15...18).contains(row)
            let legs = (39...58).contains(row) && (abs(x - (30 - (row - 38) / 2)) <= 2 || abs(x - (30 + (row - 38) / 2)) <= 2)
            return head || body || arms || legs ? color : nil
        }
    }

    private static func draw(_ lit: (Int, Int) -> RGB8?) -> PixelImage {
        var bytes: [UInt8] = []
        for y in 0..<150 {
            for x in 0..<60 {
                let color = lit(x, y) ?? RGB8(28, 28, 30)
                bytes += [color.r, color.g, color.b, 255]
            }
        }
        return PixelImage(width: 60, height: 150, bytes: bytes)
    }
}
