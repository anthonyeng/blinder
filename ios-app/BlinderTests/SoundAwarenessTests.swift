import XCTest
@testable import Blinder

/// Sound awareness (Blinder/Sound/): which classifier classes count, when a sound earns an alert,
/// the 10-minute log and the answer to "What did I just hear?" in English, French and Arabic.
final class SoundCatalogTests: XCTestCase {
    func testEveryClassifierIDBelongsToExactlyOneKind() {
        var seen: [String: SoundKind] = [:]
        for kind in SoundKind.allCases {
            XCTAssertFalse(kind.classifierIDs.isEmpty, "\(kind)")
            for id in kind.classifierIDs {
                XCTAssertNil(seen[id], "\(id) is in \(kind) and \(seen[id].map { "\($0)" } ?? "")")
                seen[id] = kind
                XCTAssertEqual(SoundKind.kind(of: id), kind)
                XCTAssertFalse(SoundKind.isSpeechOrMusic(id), "\(id) must not be a speech or music class")
            }
        }
        XCTAssertNil(SoundKind.kind(of: "speech"))
        XCTAssertNil(SoundKind.kind(of: "music"))
    }

    /// The names come from Apple's classifier (`.version1`, 303 classes): a typo would never fire.
    func testEveryClassifierIDIsKnownToApplesClassifier() throws {
        guard let known = SoundListener.knownClassifications().map(Set.init) else {
            throw XCTSkip("SoundAnalysis's classifier is not available here")
        }
        XCTAssertGreaterThan(known.count, 250)
        for kind in SoundKind.allCases {
            for id in kind.classifierIDs {
                XCTAssertTrue(known.contains(id), "\(id) (\(kind)) is not one of the classifier's classes")
            }
        }
        for id in SoundKind.ignoredIdentifiers {
            XCTAssertTrue(known.contains(id), "ignored class \(id) does not exist")
        }
    }

    func testDangerKindsAndRules() {
        XCTAssertEqual(Set(SoundKind.allCases.filter(\.isDanger)),
                       [.siren, .carHorn, .smokeAlarm, .reversing, .glassBreaking, .bicycleBell])
        for kind in SoundKind.allCases {
            let rule = kind.rule
            XCTAssertGreaterThanOrEqual(rule.windows, 2, "\(kind): one window is never enough")
            XCTAssertGreaterThanOrEqual(rule.threshold, 0.5, "\(kind)")
            XCTAssertGreaterThanOrEqual(rule.cooldown, 15, "\(kind)")
        }
    }
}

final class SoundAlertPolicyTests: XCTestCase {
    private func window(_ pairs: [String: Double]) -> SoundWindow {
        SoundWindow(confidences: pairs)
    }

    func testASirenNeedsThreeWindowsInARow() {
        var policy = SoundAlertPolicy()
        let siren = window(["police_siren": 0.8, "speech": 0.9])
        XCTAssertEqual(policy.update(siren, at: 0), [])
        XCTAssertEqual(policy.update(siren, at: 0.75), [])
        let events = policy.update(siren, at: 1.5)
        XCTAssertEqual(events, [SoundEvent(kind: .siren, confidence: 0.8, time: 1.5, confident: true, alert: true)])
    }

    func testAWeakWindowBreaksTheStreak() {
        var policy = SoundAlertPolicy()
        let knock = window(["knock": 0.9])
        _ = policy.update(knock, at: 0)
        // One strong window is not an alert: only a hint for "What did I just hear?".
        XCTAssertEqual(policy.update(window([:]), at: 0.75),
                       [SoundEvent(kind: .knocking, confidence: 0.9, time: 0.75, confident: false, alert: false)])
        XCTAssertEqual(policy.streaks[.knocking], 0)
        XCTAssertEqual(policy.update(knock, at: 1.5), [])
        XCTAssertEqual(policy.update(knock, at: 2.25).map(\.alert), [true])
    }

    func testAStrongSoundTooShortForAnAlertIsAHintOnce() {
        var policy = SoundAlertPolicy()
        let siren = window(["police_siren": 0.9])
        _ = policy.update(siren, at: 0)
        _ = policy.update(siren, at: 0.75)
        // Two of the three windows a siren needs, then it fades to a weak window: one hint, its best confidence.
        XCTAssertEqual(policy.update(window(["police_siren": 0.4]), at: 1.5),
                       [SoundEvent(kind: .siren, confidence: 0.9, time: 1.5, confident: false, alert: false)])
        XCTAssertEqual(policy.update(window([:]), at: 2.25), [], "once per streak")
        // A streak that made its alert leaves no hint when it ends.
        _ = policy.update(siren, at: 3)
        _ = policy.update(siren, at: 3.75)
        XCTAssertEqual(policy.update(siren, at: 4.5).map(\.alert), [true])
        XCTAssertEqual(policy.update(window([:]), at: 5.25), [])
    }

