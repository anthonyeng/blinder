import CoreGraphics
import XCTest
@testable import Blinder

/// The 3D-audio object finder (Blinder/Finder/): understanding "find my cup" in three languages,
/// the bearing and distance maths, the state machine, and the head-turn integration.
final class FinderIntentTests: XCTestCase {
    func testLiveFindRequestsInThreeLanguages() {
        let cases: [(String, String)] = [
            ("Find my cup", "cup"), ("find the cup please", "cup"), ("Help me find my keys", "keys"),
            ("Where is my phone?", "cell_phone"), ("Where are my glasses", "glasses"), ("where's the door", "door"),
            ("Hey Blinder, look for a bottle", "bottle"), ("find my mug", "cup"), ("find my cups", "cup"),
            ("Trouve ma tasse", "cup"), ("Trouve-moi mes clés", "keys"), ("Où est la porte ?", "door"),
            ("Cherche mon téléphone s'il te plaît", "cell_phone"), ("Aide-moi à trouver la bouteille", "bottle"),
            ("أين الكوب", "cup"), ("أين الكوب؟", "cup"), ("وين مفاتيحي", "keys"), ("أين نظارتي", "glasses"),
            ("ابحث عن الهاتف", "cell_phone"), ("أين الباب", "door"), ("وين كوبي", "cup"), ("أين الكرسي", "chair"),
        ]
        for (utterance, id) in cases {
            XCTAssertEqual(FinderIntent.target(in: utterance), id, utterance)
        }
    }

    /// Past tense = a memory question: it still goes to the server, which searches the last 10 minutes.
    func testMemoryQuestionsAndOtherQuestionsAreNotTaken() {
        for utterance in [
            "Where did I leave my keys?", "Where was my cup?", "Have you seen my cup?", "Did I pass a door?",
            "Où ai-je laissé mes clés ?", "As-tu vu ma tasse ?", "Où était la porte ?",
            "أين تركت مفاتيحي؟", "هل رأيت الكوب؟", "أين كان الكوب؟",
            "find my unicorn", "where am I", "What's in front of me?", "find", "where is it", "Find my cup and my keys",
        ] {
            XCTAssertNil(FinderIntent.target(in: utterance), utterance)
        }
    }

    func testStopWords() {
        for utterance in ["stop", "Stop!", "stop please", "Arrête", "arrête de chercher", "توقف", "خلاص", "I found it"] {
            XCTAssertTrue(FinderIntent.isStop(utterance), utterance)
        }
        for utterance in ["stop sign", "where is the stop sign", "what's in front of me", ""] {
            XCTAssertFalse(FinderIntent.isStop(utterance), utterance)
        }
    }

    func testOnlyThingsADetectorCanBoxAreFindable() {
        let vocabulary = Vocabulary(items: [
            .init(id: "cup", en: "cup", fr: "tasse", ar: "كوب", coco: "cup"),
            .init(id: "pharmacy", en: "pharmacy", fr: "pharmacie", ar: "صيدلية", coco: nil),
        ], defaultFocus: [])
        let findable = FinderLexicon.findableIDs(vocabulary: vocabulary, everyday: nil, open: .empty)
        XCTAssertEqual(findable, ["cup"])
        let lexicon = FinderLexicon(vocabulary: vocabulary, findable: findable)
        XCTAssertEqual(FinderIntent.target(in: "find my cup", lexicon: lexicon), "cup")
        XCTAssertEqual(FinderIntent.target(in: "find my mug", lexicon: lexicon), "cup", "lexicon.py's extra words")
        XCTAssertNil(FinderIntent.target(in: "find the pharmacy", lexicon: lexicon))
        XCTAssertGreaterThan(FinderLexicon.bundled.count, 300, "the bundled vocabulary in three languages")
    }

    func testArabicAndPluralForms() {
        XCTAssertTrue(FinderLexicon.forms(of: "مفاتيحي").contains("مفاتيح"))
        XCTAssertTrue(FinderLexicon.forms(of: "نظارتي").contains("نظاره"))
        XCTAssertTrue(FinderLexicon.forms(of: "سيارات").contains("سياره"))
        XCTAssertEqual(FinderLexicon.withoutArticle("الكوب"), "كوب")
        XCTAssertEqual(FinderLexicon.withoutArticle("بالمفاتيح"), "مفاتيح")
        XCTAssertTrue(FinderLexicon.forms(of: "bouteilles").contains("bouteille"))
        XCTAssertTrue(FinderLexicon.forms(of: "batteries").contains("battery"))
        XCTAssertEqual(FinderLexicon.forms(of: "glass"), [])
    }

