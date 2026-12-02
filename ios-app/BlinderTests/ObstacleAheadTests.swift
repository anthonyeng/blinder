import XCTest
@testable import Blinder

/// "Something right in front of you" (Warnings/ObstacleAhead.swift): the lens mapping, 2 of the last
/// 3 checks, the lens settling, re-arming, the cooldown, the door's own sentence, the switch, and the
/// sentences in the three languages, safe and recorded ahead.
final class ObstacleAheadTests: XCTestCase {
    /// The lens at about 0.57 m with the default closest focus (0.2 m): near.
    private static let near: Float = 0.65
    /// About 4 m: far.
    private static let far: Float = 0.95

    private func reading(_ position: Float, adjusting: Bool = false, endedAt: Double? = nil) -> LensReading {
        LensReading(position: position, adjusting: adjusting, lastAdjustEndedAt: endedAt)
    }

    /// Checks every 0.2 s from `start` for `seconds`; returns the outcomes.
    @discardableResult
    private func run(_ policy: inout ObstaclePolicy, lens: LensReading?, novelty: Double = 0.01, depth: Bool? = nil,
                     enabled: Bool = true, from start: Double, seconds: Double) -> [ObstaclePolicy.Outcome] {
        var outcomes: [ObstaclePolicy.Outcome] = []
        var time = start
        while time < start + seconds - 1e-9 {
            outcomes.append(policy.check(.init(lens: lens, novelty: novelty, depthAgrees: depth, enabled: enabled, time: time)))
            time += 0.2
        }
        return outcomes
    }

    // MARK: Lens mapping

    func testTheLensMapsToMetresLinearInDioptres() {
        XCTAssertEqual(LensDistance.metres(lensPosition: 0), 0.2, accuracy: 1e-9)
        XCTAssertEqual(LensDistance.metres(lensPosition: 0.75), 0.8, accuracy: 1e-6) // about one step: the threshold
        XCTAssertEqual(LensDistance.metres(lensPosition: 0.5, closestMetres: 0.15), 0.3, accuracy: 1e-6)
        XCTAssertTrue(LensDistance.metres(lensPosition: 1).isInfinite)
        XCTAssertTrue(LensDistance.metres(lensPosition: 1.2).isInfinite)
        XCTAssertGreaterThan(LensDistance.metres(lensPosition: 0.87), ObstaclePolicy.Configuration().farMetres)
        let positions: [Float] = [0, 0.2, 0.4, 0.6, 0.8, 0.9, 0.95]
        let metres = positions.map { LensDistance.metres(lensPosition: $0) }
        XCTAssertEqual(metres, metres.sorted()) // farther as the lens goes to 1
    }

    // MARK: Deciding

    func testNearAndSteadyFiresOnceInTwoOfThreeChecks() {
        var policy = ObstaclePolicy()
        let outcomes = run(&policy, lens: reading(Self.near), from: 0, seconds: 1.5)
        // Steady only from 0.6 s on; then two hits are needed.
        XCTAssertEqual(outcomes.prefix(3).map(\.verdict), ["not_steady", "not_steady", "not_steady"])
        XCTAssertEqual(outcomes.filter(\.fire).count, 1)
        let fired = outcomes.firstIndex { $0.fire }
        XCTAssertEqual(fired, 4) // 0.6 s hit, 0.8 s hit → fire
        XCTAssertEqual(outcomes[3].verdict, "hit_1_of_2")
        XCTAssertEqual(outcomes.last?.verdict, "wait_rearm") // once per approach
    }

    func testOneMissedCheckDoesNotStartOver() {
        var policy = ObstaclePolicy()
        run(&policy, lens: reading(Self.near), from: 0, seconds: 0.8) // up to 0.6: one hit
        XCTAssertFalse(policy.check(.init(lens: reading(Self.far), novelty: 0.01, depthAgrees: nil, enabled: true, time: 0.8)).fire)
        let third = policy.check(.init(lens: reading(Self.near), novelty: 0.01, depthAgrees: nil, enabled: true, time: 1.0))
        XCTAssertTrue(third.fire) // hit, miss, hit: 2 of the last 3
    }

    func testFarOrMovingLensNeverFires() {
        var policy = ObstaclePolicy()
        XCTAssertFalse(run(&policy, lens: reading(Self.far), from: 0, seconds: 3).contains(where: \.fire))
        var moving = ObstaclePolicy()
        let adjusting = run(&moving, lens: reading(Self.near, adjusting: true), from: 0, seconds: 3)
        XCTAssertFalse(adjusting.contains(where: \.fire))
        XCTAssertTrue(adjusting.allSatisfy { $0.verdict == "lens_moving" && $0.lensMoving })
        // Just stopped: ignored for 0.5 s after.
        var settling = ObstaclePolicy()
        let justStopped = run(&settling, lens: reading(Self.near, endedAt: 2.9), from: 2, seconds: 1.2)
        XCTAssertFalse(justStopped.contains(where: \.fire))
        XCTAssertEqual(justStopped.last?.verdict, "lens_moving") // 3.0 < 2.9 + 0.5
    }

    func testDepthDecidesWhenItRuns() {
        var disagree = ObstaclePolicy()
        let noDepth = run(&disagree, lens: reading(Self.near), depth: false, from: 0, seconds: 3)
        XCTAssertFalse(noDepth.contains(where: \.fire))
        XCTAssertEqual(noDepth.last?.verdict, "depth_disagrees")
        // Depth agreeing needs no steady frame (walking up to it).
        var agree = ObstaclePolicy()
        let outcomes = run(&agree, lens: reading(Self.near), novelty: 0.2, depth: true, from: 0, seconds: 0.4)
        XCTAssertEqual(outcomes.map(\.fire), [false, true])
        // No depth and a moving picture: not facing anything.
        var moving = ObstaclePolicy()
        XCTAssertFalse(run(&moving, lens: reading(Self.near), novelty: 0.2, from: 0, seconds: 3).contains(where: \.fire))
    }

