import XCTest
@testable import Blinder

/// 12-02 walk test fixes: the close blank surface (a plain wall up close: sharpness ~5, the autofocus
/// never locks) in ObstaclePolicy, and the door from Apple Vision's scene label (an open doorway, no
/// box from either door model) in SceneDoorPolicy.
final class BlankWallAndSceneDoorTests: XCTestCase {
    // MARK: Blank wall

    /// Checks every 0.2 s from `start` for `seconds`, the lens unable to lock (moving), like at the wall.
    @discardableResult
    private func wall(_ policy: inout ObstaclePolicy, sharpness: Double = 5, brightness: Double = 0.42,
                      pitch: Double? = 5, novelty: Double = 0.01, enabled: Bool = true,
                      from start: Double, seconds: Double) -> [ObstaclePolicy.Outcome] {
        var outcomes: [ObstaclePolicy.Outcome] = []
        var time = start
        let lens = LensReading(position: 0.95, adjusting: true, lastAdjustEndedAt: nil)
        while time < start + seconds - 1e-9 {
            outcomes.append(policy.check(.init(lens: lens, novelty: novelty, depthAgrees: nil, enabled: enabled,
                                               time: time, sharpness: sharpness, brightness: brightness, pitchDown: pitch)))
            time += 0.2
        }
        return outcomes
    }

    func testAUniformLitFrameFacingAheadFiresOnceAfterSixTenthsOfASecond() {
        var policy = ObstaclePolicy()
        let outcomes = wall(&policy, from: 0, seconds: 3)
        XCTAssertEqual(outcomes.filter(\.fire).count, 1)
        XCTAssertEqual(outcomes.firstIndex { $0.fire }, 3) // 0, 0.2, 0.4 build; 0.6 s fires
        let fired = outcomes[3]
        XCTAssertEqual(fired.verdict, "fire_blank")
        XCTAssertEqual(fired.blank, "fire")
        XCTAssertTrue(fired.uniform)
        XCTAssertTrue(fired.gravityOK)
        XCTAssertEqual(outcomes[1].blank, "building")
        XCTAssertEqual(outcomes.last?.blank, "wait_rearm") // once per approach
    }

    func testOneTexturedCheckDoesNotStartOver() {
        var policy = ObstaclePolicy()
        wall(&policy, from: 0, seconds: 0.4) // 0, 0.2
        XCTAssertFalse(wall(&policy, sharpness: 22, from: 0.4, seconds: 0.2).contains(where: \.fire)) // one flicker
        let outcomes = wall(&policy, from: 0.6, seconds: 0.4)
        XCTAssertEqual(outcomes.first?.verdict, "fire_blank") // run started at 0: 0.6 s, 2 of the last 3
    }

    func testTheFloorOrCeilingNeverFires() {
        var floor = ObstaclePolicy()
        XCTAssertFalse(wall(&floor, pitch: 70, from: 0, seconds: 3).contains(where: \.fire))
        XCTAssertFalse(wall(&floor, pitch: 40, from: 3, seconds: 3).contains(where: \.fire))
        var ceiling = ObstaclePolicy()
        XCTAssertFalse(wall(&ceiling, pitch: -60, from: 0, seconds: 3).contains(where: \.fire))
        var noMotion = ObstaclePolicy()
        XCTAssertFalse(wall(&noMotion, pitch: nil, from: 0, seconds: 3).contains(where: \.fire))
        var tilted = ObstaclePolicy()
        XCTAssertTrue(wall(&tilted, pitch: -30, from: 0, seconds: 3).contains(where: \.fire)) // within 35°
    }

    func testADarkOrCoveredLensNeverFires() {
        var pocket = ObstaclePolicy()
        let outcomes = wall(&pocket, sharpness: 0.5, brightness: 0.03, from: 0, seconds: 3)
        XCTAssertFalse(outcomes.contains(where: \.fire))
        XCTAssertTrue(outcomes.allSatisfy { $0.uniform && $0.blank == "no" })
    }

    func testChangingFramesNeverFire() {
        var swung = ObstaclePolicy()
        XCTAssertFalse(wall(&swung, novelty: 0.25, from: 0, seconds: 3).contains(where: \.fire)) // motion blur
        var textured = ObstaclePolicy()
        XCTAssertFalse(wall(&textured, sharpness: 300, from: 0, seconds: 3).contains(where: \.fire)) // a normal scene
    }

