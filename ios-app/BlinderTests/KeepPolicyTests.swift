import XCTest
@testable import Blinder

/// Decision D2: drop blurry and repeated frames, never fewer than 5 fps, never more than 15.
final class KeepPolicyTests: XCTestCase {
    private let sharpNew = FrameScores(sharpness: 300, brightness: 0.5, novelty: 0.2)
    private let blurry = FrameScores(sharpness: 5, brightness: 0.5, novelty: 0.2)
    private let repeated = FrameScores(sharpness: 300, brightness: 0.5, novelty: 0.001)

    func testFirstFrameIsAlwaysSent() {
        var policy = KeepPolicy()
        XCTAssertEqual(policy.decide(blurry, at: 0), .send(.first))
    }

    func testBlurryAndRepeatedFramesAreDropped() {
        var policy = KeepPolicy()
        _ = policy.decide(sharpNew, at: 0)
        XCTAssertEqual(policy.decide(blurry, at: 0.1), .drop(.blurry))
        XCTAssertEqual(policy.decide(repeated, at: 0.133), .drop(.repeated))
        XCTAssertEqual(policy.decide(sharpNew, at: 0.166), .send(.informative))
    }

    func testMaximumRateIsRespected() {
        var policy = KeepPolicy()
        _ = policy.decide(sharpNew, at: 0)
        XCTAssertEqual(policy.decide(sharpNew, at: 1.0 / 30), .drop(.tooSoon))
        XCTAssertEqual(policy.decide(sharpNew, at: 2.0 / 30), .send(.informative))
    }

    func testKeepAliveSendsEvenBlurryFramesAtTheMinimumRate() {
        var policy = KeepPolicy()
        _ = policy.decide(sharpNew, at: 0)
        XCTAssertEqual(policy.decide(blurry, at: 0.1), .drop(.blurry))
        XCTAssertEqual(policy.decide(blurry, at: 0.2), .send(.keepAlive))
    }

    /// A 30 fps camera pointed at a static scene still produces 5 frames per second.
    func testStaticSceneGivesFiveFramesPerSecond() {
        XCTAssertEqual(sentPerSecond(scores: repeated), 5, accuracy: 0.5)
        XCTAssertEqual(sentPerSecond(scores: blurry), 5, accuracy: 0.5)
    }

    /// A 30 fps camera on a busy, sharp scene is capped at 15 frames per second.
    func testBusySceneIsCappedAtFifteen() {
        XCTAssertEqual(sentPerSecond(scores: sharpNew), 15, accuracy: 0.5)
    }

    func testThermalThrottleLowersTheCap() {
        var policy = KeepPolicy()
        policy.configuration.maxFPS = 8
        var sent = 0
        for frame in 0..<300 where policy.decide(sharpNew, at: Double(frame) / 30).shouldSend {
            sent += 1
        }
        XCTAssertEqual(Double(sent) / 10, 7.5, accuracy: 0.6) // every 4th frame of 30 fps
    }

    private func sentPerSecond(scores: FrameScores) -> Double {
        var policy = KeepPolicy()
        var sent = 0
        for frame in 0..<300 where policy.decide(scores, at: Double(frame) / 30).shouldSend {
            sent += 1
        }
        return Double(sent) / 10
    }
}

/// Bonus Core Image clean-up: when to brighten and sharpen.
final class ImageEnhancerTests: XCTestCase {
    private let enhancer = ImageEnhancer()

    func testDarkFrameIsBrightened() {
        let plan = enhancer.plan(for: FrameScores(sharpness: 300, brightness: 0.08, novelty: 1))
        XCTAssertGreaterThan(plan.exposureEV, 0.5)
        XCTAssertLessThanOrEqual(plan.exposureEV, 1.5)
        XCTAssertGreaterThan(plan.shadowLift, 0)
        XCTAssertEqual(plan.sharpen, 0)
    }

    func testDarkerMeansStrongerButCapped() {
        let dim = enhancer.plan(for: FrameScores(sharpness: 300, brightness: 0.2, novelty: 1))
        let black = enhancer.plan(for: FrameScores(sharpness: 300, brightness: 0.0, novelty: 1))
        XCTAssertLessThan(dim.exposureEV, black.exposureEV)
        XCTAssertEqual(black.exposureEV, 1.5)
    }

    func testWellLitSharpFrameIsLeftAlone() {
        XCTAssertTrue(enhancer.plan(for: FrameScores(sharpness: 400, brightness: 0.5, novelty: 1)).isNone)
    }

    func testSoftFrameIsSharpened() {
        XCTAssertGreaterThan(enhancer.plan(for: FrameScores(sharpness: 70, brightness: 0.5, novelty: 1)).sharpen, 0)
    }

    func testApplyKeepsTheImageSize() {
        let image = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36))
        let plan = ImageEnhancer.Plan(exposureEV: 1, shadowLift: 0.6, sharpen: 0.5)
        XCTAssertEqual(enhancer.apply(plan, to: image).extent, image.extent)
    }
}
