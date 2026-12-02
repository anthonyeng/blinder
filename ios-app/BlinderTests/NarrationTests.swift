import CoreGraphics
import XCTest
@testable import Blinder

/// Live narration (Narration/): the spoken commands, direction / distance / approach math, the
/// change detection with its per-object memory and cooldowns, the wording in EN/FR/AR, the gate
/// that keeps it behind everything else, and the speech priority it uses.
final class NarrationTests: XCTestCase {
    // MARK: - Commands (whole utterance, EN/FR/AR)

    func testStartCommandsInThreeLanguages() {
        for text in ["Start narrating", "start narrating please", "Hey Blinder, start narration.", "Narrate",
                     "Commence à décrire", "commence a décrire s'il te plaît", "Active la narration",
                     "ابدأ الوصف", "ابدأ الوصفَ من فضلك", "شغّل الوصف"] {
            XCTAssertEqual(NarrationCommands.parse(text), .start, text)
        }
    }

    func testStopCommandsInThreeLanguages() {
        for text in ["Stop", "stop.", "Stop narrating", "Please stop", "Arrête", "arrête !", "Arrêter la narration",
                     "توقف", "توقّف من فضلك", "أوقف الوصف"] {
            XCTAssertEqual(NarrationCommands.parse(text), .stop, text)
        }
    }

    func testQuestionsAreNotCommands() {
        for text in ["What does the stop sign say?", "Can you describe the street when I start walking?",
                     "Is there a narration on the poster?", "Décris la rue devant moi", "أين موقف الحافلات",
                     "stop sign", "", "please"] {
            XCTAssertNil(NarrationCommands.parse(text), text)
        }
    }

    // MARK: - Direction, clock, distance, approach

    func testSectorsFromTheBoxCentre() {
        XCTAssertEqual(NarrationSector(midX: 0.1), .left)
        XCTAssertEqual(NarrationSector(midX: 0.34), .left)
        XCTAssertEqual(NarrationSector(midX: 0.5), .ahead)
        XCTAssertEqual(NarrationSector(midX: 0.66), .right)
    }

    func testClockPositionsFollowTheCameraAngle() {
        let optics = CameraOptics.typical // about 39° across the portrait width: 11 to 1 o'clock
        XCTAssertEqual(NarrationBearing.clock(midX: 0.5, optics: optics), 12)
        XCTAssertEqual(NarrationBearing.clock(midX: 0.0, optics: optics), 11)
        XCTAssertEqual(NarrationBearing.clock(midX: 1.0, optics: optics), 1)
        // A wide camera (90° each side) reaches 9 and 3 o'clock.
        let wide = CameraOptics(tanHalfHeight: 100, tanHalfWidth: 100)
        XCTAssertEqual(NarrationBearing.clock(midX: 0.0, optics: wide), 9)
        XCTAssertEqual(NarrationBearing.clock(midX: 1.0, optics: wide), 3)
    }

    func testDistanceUsesTheRealSizeWhenKnown() {
        let optics = CameraOptics.typical
        // A person whose box is half the frame's height: 1.7 / (2 · tan · 0.5) ≈ 2.7 m.
        let person = CGRect(x: 0.4, y: 0.25, width: 0.1, height: 0.5)
        let expected = Distance.metres(to: person, size: .person, optics: optics)
        XCTAssertEqual(NarrationDistance.estimate(id: "person", box: person, optics: optics),
                       .metres(Int(expected.rounded())))
        XCTAssertEqual(NarrationDistance.estimate(id: "person", box: CGRect(x: 0.5, y: 0.5, width: 0.01, height: 0.05)), .far)
        // No real size: a big box is "close", a small one says nothing.
        XCTAssertEqual(NarrationDistance.estimate(id: "chair", box: CGRect(x: 0.2, y: 0.3, width: 0.3, height: 0.5)), .close)
        XCTAssertEqual(NarrationDistance.estimate(id: "chair", box: CGRect(x: 0.2, y: 0.3, width: 0.1, height: 0.1)), .unknown)
        XCTAssertTrue(NarrationDistance.metres(1).isNear)
        XCTAssertTrue(NarrationDistance.metres(3).isNear)
        XCTAssertFalse(NarrationDistance.metres(5).isNear)
    }

    func testApproachFromBoxGrowth() {
        XCTAssertEqual(NarrationMotion.from(history: [(0, 0.02), (0.5, 0.025), (1.0, 0.03)]), .approaching)
        XCTAssertEqual(NarrationMotion.from(history: [(0, 0.04), (1.0, 0.025)]), .leaving)
        XCTAssertEqual(NarrationMotion.from(history: [(0, 0.03), (1.0, 0.032)]), .steady)
        // Too short a span is jitter, not motion.
        XCTAssertEqual(NarrationMotion.from(history: [(0, 0.02), (0.3, 0.04)]), .steady)
    }

