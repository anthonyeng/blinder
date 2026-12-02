import XCTest
@testable import Blinder

/// The Apple Watch link: the messages both apps share (Shared/WatchMessages.swift), the
/// status the phone reports, and the watch's own sentences (Shared/WatchText.swift).
final class WatchTests: XCTestCase {
    private let id = UUID()

    func testEveryMessageSurvivesTheTripThroughWatchConnectivity() {
        let status = WatchStatus(signedIn: true, camera: .live, phase: .speaking, language: "ar",
                                 doorWarnings: true, updatedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let messages: [WatchMessage] = [
            .askText(id: id, question: "What does the sign say?"),
            .cancel,
            .statusRequest,
            .status(status),
            .answer(id: id, question: "Qu'est-ce qui est écrit ?", text: "Le panneau indique « SORTIE »."),
            .doorAhead,
            .askQuick(id: id, question: "What's in front of me?"),
            .repeatLast,
            .setLanguage("ar"),
            .setDoorWarnings(false),
            .around([WatchItem(id: "person", name: "شخص", position: .ahead, close: true),
                     WatchItem(id: "supermarket", name: "supermarket", position: .around, close: false)]),
            .objectAhead(.car),
            .soundHeard(WatchSoundAlert(kind: "siren", text: "صفارة إنذار.", warning: true)), // native-audio
        ]
        for message in messages {
            XCTAssertEqual(WatchMessage(dictionary: message.dictionary), message)
        }
        XCTAssertNil(WatchMessage(dictionary: ["something": "else"]))
    }

    func testRecordingPacketKeepsTheQuestionIDAndTheAudio() throws {
        let audio = Data((0..<1000).map { UInt8($0 % 251) })
        let packet = try XCTUnwrap(WatchAudioPacket.decode(WatchAudioPacket.encode(id: id, audio: audio)))
        XCTAssertEqual(packet.id, id)
        XCTAssertEqual(packet.audio, audio)
        XCTAssertNil(WatchAudioPacket.decode(Data(repeating: 0, count: 16)), "an id without audio is not a question")
    }

    @MainActor
    func testPhoneStateAsTheWatchSeesIt() {
        func status(_ stream: StreamController.State, _ phase: AskCoordinator.Phase = .idle,
                    signedIn: Bool = true) -> WatchStatus {
            WatchLink.status(signedIn: signedIn, stream: stream, phase: phase, language: .french, doorWarnings: true)
        }
        XCTAssertEqual(status(.running(.liveKit(room: "blinder"))).camera, .live)
        XCTAssertEqual(status(.running(.httpUpload)).camera, .live)
        XCTAssertEqual(status(.starting).camera, .starting)
        XCTAssertEqual(status(.stopped).camera, .off)
        XCTAssertEqual(status(.failed("Server unreachable")).camera, .problem)
        XCTAssertEqual(status(.running(.httpUpload), signedIn: false).camera, .off, "signed out: no camera")

        XCTAssertEqual(status(.stopped, .preparing).phase, .listening)
        XCTAssertEqual(status(.stopped, .listening).phase, .listening)
        XCTAssertEqual(status(.stopped, .thinking).phase, .thinking)
        XCTAssertEqual(status(.stopped, .speaking).phase, .speaking)
        XCTAssertEqual(status(.stopped, .failed("x")).phase, .failed)
        XCTAssertEqual(status(.stopped).language, "fr")
    }

    func testSameStateIgnoresTheTimeStamp() {
        let now = WatchStatus(signedIn: true, camera: .live, phase: .idle, language: "en", doorWarnings: true, updatedAt: Date())
        var later = now
        later.updatedAt = now.updatedAt.addingTimeInterval(10)
        XCTAssertTrue(now.sameState(as: later))
        later.camera = .off
        XCTAssertFalse(now.sameState(as: later))
    }

    func testOldStatusBecomesNoNews() {
        let now = Date()
        let status = WatchStatus(signedIn: true, camera: .live, phase: .idle, language: "en", doorWarnings: true, updatedAt: now)
        XCTAssertEqual(WatchText.status(status, now: now).phrase, .cameraLive)
        XCTAssertEqual(WatchText.status(status, now: now.addingTimeInterval(WatchStatusStore.staleAfter + 1)).phrase, .noNews)
        XCTAssertEqual(WatchText.status(nil, now: now).phrase, .noNews)
        var signedOut = status
        signedOut.signedIn = false
        XCTAssertEqual(WatchText.status(signedOut, now: now).phrase, .signIn)
    }

    /// Rule 1 holds on the wrist too: no watch sentence, in any language, may be filtered.
    func testEveryWatchSentenceExistsAndPassesTheSafeFilter() throws {
        let filter = try TestSupport.safetyFilter()
        for phrase in WatchPhrase.allCases {
            for language in WatchText.languages {
                let text = WatchText.string(phrase, language)
                XCTAssertFalse(text.isEmpty, "\(phrase.rawValue).\(language) is missing")
                XCTAssertFalse(filter.isBlocked(text), "\(phrase.rawValue).\(language) would be blocked: \(text)")
            }
        }
        XCTAssertEqual(WatchText.string(.doorAhead, "de"), "Door ahead.", "unknown languages fall back to English")
    }

    /// The watch repeats two of the phone's fixed sentences: they must stay word for word the same.
    func testWatchSentencesMatchThePhonesFixedPhrases() {
        for language in AppLanguage.allCases {
            XCTAssertEqual(WatchText.string(.doorAhead, language.rawValue), Phrases.bundled.text(.doorAhead, language))
            XCTAssertEqual(WatchText.string(.error, language.rawValue), Phrases.bundled.text(.error, language))
        }
    }

    // MARK: - What's around and wrist alerts

    private func item(_ id: String, _ box: CGRect?, conf: Double = 0.9) -> DetectionPacket.Item {
        DetectionPacket.Item(id: id, conf: conf, box: box, src: box == nil ? .clip : .yolo)
    }

    /// Close (tall) and in the middle of the picture.
    private let ahead = CGRect(x: 0.4, y: 0.3, width: 0.2, height: 0.5)

    func testWristAlertNeedsThreePacketsInARowThenRests() {
        var policy = ObjectAlertPolicy()
        let start = Date()
        XCTAssertEqual(policy.update([item("car", ahead)], at: start), [])
        XCTAssertEqual(policy.update([item("car", ahead)], at: start.addingTimeInterval(0.2)), [])
        XCTAssertEqual(policy.update([item("car", ahead)], at: start.addingTimeInterval(0.4)), [.car])
        XCTAssertEqual(policy.update([item("car", ahead)], at: start.addingTimeInterval(0.6)), [], "cooldown")
        XCTAssertEqual(policy.update([item("car", ahead)], at: start.addingTimeInterval(9)), [.car], "after the cooldown")
    }

    func testWristAlertIgnoresFarSideWeakAndUnlistedThings() {
        var policy = ObjectAlertPolicy()
        let now = Date()
        let far = CGRect(x: 0.45, y: 0.4, width: 0.1, height: 0.1)
        let left = CGRect(x: 0.0, y: 0.3, width: 0.2, height: 0.6)
        for step in 0..<5 {
            let alerts = policy.update([item("person", far), item("bicycle", left), item("pole", ahead, conf: 0.3),
                                        item("cup", ahead), item("door", ahead)], at: now.addingTimeInterval(Double(step)))
            XCTAssertEqual(alerts, [])
        }
    }

    func testAStreakBreaksWhenTheThingIsGone() {
        var policy = ObjectAlertPolicy()
        let now = Date()
        _ = policy.update([item("stairs", ahead)], at: now)
        _ = policy.update([item("stairs", ahead)], at: now)
        _ = policy.update([], at: now)
        XCTAssertEqual(policy.update([item("stairs", ahead)], at: now), [])
    }

    func testAChairOrTableCloseAheadBuzzesTheWrist() {
        var policy = ObjectAlertPolicy()
        let start = Date()
        for step in 0..<2 {
            XCTAssertEqual(policy.update([item("chair", ahead)], at: start.addingTimeInterval(Double(step) * 0.2)), [])
        }
        XCTAssertEqual(policy.update([item("chair", ahead)], at: start.addingTimeInterval(0.4)), [.furniture])
        XCTAssertEqual(WatchObject.matching("dining_table"), .furniture, "Everyday's \"table\"")
        XCTAssertEqual(WatchObject.matching("box"), .obstacle)
        XCTAssertNil(WatchObject.matching("cup"), "small things in the hand never buzz")
    }

    func testEveryWristAlertKindCoversRealVocabularyIDs() {
        let known = Set(Vocabulary.bundled.items.map(\.id))
        for object in WatchObject.allCases {
            XCTAssertTrue(object.vocabularyIDs.isSubset(of: known), "\(object) names an id not in shared/vocabulary.json")
        }
        XCTAssertEqual(WatchObject.matching("taxi"), .car)
        XCTAssertNil(WatchObject.matching("door"), "doors have their own model and alert")
    }

    func testAroundListIsClosestFirstWithPlacesAndNames() throws {
        let packet = DetectionPacket(capturedAt: Date(), language: .french, items: [
            item("supermarket", nil),
            item("person", CGRect(x: 0.7, y: 0.2, width: 0.2, height: 0.3)),
            item("car", ahead),
            item("car", ahead), // the same thing twice: once in the list
        ])
        let items = AroundList.items(packet, language: .french, vocabulary: .bundled, safety: try TestSupport.safetyFilter())
        XCTAssertEqual(items.map(\.id), ["car", "person", "supermarket"])
        XCTAssertEqual(items.map(\.position), [.ahead, .right, .around])
        XCTAssertEqual(items.map(\.close), [true, false, false])
        XCTAssertEqual(items[0].name, "voiture")
        XCTAssertEqual(WatchText.describe(items[0], "fr"), "voiture, devant vous, proche")
    }

    // MARK: - A watch question can't hang the phone

    @MainActor
    func testTimeLimitGivesUpOnWorkThatNeverFinishes() async {
        let started = Date()
        do {
            _ = try await RecordedQuestion.withTimeout(seconds: 0.3) {
                try await withCheckedThrowingContinuation { (_: CheckedContinuation<String, any Error>) in } // never resumes
            }
            XCTFail("should have timed out")
        } catch {
            XCTAssertTrue(error is RecordedQuestion.TimedOut)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    @MainActor
    func testTimeLimitReturnsQuickWork() async throws {
        let text = try await RecordedQuestion.withTimeout(seconds: 5) { "what does the sign say" }
        XCTAssertEqual(text, "what does the sign say")
    }
}