    func testABabyCryingInBurstsNeedsTwoWindows() {
        // Measured on real recordings (tools/native-eval): a cry with breaths in between rarely fills three.
        XCTAssertEqual(SoundKind.babyCrying.rule.windows, 2)
        var policy = SoundAlertPolicy()
        let cry = window(["baby_crying": 0.9])
        XCTAssertEqual(policy.update(cry, at: 0), [])
        XCTAssertEqual(policy.update(cry, at: 0.75).map(\.alert), [true])
    }

    func testCooldownLogsButDoesNotRepeat() {
        var policy = SoundAlertPolicy()
        let horn = window(["car_horn": 0.7])
        _ = policy.update(horn, at: 0)
        XCTAssertEqual(policy.update(horn, at: 0.75).map(\.alert), [true])
        // The horn goes on: still reported (for the log), not told again.
        XCTAssertEqual(policy.update(horn, at: 1.5).map(\.alert), [false])
        _ = policy.update(window([:]), at: 2)
        _ = policy.update(horn, at: 10)
        XCTAssertEqual(policy.update(horn, at: 10.75).map(\.alert), [false], "15 s cooldown")
        _ = policy.update(window([:]), at: 11)
        _ = policy.update(horn, at: 16)
        XCTAssertEqual(policy.update(horn, at: 16.75).map(\.alert), [true])
    }

    func testEachSoundHasItsOwnCooldown() {
        var policy = SoundAlertPolicy()
        let both = window(["dog_bark": 0.9, "door_bell": 0.9])
        _ = policy.update(both, at: 0)
        let events = policy.update(both, at: 0.75)
        XCTAssertEqual(Set(events.filter(\.alert).map(\.kind)), [.dogBarking, .doorbell])
    }

    func testASwitchedOffSoundIsLoggedButNotTold() {
        var policy = SoundAlertPolicy()
        policy.disabled = [.dogBarking]
        let dog = window(["dog_bark": 0.9])
        _ = policy.update(dog, at: 0)
        XCTAssertEqual(policy.update(dog, at: 0.75),
                       [SoundEvent(kind: .dogBarking, confidence: 0.9, time: 0.75, confident: true, alert: false)])
    }

    func testThePhonesOwnSoundIsIgnored() {
        var policy = SoundAlertPolicy()
        let alarm = window(["smoke_detector": 0.9])
        _ = policy.update(alarm, at: 0)
        _ = policy.update(alarm, at: 0.75)
        XCTAssertEqual(policy.update(alarm, at: 1.5, suppressed: true), [])
        XCTAssertEqual(policy.streaks[.smokeAlarm] ?? 0, 0, "a suppressed window resets the streak")
        XCTAssertEqual(policy.update(alarm, at: 2.25), [])
    }

    func testWeakHintsAreLoggedOnceAndNeverTold() {
        var policy = SoundAlertPolicy()
        let faint = window(["baby_crying": 0.4])
        XCTAssertEqual(policy.update(faint, at: 0),
                       [SoundEvent(kind: .babyCrying, confidence: 0.4, time: 0, confident: false, alert: false)])
        XCTAssertEqual(policy.update(faint, at: 0.75), [], "once per streak")
        XCTAssertEqual(policy.update(window(["baby_crying": 0.1]), at: 1.5), [])
        XCTAssertEqual(policy.update(faint, at: 2.25).count, 1, "a new streak is a new hint")
    }

    func testHotPhoneWindowsDoNotOverlapSoFewerAreNeeded() {
        XCTAssertEqual(SoundAlertPolicy.required(.siren, overlapping: true), 3)
        XCTAssertEqual(SoundAlertPolicy.required(.siren, overlapping: false), 2)
        XCTAssertEqual(SoundAlertPolicy.required(.knocking, overlapping: false), 1)
        var policy = SoundAlertPolicy()
        XCTAssertEqual(policy.update(window(["knock": 0.9]), at: 0, overlapping: false).map(\.alert), [true])
    }

    func testSpeechAndMusicAloneAreNothing() {
        var policy = SoundAlertPolicy()
        for time in stride(from: 0.0, to: 5, by: 0.75) {
            XCTAssertEqual(policy.update(window(["speech": 0.99, "music": 0.95, "singing": 0.9]), at: time), [])
        }
    }
}