    // MARK: - Change detection, memory, cooldowns

    private func item(_ id: String, _ box: CGRect, conf: Double = 0.8, src: DetectionPacket.Item.Source = .yolo,
                      text: String? = nil) -> DetectionPacket.Item {
        DetectionPacket.Item(id: id, conf: conf, box: box, src: src, text: text)
    }

    private let chairLeft = CGRect(x: 0.05, y: 0.4, width: 0.2, height: 0.3)
    private let tableRight = CGRect(x: 0.7, y: 0.5, width: 0.25, height: 0.2)

    func testANewThingIsSaidOnceItIsConfirmed() {
        var tracker = NarrationTracker()
        tracker.update([item("chair", chairLeft)], at: 0)
        XCTAssertEqual(tracker.take(at: 0), [], "one packet is not enough")
        tracker.update([item("chair", chairLeft)], at: 0.2)
        let events = tracker.take(at: 0.2)
        XCTAssertEqual(events.count, 1)
        guard case let .object(id, bearing, _) = events.first else { return XCTFail("expected an object") }
        XCTAssertEqual(id, "chair")
        XCTAssertEqual(bearing.sector, .left)
        // Still there: nothing new to say.
        tracker.update([item("chair", chairLeft)], at: 3)
        XCTAssertEqual(tracker.take(at: 3), [])
    }

    func testAThingLostAndFoundAgainIsNotRepeatedWithinTheCooldown() {
        var tracker = NarrationTracker()
        tracker.update([item("chair", chairLeft)], at: 0)
        tracker.update([item("chair", chairLeft)], at: 0.2)
        XCTAssertEqual(tracker.take(at: 0.2).count, 1)
        // The detector loses it for 3 s (the track ends), then finds it again on the same side.
        tracker.update([], at: 3.2)
        tracker.update([item("chair", chairLeft)], at: 5)
        tracker.update([item("chair", chairLeft)], at: 5.2)
        XCTAssertEqual(tracker.take(at: 5.2), [], "the per-object memory holds for the cooldown")
        // After the cooldown (25 s in normal) it is news again.
        tracker.update([], at: 27)
        tracker.update([item("chair", chairLeft)], at: 30)
        tracker.update([item("chair", chairLeft)], at: 30.2)
        XCTAssertEqual(tracker.take(at: 30.2).count, 1)
    }

    func testMostImportantFirstAndAtMostMaxEvents() {
        var tracker = NarrationTracker(config: .for(.calm)) // one event, near things only
        let farBench = CGRect(x: 0.45, y: 0.45, width: 0.08, height: 0.08) // no known size, small: no distance
        let nearChair = CGRect(x: 0.4, y: 0.3, width: 0.3, height: 0.5)
        for t in [0.0, 0.2] {
            tracker.update([item("bench", farBench), item("chair", nearChair)], at: t)
        }
        let events = tracker.take(at: 0.2)
        XCTAssertEqual(events.count, 1)
        guard case let .object(id, _, distance) = events.first else { return XCTFail("expected an object") }
        XCTAssertEqual(id, "chair")
        XCTAssertEqual(distance, .close)
        tracker.update([item("bench", farBench), item("chair", nearChair)], at: 5.2)
        XCTAssertEqual(tracker.take(at: 5.2), [], "calm never mentions the far bench")
    }