    func testReArmsOnlyAfterTheLensSaidFarForOneAndAHalfSeconds() {
        var policy = ObstaclePolicy()
        XCTAssertEqual(run(&policy, lens: reading(Self.near), from: 0, seconds: 1).filter(\.fire).count, 1)
        // Far for only 1 s, then near again: still the same approach.
        run(&policy, lens: reading(Self.far), from: 10, seconds: 1)
        XCTAssertFalse(run(&policy, lens: reading(Self.near), from: 11, seconds: 2).contains(where: \.fire))
        XCTAssertFalse(policy.armed)
        // Far for 1.6 s: a new approach warns again.
        run(&policy, lens: reading(Self.far), from: 20, seconds: 1.8)
        XCTAssertTrue(policy.armed)
        XCTAssertEqual(run(&policy, lens: reading(Self.near), from: 22, seconds: 2).filter(\.fire).count, 1)
    }

    func testSixSecondsBetweenWarnings() {
        var policy = ObstaclePolicy()
        XCTAssertEqual(run(&policy, lens: reading(Self.near), from: 0, seconds: 1).filter(\.fire).count, 1) // at 0.8 s
        run(&policy, lens: reading(Self.far), from: 1, seconds: 1.8) // re-armed by 2.6 s
        XCTAssertTrue(policy.armed)
        let soon = run(&policy, lens: reading(Self.near), from: 3, seconds: 2)
        XCTAssertFalse(soon.contains(where: \.fire))
        XCTAssertTrue(soon.contains { $0.verdict == "cooldown" })
        XCTAssertEqual(run(&policy, lens: reading(Self.near), from: 5, seconds: 2.4).filter(\.fire).count, 1) // at 7 s
    }

    func testADoorWarningCoversTheSameApproach() {
        var policy = ObstaclePolicy()
        policy.noteDoorWarning(at: 0.5)
        let outcomes = run(&policy, lens: reading(Self.near), from: 0, seconds: 3)
        XCTAssertFalse(outcomes.contains(where: \.fire))
        XCTAssertTrue(outcomes.contains { $0.verdict == "door_recent" })
        // A door warning long before does not.
        var later = ObstaclePolicy()
        later.noteDoorWarning(at: 0)
        XCTAssertEqual(run(&later, lens: reading(Self.near), from: 4, seconds: 1).filter(\.fire).count, 1)
    }

    func testTheSwitchOffNeverFiresAndDefaultsOn() throws {
        var policy = ObstaclePolicy()
        let outcomes = run(&policy, lens: reading(Self.near), enabled: false, from: 0, seconds: 3)
        XCTAssertFalse(outcomes.contains(where: \.fire))
        XCTAssertTrue(outcomes.allSatisfy { $0.verdict == "off" })
        XCTAssertNil(run(&policy, lens: nil, from: 3, seconds: 0.2).first { $0.fire })

        let suite = "ObstacleAheadTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(ObstacleSwitch.key, "feature.obstacleAhead")
        XCTAssertTrue(ObstacleSwitch.isOn(defaults))
        defaults.set(false, forKey: ObstacleSwitch.key)
        XCTAssertFalse(ObstacleSwitch.isOn(defaults))
    }

    func testTheLogLineHasEveryField() {
        var policy = ObstaclePolicy()
        let check = ObstaclePolicy.Check(lens: reading(0.75), novelty: 0.02, depthAgrees: nil, enabled: true, time: 0)
        let line = ObstaclePolicy.logLine(check, policy.check(check), depthCentreNearest: nil)
        XCTAssertEqual(line, "obstacle.check lens=0.750 est_m=0.80 adjusting=false depth_centre_nearest=none steady=false "
            + "novelty=0.020 sharp=1000.0 bright=0.50 pitch=none uniform=false gravity_ok=false blank=no verdict=not_steady")
    }

    // MARK: The sentence

    func testTheSentenceInThreeLanguagesIsSafeAndRecordedAhead() {
        XCTAssertEqual(ObstacleWarningText.sentence(.english), "Careful, something right in front of you, about one step.")
        XCTAssertEqual(ObstacleWarningText.sentence(.french), "Attention, quelque chose juste devant vous, à environ un pas.")
        XCTAssertEqual(ObstacleWarningText.sentence(.arabic), "انتبه، يوجد شيء أمامك مباشرة، على بعد خطوة تقريبًا.")
        for language in AppLanguage.allCases {
            let sentence = ObstacleWarningText.sentence(language)
            XCTAssertEqual(SafetyFilter.bundled?.filter(sentence).hits ?? 0, 0, language.rawValue)
            let words = Set(sentence.lowercased().split { !$0.isLetter }.map(String.init))
            XCTAssertTrue(words.isDisjoint(with: ["safe", "clear", "go", "sûr", "libre", "allez"]), language.rawValue)
            XCTAssertTrue(ServerVoice.prefetchLines(language, phrases: .bundled).contains(sentence), language.rawValue)
        }
    }

    func testANewFixedLineChangesThePrefetchFingerprint() {
        let lines = ServerVoice.prefetchLines(.english, phrases: .bundled)
        XCTAssertEqual(ServerVoice.fingerprint(lines), ServerVoice.fingerprint(lines))
        XCTAssertNotEqual(ServerVoice.fingerprint(lines), ServerVoice.fingerprint(lines.filter {
            $0 != ObstacleWarningText.sentence(.english)
        }))
    }
}