final class SoundLogTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func event(_ kind: SoundKind, _ confidence: Double = 0.8, confident: Bool = true) -> SoundEvent {
        SoundEvent(kind: kind, confidence: confidence, time: 0, confident: confident, alert: confident)
    }

    func testTheSameSoundGoingOnIsOneEntry() {
        var log = SoundLog()
        log.record(event(.siren, 0.6), at: start)
        log.record(event(.siren, 0.9), at: start.addingTimeInterval(15))
        log.record(event(.siren, 0.7), at: start.addingTimeInterval(30))
        XCTAssertEqual(log.entries.count, 1)
        XCTAssertEqual(log.entries[0].confidence, 0.9)
        XCTAssertEqual(log.entries[0].lastHeard, start.addingTimeInterval(30))
        log.record(event(.siren), at: start.addingTimeInterval(60))
        XCTAssertEqual(log.entries.count, 2, "21+ s later it is a new siren")
    }

    func testOnlyTenMinutesAreKeptNewestFirst() {
        var log = SoundLog()
        log.record(event(.knocking), at: start)
        log.record(event(.dogBarking), at: start.addingTimeInterval(300))
        let later = start.addingTimeInterval(650)
        XCTAssertEqual(log.recent(now: later).map(\.kind), [.dogBarking])
        log.prune(now: later)
        XCTAssertEqual(log.entries.map(\.kind), [.dogBarking])
        log.record(event(.doorbell), at: later)
        XCTAssertEqual(log.recent(now: later).map(\.kind), [.doorbell, .dogBarking])
    }

    func testAHintBecomesConfident() {
        var log = SoundLog()
        log.record(event(.babyCrying, 0.4, confident: false), at: start)
        log.record(event(.babyCrying, 0.8), at: start.addingTimeInterval(2))
        XCTAssertEqual(log.entries.count, 1)
        XCTAssertTrue(log.entries[0].confident)
    }

    func testTheLogHoldsLabelsOnly() {
        // What one entry is made of: a kind, two times, a confidence, a flag. Never audio or words.
        let mirror = Mirror(reflecting: SoundLog.Entry(kind: .siren, firstHeard: start, lastHeard: start,
                                                       confidence: 1, confident: true))
        XCTAssertEqual(mirror.children.compactMap(\.label), ["kind", "firstHeard", "lastHeard", "confidence", "confident"])
    }
}

final class SoundAnswerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000)

    private func entry(_ kind: SoundKind, secondsAgo: Double, confident: Bool = true) -> SoundLog.Entry {
        let date = now.addingTimeInterval(-secondsAgo)
        return SoundLog.Entry(kind: kind, firstHeard: date, lastHeard: date, confidence: 0.8, confident: confident)
    }

    func testNothingHeard() {
        XCTAssertEqual(SoundAnswer.text([], now: now, language: .english), "I didn't hear anything I recognise.")
        XCTAssertEqual(SoundAnswer.text([], now: now, language: .french), "Je n'ai rien entendu que je reconnaisse.")
        XCTAssertEqual(SoundAnswer.text([], now: now, language: .arabic), "لم أسمع شيئًا أعرفه.")
    }

    func testOnlyAHintSaysNotSure() {
        let entries = [entry(.dogBarking, secondsAgo: 130, confident: false)]
        XCTAssertEqual(SoundAnswer.text(entries, now: now, language: .english),
                       "I'm not sure. It may have been a dog barking, about 2 minutes ago.")
        XCTAssertTrue(SoundAnswer.text(entries, now: now, language: .french).hasPrefix("Je ne suis pas certain."))
        XCTAssertTrue(SoundAnswer.text(entries, now: now, language: .arabic).hasPrefix("لست متأكدًا."))
    }

    func testNewestFirstAtMostThreeOncePerKind() {
        let entries = [
            entry(.knocking, secondsAgo: 240), entry(.siren, secondsAgo: 10), entry(.dogBarking, secondsAgo: 60),
            entry(.siren, secondsAgo: 500), entry(.doorbell, secondsAgo: 400), entry(.babyCrying, secondsAgo: 5, confident: false),
        ]
        XCTAssertEqual(SoundAnswer.text(entries, now: now, language: .english),
                       "I heard a siren, just now. Before that, a dog barking, about a minute ago. "
                           + "Before that, someone knocking, about 4 minutes ago.")
        XCTAssertEqual(SoundAnswer.text(Array(entries.prefix(2)), now: now, language: .french),
                       "J'ai entendu une sirène, à l'instant. Avant cela, quelqu'un qui frappe, il y a environ 4 minutes.")
        XCTAssertEqual(SoundAnswer.text([entry(.siren, secondsAgo: 10)], now: now, language: .arabic),
                       "سمعتُ صفارة إنذار، قبل لحظات.")
    }

    func testTimesAgo() {
        XCTAssertEqual(SoundText.ago(10, .english), "just now")
        XCTAssertEqual(SoundText.ago(70, .english), "about a minute ago")
        XCTAssertEqual(SoundText.ago(125, .arabic), "قبل دقيقتين تقريبًا")
        XCTAssertEqual(SoundText.ago(420, .french), "il y a environ 7 minutes")
    }

    /// Hard rule 1: nothing sound awareness says or shows may be blocked by the "safe" filter.
    func testNoSentenceSaysSafe() throws {
        let filter = try TestSupport.safetyFilter()
        for text in SoundText.everyString {
            XCTAssertFalse(text.isEmpty)
            XCTAssertFalse(filter.isBlocked(text), "blocked: \(text)")
        }
    }
}