    func testDetailedSaysMoreThanNormal() {
        var normal = NarrationTracker(config: .for(.normal))
        var detailed = NarrationTracker(config: .for(.detailed))
        let things = [item("chair", chairLeft), item("dining_table", tableRight),
                      item("bench", CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)),
                      item("exit_sign", CGRect(x: 0.4, y: 0.1, width: 0.2, height: 0.05), src: .vision, text: "EXIT")]
        for t in [0.0, 0.2] {
            normal.update(things, at: t)
            detailed.update(things, at: t)
        }
        let saidNormally = normal.take(at: 0.2)
        XCTAssertEqual(saidNormally.count, 2)
        XCTAssertFalse(saidNormally.contains { if case .sign = $0 { true } else { false } }, "signs are detailed only")
        XCTAssertEqual(detailed.take(at: 0.2).count, 3)
    }

    func testPeopleAreCountedWithMotionNeverMore() {
        var tracker = NarrationTracker()
        let walker = { (height: Double) in CGRect(x: 0.45, y: 0.3, width: height / 3, height: height) }
        let stander = CGRect(x: 0.55, y: 0.35, width: 0.06, height: 0.18)
        // One person grows from 0.15 to 0.3 of the frame's height in a second: coming closer.
        for (t, height) in [(0.0, 0.15), (0.4, 0.2), (0.8, 0.25), (1.2, 0.3)] {
            tracker.update([item("person", walker(height)), item("person", stander)], at: t)
        }
        let events = tracker.take(at: 1.2)
        XCTAssertEqual(events.first, .people(count: 2, sector: .ahead, approaching: 1, leaving: 0))
        XCTAssertEqual(NarrationText.sentence(events[0], language: .english, clock: false),
                       "Two people ahead, one coming towards you.")
        // Still coming, within the approach cooldown (8 s): not repeated.
        tracker.update([item("person", walker(0.34)), item("person", stander)], at: 1.6)
        XCTAssertEqual(tracker.take(at: 1.6), [])
    }

    func testPlacesNeedTwoPacketsAndAreSaidOnce() {
        var tracker = NarrationTracker()
        let shop = DetectionPacket.Item(id: "supermarket", conf: 0.6, box: nil, src: .vision)
        tracker.update([shop], at: 0)
        XCTAssertEqual(tracker.take(at: 0), [])
        tracker.update([shop], at: 0.5)
        XCTAssertEqual(tracker.take(at: 0.5), [.scene(id: "supermarket")])
        tracker.update([shop], at: 4)
        tracker.update([shop], at: 4.5)
        XCTAssertEqual(tracker.take(at: 4.5), [])
        // A weak place label (MobileCLIP, or low confidence) is not a place.
        var other = NarrationTracker()
        let weak = DetectionPacket.Item(id: "crosswalk", conf: 0.25, box: nil, src: .vision)
        other.update([weak], at: 0)
        other.update([weak], at: 0.5)
        XCTAssertEqual(other.take(at: 0.5), [])
    }

    func testAWarningMarksWhatIsInViewAsSaid() {
        var tracker = NarrationTracker()
        let door = CGRect(x: 0.4, y: 0.1, width: 0.25, height: 0.8)
        tracker.update([item("door", door)], at: 0)
        tracker.update([item("door", door)], at: 0.2)
        tracker.markAllSaid(at: 0.2) // "Door, 2 meters ahead." was just spoken by the door warning
        XCTAssertEqual(tracker.take(at: 0.3), [])
    }

    // MARK: - Wording, EN/FR/AR

    func testSentencesInThreeLanguages() {
        let chair = NarrationEvent.object(id: "chair", bearing: NarrationBearing(sector: .left, clock: 11), distance: .close)
        XCTAssertEqual(NarrationText.sentence(chair, language: .english, clock: false), "Chair on your left, close.")
        XCTAssertEqual(NarrationText.sentence(chair, language: .french, clock: false), "Chaise à gauche, tout près.")
        XCTAssertEqual(NarrationText.sentence(chair, language: .arabic, clock: false), "كرسي على يسارك، قريب.")
        XCTAssertEqual(NarrationText.sentence(chair, language: .english, clock: true), "Chair at 11 o'clock, close.")

        let car = NarrationEvent.object(id: "car", bearing: NarrationBearing(sector: .ahead, clock: 12), distance: .metres(6))
        // In steps, not metres (12-02): 6 m is "a few steps", 2 m about three.
        XCTAssertEqual(NarrationText.sentence(car, language: .english, clock: false), "Car ahead, a few steps.")
        XCTAssertEqual(NarrationText.sentence(car, language: .french, clock: false), "Voiture devant, à quelques pas.")
        XCTAssertEqual(NarrationText.sentence(car, language: .arabic, clock: false), "سيارة أمامك، على بعد بضع خطوات.")
        let nearCar = NarrationEvent.object(id: "car", bearing: NarrationBearing(sector: .ahead, clock: 12), distance: .metres(2))
        XCTAssertEqual(NarrationText.sentence(nearCar, language: .english, clock: false), "Car ahead, about three steps.")
        XCTAssertEqual(NarrationText.sentence(nearCar, language: .french, clock: false), "Voiture devant, à environ trois pas.")
        XCTAssertEqual(NarrationText.sentence(nearCar, language: .arabic, clock: false), "سيارة أمامك، على بعد ثلاث خطوات تقريبًا.")

        let people = NarrationEvent.people(count: 2, sector: .ahead, approaching: 1, leaving: 0)
        XCTAssertEqual(NarrationText.sentence(people, language: .french, clock: false),
                       "Deux personnes devant, dont une qui s'approche.")
        XCTAssertEqual(NarrationText.sentence(people, language: .arabic, clock: false),
                       "شخصان أمامك، واحد منهم يقترب منك.")
        XCTAssertEqual(NarrationText.sentence(.people(count: 1, sector: nil, approaching: 1, leaving: 0),
                                              language: .english, clock: false), "One person around you, coming towards you.")
        XCTAssertEqual(NarrationText.sentence(.scene(id: "supermarket"), language: .english, clock: false),
                       "You're entering a shop.")
    }

    func testArabicCountsAndMetres() {
        XCTAssertEqual(NarrationText.arabicMetres(2), "مترين")
        XCTAssertEqual(NarrationText.arabicMetres(4), "4 أمتار")
        XCTAssertEqual(NarrationText.arabicMetres(12), "12 مترًا")
        XCTAssertEqual(NarrationText.peopleCount(1, .arabic), "شخص واحد")
        XCTAssertEqual(NarrationText.peopleCount(3, .arabic), "3 أشخاص")
        XCTAssertEqual(NarrationText.peopleCount(11, .arabic), "11 شخصًا")
    }

    func testEveryNarrationSentenceIsTranslatedAndNeverSaysSafe() throws {
        let safety = try TestSupport.safetyFilter()
        var sentences: [String] = []
        for language in AppLanguage.allCases {
            sentences += NarrationText.Phrase.allCases.map { NarrationText.text($0, language) }
            sentences += NarrationTracker.places.map {
                NarrationText.sentence(.scene(id: $0), language: language, clock: false)
            }
            for sector in NarrationSector.allCases {
                for distance in [NarrationDistance.metres(1), .metres(4), .close, .far, .unknown] {
                    sentences.append(NarrationText.sentence(
                        .object(id: "door", bearing: NarrationBearing(sector: sector, clock: 12), distance: distance),
                        language: language, clock: false))
                }
                sentences.append(NarrationText.people(count: 3, sector: sector, approaching: 2, leaving: 1, language))
            }
        }
        for place in NarrationTracker.places {
            XCTAssertNotNil(NarrationText.places[place], "no sentence for \(place)")
        }
        for sentence in sentences {
            XCTAssertFalse(sentence.isEmpty)
            XCTAssertFalse(safety.isBlocked(sentence), "blocked by the safe filter: \(sentence)")
        }
        XCTAssertNotEqual(NarrationText.text(.started, .french), NarrationText.text(.started, .english))
        XCTAssertNotEqual(NarrationText.text(.started, .arabic), NarrationText.text(.started, .english))
    }

    // MARK: - The gate and the speech priority

    func testTheGateWaitsForOthersAndForTheInterval() {
        var gate = NarrationGate()
        let start = ContinuousClock.now
        XCTAssertTrue(gate.mayNarrate(at: start, othersBusy: false, interval: 3))
        XCTAssertFalse(gate.mayNarrate(at: start + .seconds(1), othersBusy: false, interval: 3), "once per interval")
        XCTAssertFalse(gate.mayNarrate(at: start + .seconds(4), othersBusy: true, interval: 3), "an answer is playing")
        XCTAssertFalse(gate.mayNarrate(at: start + .seconds(5), othersBusy: false, interval: 3), "a breath after it")
        XCTAssertTrue(gate.mayNarrate(at: start + .seconds(6), othersBusy: false, interval: 3))
        gate.holdOff(until: start + .seconds(6) + .seconds(NarrationGate.afterAlert)) // a door warning
        XCTAssertFalse(gate.mayNarrate(at: start + .seconds(9.5), othersBusy: false, interval: 3))
        XCTAssertTrue(gate.mayNarrate(at: start + .seconds(10.5), othersBusy: false, interval: 3))
    }

    func testNarrationGivesWayToEverythingElse() {
        XCTAssertTrue(SpeechPriority.interrupts(.alert, queued: [.narration]))
        XCTAssertTrue(SpeechPriority.interrupts(.normal, queued: [.narration]))
        XCTAssertFalse(SpeechPriority.interrupts(.narration, queued: [.narration]))
        XCTAssertFalse(SpeechPriority.interrupts(.alert, queued: [.narration, .normal]), "an answer queued is kept")
        XCTAssertFalse(SpeechPriority.interrupts(.alert, queued: []))
        XCTAssertTrue(SpeechPriority.drops(.narration, voiceBusy: true))
        XCTAssertFalse(SpeechPriority.drops(.narration, voiceBusy: false))
        XCTAssertFalse(SpeechPriority.drops(.alert, voiceBusy: true))
    }

    // MARK: - The feature switch

    @MainActor
    func testTheFeatureSwitchIsReadLive() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "narration-tests"))
        defaults.removePersistentDomain(forName: "narration-tests")
        let settings = NarrationSettings(defaults: defaults)
        XCTAssertTrue(settings.enabled, "on until someone switches it off")
        defaults.set(false, forKey: "feature.narration") // the remote switch
        XCTAssertFalse(settings.enabled)
        XCTAssertEqual(NarrationSettings.enabledKey, "feature.narration")
        XCTAssertEqual(PhotoDescriber.enabledKey, "feature.photoDescribe")
    }
}