    func testItReArmsWhenTextureIsBackAndKeepsTheGap() {
        var policy = ObstaclePolicy()
        XCTAssertEqual(wall(&policy, from: 0, seconds: 1).filter(\.fire).count, 1) // fired at 0.6
        wall(&policy, sharpness: 300, from: 1, seconds: 1.0) // texture back, but not for 1.5 s yet
        XCTAssertFalse(wall(&policy, from: 2, seconds: 1).contains(where: \.fire))
        wall(&policy, sharpness: 300, from: 3, seconds: 2) // texture for 1.6 s: re-armed
        let again = wall(&policy, from: 5, seconds: 1.6) // 6 s gap after 0.6: not before 6.6
        XCTAssertTrue(again.contains { $0.blank == "cooldown" })
        XCTAssertFalse(again.contains(where: \.fire))
        let later = wall(&policy, from: 6.8, seconds: 1)
        XCTAssertEqual(later.filter(\.fire).count, 1)
    }

    func testADoorWarningAndTheSwitchStillWin() {
        var policy = ObstaclePolicy()
        policy.noteDoorWarning(at: 0)
        let outcomes = wall(&policy, from: 0, seconds: 3)
        XCTAssertFalse(outcomes.contains(where: \.fire))
        XCTAssertTrue(outcomes.contains { $0.blank == "door_recent" })
        var off = ObstaclePolicy()
        let offOutcomes = wall(&off, enabled: false, from: 0, seconds: 3)
        XCTAssertTrue(offOutcomes.allSatisfy { !$0.fire && $0.verdict == "off" })
    }

    func testTheLensRuleFiringCoversTheBlankRule() {
        var policy = ObstaclePolicy()
        let near = LensReading(position: 0.65, adjusting: false, lastAdjustEndedAt: nil)
        var fired = 0
        for step in 0..<20 { // near and steady, the frame going flat as you get closer
            let check = ObstaclePolicy.Check(lens: near, novelty: 0.01, depthAgrees: nil, enabled: true,
                                             time: Double(step) * 0.2, sharpness: step < 6 ? 120 : 5,
                                             brightness: 0.4, pitchDown: 0)
            if policy.check(check).fire { fired += 1 }
        }
        XCTAssertEqual(fired, 1)
    }

    /// "When I'm close to hitting something, also alert on the phone and on the Apple Watch": a fired
    /// blank-surface check goes down the lens rule's path (onObstacle: the sentence, three taps, and the
    /// watch's obstacle alert with its banner); the scene-label door goes down the door's.
    func testAFiredBlankSurfaceAlertsTheWatchAsAnObstacle() throws {
        var policy = ObstaclePolicy()
        let fired = try XCTUnwrap(wall(&policy, from: 0, seconds: 1).first(where: \.fire))
        XCTAssertEqual(fired.alertMetres(near: 0.8), 0.8)
        XCTAssertNil(ObstaclePolicy.Outcome(fire: false, verdict: "far", metres: 3, lensMoving: false, steady: true)
            .alertMetres(near: 0.8))
        let alert = WatchLink.obstacleAlert()
        XCTAssertEqual(alert.message, .objectAhead(.obstacle))
        XCTAssertEqual(alert.kind, .object(.obstacle))
        XCTAssertEqual(alert.kind.logName, "object.obstacle")
        XCTAssertEqual(WatchHapticPattern.object(.obstacle), [.notification, .notification]) // strong taps
        XCTAssertEqual(WatchText.string(WatchText.alert(.obstacle), "en"), "Obstacle ahead.") // the banner
        XCTAssertEqual(WatchText.string(WatchText.alert(.obstacle), "fr"), "Obstacle devant vous.")
        XCTAssertEqual(WatchText.string(WatchText.alert(.obstacle), "ar"), "عائق أمامك.")
        let sceneDoor = DoorAlert(detection: .init(confidence: 0.8, box: CGRect(x: 0, y: 0, width: 1, height: 1)),
                                  at: Date(), metres: nil, stage: .close, sceneOnly: true)
        XCTAssertTrue(sceneDoor.speaks)
        XCTAssertEqual(WatchLink.message(for: sceneDoor, doorWarnings: true), .doorAhead)
    }

    func testTheLogLineShowsTheBlankFields() {
        var policy = ObstaclePolicy()
        let check = ObstaclePolicy.Check(lens: nil, novelty: 0.01, depthAgrees: nil, enabled: true, time: 0,
                                         sharpness: 4.6, brightness: 0.41, pitchDown: 3)
        let line = ObstaclePolicy.logLine(check, policy.check(check), depthCentreNearest: nil)
        XCTAssertTrue(line.contains("sharp=4.6 bright=0.41 pitch=3 uniform=true gravity_ok=true blank=building verdict=no_lens"),
                      line)
    }

    // MARK: Scene-label door