    @MainActor
    func testTheDetectorsOtherNamesForTheThingCount() {
        let routing = DetectorRouting(owners: ["cup": .yoloe], aliases: ["mug": "cup", "teacup": "cup", "armchair": "chair"])
        XCTAssertEqual(ObjectFinder.ids(standingFor: "cup", routing: routing), ["cup", "mug", "teacup"])
        XCTAssertEqual(ObjectFinder.ids(standingFor: "keys", routing: nil), ["keys"])
    }

    func testSwitchIsTheFeatureKey() throws {
        let name = "finder-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertTrue(FinderSettings.isEnabled(defaults), "on by default")
        defaults.set(false, forKey: "feature.objectFinder")
        XCTAssertFalse(FinderSettings.isEnabled(defaults))
    }
}

final class FinderGeometryTests: XCTestCase {
    /// tan(half the field of view) 0.6 across the frame's height, 0.3375 (9:16) across its width.
    private let optics = CameraOptics(tanHalfHeight: 0.6, tanHalfWidth: 0.3375)

    func testBearingFromTheBoxCentre() {
        let centred = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        XCTAssertEqual(FinderGeometry.azimuth(of: centred, optics: optics), 0, accuracy: 1e-9)
        XCTAssertEqual(FinderGeometry.elevation(of: centred, optics: optics), 0, accuracy: 1e-9)
        // Centre at the right edge: atan(0.3375) = 18.65° to the right.
        let right = CGRect(x: 0.9, y: 0.4, width: 0.2, height: 0.2)
        XCTAssertEqual(FinderGeometry.azimuth(of: right, optics: optics), 18.65, accuracy: 0.01)
        // A quarter of the way from the left: atan(−0.5 · 0.3375) = −9.58°.
        let left = CGRect(x: 0.15, y: 0.4, width: 0.2, height: 0.2)
        XCTAssertEqual(FinderGeometry.azimuth(of: left, optics: optics), -9.58, accuracy: 0.01)
        // Near the top of the picture is up: atan(0.4 · 2 · 0.6) = 25.64°.
        let high = CGRect(x: 0.4, y: 0, width: 0.2, height: 0.2)
        XCTAssertEqual(FinderGeometry.elevation(of: high, optics: optics), 25.64, accuracy: 0.01)
        XCTAssertTrue(FinderGeometry.isCentred(azimuth: 7.9))
        XCTAssertFalse(FinderGeometry.isCentred(azimuth: -8.1))
    }

    func testDistanceFromTheBoxAndCloseness() throws {
        // A cup (10 cm tall) whose box is 20 % of the picture's height: 0.10 / (2 · 0.6 · 0.2) = 0.42 m.
        let box = CGRect(x: 0.45, y: 0.4, width: 0.1, height: 0.2)
        let metres = try XCTUnwrap(FinderGeometry.metres(to: box, id: "cup", optics: optics))
        XCTAssertEqual(metres, 0.4167, accuracy: 0.001)
        XCTAssertTrue(FinderGeometry.isClose(box: box, metres: metres))
        XCTAssertEqual(FinderGeometry.nearness(box: box, metres: metres), 1)
        XCTAssertEqual(FinderGeometry.nearness(box: box, metres: 3), 0)
        XCTAssertEqual(FinderGeometry.nearness(box: box, metres: 1.75), 0.5, accuracy: 1e-9)
        // Unknown size: the box. A side of 5 % is far, 50 % is right there.
        XCTAssertNil(FinderGeometry.metres(to: box, id: "wallet", optics: optics))
        XCTAssertEqual(FinderGeometry.nearness(box: CGRect(x: 0, y: 0, width: 0.05, height: 0.05), metres: nil), 0, accuracy: 1e-9)
        XCTAssertEqual(FinderGeometry.nearness(box: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), metres: nil), 1, accuracy: 1e-9)
        XCTAssertFalse(FinderGeometry.isClose(box: CGRect(x: 0, y: 0, width: 0.1, height: 0.1), metres: nil))
        XCTAssertTrue(FinderGeometry.isClose(box: CGRect(x: 0, y: 0, width: 0.3, height: 0.4), metres: nil))
        // People and doors use the watch alerts' real sizes.
        XCTAssertEqual(FinderGeometry.realSize("door"), .door)
    }

    func testTheBeatQuickensAsItGetsCloser() {
        XCTAssertEqual(FinderGeometry.beepInterval(nearness: 0), 1.2, accuracy: 1e-9)
        XCTAssertEqual(FinderGeometry.beepInterval(nearness: 1), 0.15, accuracy: 1e-9)
        XCTAssertEqual(FinderGeometry.beepInterval(nearness: 2), 0.15, accuracy: 1e-9)
        XCTAssertLessThan(FinderGeometry.beepInterval(nearness: 0.6), FinderGeometry.beepInterval(nearness: 0.3))
    }

    func testPositionOnTheListenersSphere() {
        let ahead = FinderGeometry.position(azimuth: 0, elevation: 0)
        XCTAssertEqual(ahead.z, -1, accuracy: 1e-9)
        let right = FinderGeometry.position(azimuth: 90, elevation: 0)
        XCTAssertEqual(right.x, 1, accuracy: 1e-9)
        XCTAssertEqual(right.z, 0, accuracy: 1e-9)
        let up = FinderGeometry.position(azimuth: 0, elevation: 30)
        XCTAssertEqual(up.y, 0.5, accuracy: 1e-9)
    }

    func testTheMostConfidentBoxOfTheThingIsFollowed() throws {
        let items: [DetectionPacket.Item] = [
            .init(id: "cup", conf: 0.5, box: CGRect(x: 0.1, y: 0.4, width: 0.1, height: 0.1), src: .yolo),
            .init(id: "mug", conf: 0.8, box: CGRect(x: 0.7, y: 0.4, width: 0.1, height: 0.2), src: .open),
            .init(id: "bottle", conf: 0.99, box: CGRect(x: 0.45, y: 0.4, width: 0.1, height: 0.2), src: .yolo),
            .init(id: "cup", conf: 0.9, box: nil, src: .clip),
        ]
        let sighting = try XCTUnwrap(FinderSighting.best(in: items, matching: ["cup", "mug"], target: "cup", optics: optics))
        XCTAssertGreaterThan(sighting.azimuth, 8, "the mug on the right")
        XCTAssertFalse(sighting.centred)
        XCTAssertTrue(sighting.close)
        XCTAssertNil(FinderSighting.best(in: items, matching: ["keys"], target: "keys", optics: optics))
    }
}

