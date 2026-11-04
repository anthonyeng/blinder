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
}