    func testThreeStrongLabelsInARowFireOnce() {
        var policy = SceneDoorPolicy()
        // The walk test's doorway, a classification about every 0.5 s.
        let labels: [Double?] = [0.39, 0.58, 0.80, 0.78, 0.72, 0.75, 0.8, 0.7, 0.9]
        let fired = labels.enumerated().map { index, conf in
            policy.update(sceneConfidence: conf, doorBox: false, at: Double(index) * 0.5)
        }
        XCTAssertEqual(fired.filter(\.self).count, 1)
        XCTAssertEqual(fired.firstIndex(of: true), 4) // 0.80, 0.78, 0.72
    }

    func testAWeakOrMissingLabelStartsOver() {
        var policy = SceneDoorPolicy()
        let labels: [Double?] = [0.8, 0.7, 0.5, 0.8, 0.7, nil, 0.9, 0.9]
        let fired = labels.enumerated().map { index, conf in
            policy.update(sceneConfidence: conf, doorBox: false, at: Double(index) * 0.5)
        }
        XCTAssertFalse(fired.contains(true))
    }

    func testABoxOwnsTheDoor() {
        var policy = SceneDoorPolicy()
        let fired = (0..<6).map { policy.update(sceneConfidence: 0.8, doorBox: true, at: Double($0) * 0.5) }
        XCTAssertFalse(fired.contains(true))
        XCTAssertTrue(policy.logLine(confidence: 0.8, doorBox: true, fired: false).hasSuffix("verdict=box_owns_it"))
    }

    func testOncePerDoorAndAgainForTheNextDoor() {
        var policy = SceneDoorPolicy()
        var fires: [Double] = []
        var time = 0.0
        func feed(_ conf: Double?, seconds: Double) {
            let end = time + seconds
            while time < end - 1e-9 {
                if policy.update(sceneConfidence: conf, doorBox: false, at: time) { fires.append(time) }
                time += 0.5
            }
        }
        feed(0.8, seconds: 15) // standing at the doorway: one warning
        feed(nil, seconds: 4) // the door left the view
        feed(0.8, seconds: 3) // the next door
        XCTAssertEqual(fires, [1.0, 20.0])
    }

    func testTheCooldownIsSharedWithTheBoxRules() {
        // A box-based "Take care, door … steps ahead." was just said: the scene label stays quiet.
        var scene = SceneDoorPolicy()
        scene.rest(from: 0)
        let afterBox = (1...12).map { scene.update(sceneConfidence: 0.85, doorBox: false, at: Double($0) * 0.5) }
        XCTAssertFalse(afterBox.contains(true))
        // The scene label spoke: the box rules count their spoken warning as given (FramePipeline rests them).
        var boxes = DoorAlertPolicy()
        boxes.rest(.close, from: 0)
        let near = DoorAlertPolicy.Detection(confidence: 0.8, box: CGRect(x: 0.15, y: 0, width: 0.7, height: 0.9))
        let alerts = (1...10).compactMap { boxes.update(detections: [near], sharpness: 200, at: Double($0) * 0.2) }
        XCTAssertTrue(alerts.allSatisfy { $0.stage != .close })
    }

    func testTheSceneLabelIsReadFromThePacket() {
        let items = [
            DetectionPacket.Item(id: "door", conf: 0.72, box: nil, src: .vision),
            DetectionPacket.Item(id: "door", conf: 0.4, box: CGRect(x: 0, y: 0, width: 0.5, height: 0.9), src: .yolo),
            DetectionPacket.Item(id: "hinge", conf: 0.6, box: CGRect(x: 0, y: 0, width: 0.1, height: 0.1), src: .open),
        ]
        let packet = DetectionPacket(capturedAt: Date(), language: .english, items: items)
        XCTAssertEqual(SceneDoorPolicy.confidence(in: packet), 0.72)
        let none = DetectionPacket(capturedAt: Date(), language: .english, items: Array(items.dropFirst()))
        XCTAssertNil(SceneDoorPolicy.confidence(in: none))
    }

    func testTheNoDistanceLineIsSafeAndRecordedAhead() {
        XCTAssertEqual(DoorWarningText.ahead(.english), "Take care, door ahead.")
        XCTAssertEqual(DoorWarningText.ahead(.french), "Attention, porte devant vous.")
        XCTAssertEqual(DoorWarningText.ahead(.arabic), "انتبه، باب أمامك.")
        XCTAssertTrue(Phrases.bundled.missingEntries().isEmpty)
        for language in AppLanguage.allCases {
            let sentence = DoorWarningText.ahead(language)
            XCTAssertEqual(SafetyFilter.bundled?.filter(sentence).hits ?? 0, 0, language.rawValue)
            let words = Set(sentence.lowercased().split { !$0.isLetter }.map(String.init))
            XCTAssertTrue(words.isDisjoint(with: ["safe", "clear", "go", "sûr", "libre", "allez"]), language.rawValue)
            XCTAssertTrue(ServerVoice.prefetchLines(language, phrases: .bundled).contains(sentence), language.rawValue)
        }
    }
}