final class FinderStateMachineTests: XCTestCase {
    private func sighting(azimuth: Double = 0, close: Bool = false) -> FinderSighting {
        FinderSighting(azimuth: azimuth, elevation: 0, nearness: close ? 1 : 0.3, metres: nil, close: close)
    }

    func testNotSeenThenAskTheServer() {
        var machine = FinderStateMachine(at: 0)
        XCTAssertEqual(machine.start(), [.say(.start), .tone(nil)])
        XCTAssertEqual(machine.tick(at: 1), [])
        XCTAssertEqual(machine.observe(nil, at: 3.1), [.say(.notSeenYet)])
        XCTAssertEqual(machine.tick(at: 5), [], "said once")
        XCTAssertEqual(machine.tick(at: 10), [.tone(nil), .askServer, .finish])
        XCTAssertFalse(machine.isRunning)
        XCTAssertEqual(machine.tick(at: 11), [])
    }

    func testSeenTheToneFollowsAndATickWhenCentred() {
        var machine = FinderStateMachine(at: 0)
        let left = sighting(azimuth: -20)
        XCTAssertEqual(machine.observe(left, at: 1), [.tone(left)])
        XCTAssertEqual(machine.phase, .tracking)
        let centred = sighting(azimuth: 2)
        XCTAssertEqual(machine.observe(centred, at: 1.2), [.tone(centred), .hapticTick])
        XCTAssertEqual(machine.observe(centred, at: 1.4), [.tone(centred)], "not every packet")
        XCTAssertEqual(machine.observe(centred, at: 2.3), [.tone(centred), .hapticTick], "about once a second while centred")
    }

    func testLostThenFoundAgainOrAskTheServer() {
        var machine = FinderStateMachine(at: 0)
        _ = machine.observe(sighting(azimuth: 20), at: 1)
        XCTAssertEqual(machine.tick(at: 2), [])
        XCTAssertEqual(machine.tick(at: 2.6), [.tone(nil), .say(.lostIt)])
        XCTAssertEqual(machine.phase, .lost)
        let back = sighting(azimuth: 15)
        XCTAssertEqual(machine.observe(back, at: 5), [.tone(back)])
        XCTAssertEqual(machine.tick(at: 6.6), [.tone(nil), .say(.lostIt)])
        XCTAssertEqual(machine.tick(at: 16.6), [.tone(nil), .askServer, .finish])
    }

    func testFoundWhenCloseAndCentredThreeTimesInARow() {
        var machine = FinderStateMachine(at: 0)
        let there = sighting(azimuth: 1, close: true)
        _ = machine.observe(there, at: 1)
        _ = machine.observe(sighting(azimuth: 12, close: true), at: 1.2) // drifted off: start again
        _ = machine.observe(there, at: 1.4)
        _ = machine.observe(there, at: 1.6)
        let actions = machine.observe(there, at: 1.8)
        XCTAssertEqual(Array(actions.suffix(3)), [.tone(nil), .say(.found), .finish])
        XCTAssertFalse(machine.isRunning)
    }