final class SoundQuestionTests: XCTestCase {
    func testWhatDidIJustHearInThreeLanguages() {
        for question in [
            "What did I just hear?", "what was that sound", "What's that noise?", "Blinder, what did you hear?",
            "Qu'est-ce que je viens d'entendre ?", "C'était quoi ce bruit ?", "Qu'est-ce que j'ai entendu tout à l'heure ?",
            "ماذا سمعت للتو؟", "ما هذا الصوت؟", "شو هالصوت", "ماذا سمعتُ قبل قليل؟",
        ] {
            XCTAssertTrue(SoundQuestion.isAsking(question), question)
        }
    }

    func testOtherQuestionsStillGoToTheServer() {
        for question in [
            "What did I just pass?", "What's in front of me?", "Did you hear what the sign says?", "help me",
            "Qu'est-ce que je viens de passer ?", "Que dit le panneau ?", "ماذا يوجد أمامي؟", "ما الذي مررت به للتو؟",
            "what was that", "",
        ] {
            XCTAssertFalse(SoundQuestion.isAsking(question), question)
        }
    }
}

final class SoundSettingsTests: XCTestCase {
    private func freshDefaults() throws -> UserDefaults {
        let name = "sound-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @MainActor
    func testMainSwitchIsTheFeatureKeyReadLive() throws {
        let defaults = try freshDefaults()
        let settings = SoundSettings(defaults: defaults)
        XCTAssertTrue(settings.enabled, "on by default")
        defaults.set(false, forKey: "feature.soundAlerts") // a remote switch flips it
        XCTAssertFalse(settings.enabled)
        settings.enabled = true
        XCTAssertTrue(defaults.bool(forKey: "feature.soundAlerts"))
    }

    @MainActor
    func testPerSoundSwitchesAreKept() throws {
        let defaults = try freshDefaults()
        let settings = SoundSettings(defaults: defaults)
        XCTAssertTrue(SoundKind.allCases.allSatisfy(settings.isOn), "every sound on at first")
        settings.set(.dogBarking, on: false)
        XCTAssertEqual(SoundSettings(defaults: defaults).off, [.dogBarking])
        settings.set(.dogBarking, on: true)
        XCTAssertEqual(SoundSettings(defaults: defaults).off, [])
    }

    @MainActor
    func testAnswerSaysWhenTheFeatureIsOff() throws {
        let defaults = try freshDefaults()
        let awareness = SoundAwareness(settings: SoundSettings(defaults: defaults))
        let now = Date()
        XCTAssertEqual(awareness.answerWhatDidIHear(now: now), "I didn't hear anything I recognise.")
        awareness.record(SoundEvent(kind: .doorbell, confidence: 0.9, time: 0, confident: true, alert: true), at: now)
        XCTAssertEqual(awareness.answerWhatDidIHear(now: now), "I heard the doorbell, just now.")
        defaults.set(false, forKey: SoundSettings.enabledKey)
        XCTAssertEqual(awareness.answerWhatDidIHear(now: now), SoundText.string(.featureOff, .english))
    }
}

final class MicrophoneSharingTests: XCTestCase {
    @MainActor
    func testAQuestionStopsListeningFirstAndThenFreesTheMicrophone() {
        let saved = MicrophoneSharing.questionWillRecord
        defer { MicrophoneSharing.questionWillRecord = saved }
        var stops = 0
        MicrophoneSharing.questionWillRecord = { stops += 1 }
        let first = NSObject()
        let second = NSObject()
        MicrophoneSharing.captureWillStart(first)
        MicrophoneSharing.captureWillStart(second)
        XCTAssertEqual(stops, 1, "told once, when the first recording starts")
        XCTAssertTrue(MicrophoneSharing.questionIsRecording)
        MicrophoneSharing.captureDidStop(first)
        XCTAssertTrue(MicrophoneSharing.questionIsRecording)
        MicrophoneSharing.captureDidStop(second)
        XCTAssertFalse(MicrophoneSharing.questionIsRecording)
    }

    @MainActor
    func testAForgottenCaptureDoesNotBlockListeningForever() {
        let capture = NSObject()
        MicrophoneSharing.captureWillStart(capture)
        MicrophoneSharing.forgetStale(now: Date().addingTimeInterval(91))
        XCTAssertFalse(MicrophoneSharing.questionIsRecording)
    }
}