    func testStopAndTimeOut() {
        var machine = FinderStateMachine(at: 0)
        XCTAssertEqual(machine.stop(), [.tone(nil), .say(.stopped), .finish])
        XCTAssertEqual(machine.stop(), [])
        var long = FinderStateMachine(at: 0)
        for time in stride(from: 1.0, to: 120, by: 1) {
            _ = long.observe(sighting(azimuth: 30), at: time) // seen but never reached
        }
        XCTAssertEqual(long.tick(at: 120), [.tone(nil), .say(.timedOut), .finish])
    }
}

final class FinderTextTests: XCTestCase {
    func testLinesInThreeLanguages() {
        XCTAssertEqual(FinderText.line(.found, id: "cup", .english), "Cup, in front of you, close.")
        XCTAssertEqual(FinderText.line(.found, id: "cup", .french), "Tasse, devant vous, proche.")
        XCTAssertEqual(FinderText.line(.found, id: "cup", .arabic), "كوب، أمامك، قريب.")
        XCTAssertEqual(FinderText.line(.notSeenYet, id: "cup", .english), "I don't see a cup yet. Turn slowly.")
        XCTAssertEqual(FinderText.line(.notSeenYet, id: "keys", .english), "I don't see keys yet. Turn slowly.")
        XCTAssertEqual(FinderText.line(.notSeenYet, id: "cup", .french), "Je ne vois pas encore de tasse. Tournez lentement.")
        XCTAssertEqual(FinderText.frenchDe("ordinateur portable"), "d'ordinateur portable")
        XCTAssertEqual(FinderText.withArticle("apple"), "an apple")
    }

    /// The fallback is worded so the server's rules read it as a "find" question over the whole memory.
    func testMemoryQuestions() {
        XCTAssertEqual(FinderText.memoryQuestion(id: "cup", .english), "Have you seen the cup earlier? Where was it?")
        XCTAssertTrue(FinderText.memoryQuestion(id: "cup", .french).contains("plus tôt"))
        XCTAssertTrue(FinderText.memoryQuestion(id: "cup", .arabic).contains("سابقا"))
        // And it is not itself a live "find" request.
        for language in AppLanguage.allCases {
            XCTAssertNil(FinderIntent.target(in: FinderText.memoryQuestion(id: "cup", language)))
        }
    }

    func testNoLineSaysSafe() throws {
        let filter = try TestSupport.safetyFilter()
        let lines: [FinderStateMachine.Line] = [.start, .notSeenYet, .lostIt, .found, .stopped, .timedOut]
        for language in AppLanguage.allCases {
            var texts = lines.map { FinderText.line($0, id: "door", language) }
            texts += [FinderText.checkingEarlier(language), FinderText.memoryQuestion(id: "door", language),
                      FinderText.settingsTitle(language), FinderText.settingsToggle(language),
                      FinderText.settingsFooter(language), FinderText.statusRunning("door", language),
                      FinderText.stopButton(language)]
            for text in texts {
                XCTAssertFalse(text.isEmpty)
                XCTAssertFalse(filter.isBlocked(text), "blocked: \(text)")
            }
        }
    }
}

final class YawIntegratorTests: XCTestCase {
    private typealias Sample = YawIntegrator.Sample

    /// Turning left at 1 rad/s for one second gives +1 rad, whichever way the device is held.
    func testTurnAboutTheVerticalWhateverTheHolding() {
        let holdings: [(rotation: Vector3, gravity: Vector3)] = [
            (Vector3(x: 0, y: 1, z: 0), Vector3(x: 0, y: -1, z: 0)), // upright in portrait (camera ahead)
            (Vector3(x: 0, y: 0, z: 1), Vector3(x: 0, y: 0, z: -1)), // flat on a table, screen up
            (Vector3(x: 1, y: 0, z: 0), Vector3(x: -1, y: 0, z: 0)), // on its side
        ]
        for holding in holdings {
            var yaw = YawIntegrator()
            for step in 0...50 {
                yaw.add(Sample(t: Double(step) / 50, rotation: holding.rotation, gravity: holding.gravity))
            }
            XCTAssertEqual(yaw.yaw, 1, accuracy: 1e-9)
        }
    }

    func testTurningAboutAnotherAxisIsNotATurn() {
        var yaw = YawIntegrator()
        for step in 0...50 {
            yaw.add(Sample(t: Double(step) / 50, rotation: Vector3(x: 1, y: 0, z: 0), gravity: Vector3(x: 0, y: -1, z: 0))) // tilting
        }
        XCTAssertEqual(yaw.yaw, 0, accuracy: 1e-9)
    }

    func testAGapIsNotGuessed() {
        var yaw = YawIntegrator()
        let turning = Vector3(x: 0, y: 1, z: 0)
        let down = Vector3(x: 0, y: -1, z: 0)
        yaw.add(Sample(t: 0, rotation: turning, gravity: down))
        yaw.add(Sample(t: 2, rotation: turning, gravity: down))
        XCTAssertEqual(yaw.yaw, 0)
    }
}
