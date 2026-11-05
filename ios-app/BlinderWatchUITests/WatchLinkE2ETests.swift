import XCTest

/// The Apple Watch app against a real (simulated) iPhone running Blinder, end to end:
/// watch UI → WatchConnectivity → phone app → stand-in server → phone app → watch UI.
///
/// Run by `scripts/watch-e2e.sh`, which builds both apps, starts the stand-in server
/// (tests/watch_standin/server.py), signs the phone in (BlinderUITests/WatchE2ESignInTests)
/// and passes the server's address as STANDIN_URL. This runner lives on the watch and can't
/// touch the phone, so it asks the stand-in server to relaunch the phone app with launch
/// arguments and to fire its door-alert hook (Blinder/App/UITestHooks.swift).
///
/// The methods run in name order: the phone must be signed in for 1–5, and 6 signs it out.
final class WatchLinkE2ETests: XCTestCase {
    /// Must match tests/watch_standin/server.py.
    static let answer = "The sign says Pharmacie, open 8 to 20."
    static let didntHear = "I didn't hear a question. Please try again."

    private var server = ""

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard let url = ProcessInfo.processInfo.environment["STANDIN_URL"], !url.isEmpty else {
            throw XCTSkip("Only run by scripts/watch-e2e.sh (STANDIN_URL not set)")
        }
        server = url
    }

    // MARK: - 1. Status

    @MainActor
    func test1_StatusCameraOff() async throws {
        // Signed in, still on the disclaimer: the camera has not started.
        try await launchPhone([])
        let watch = launchWatch()
        waitForText("Camera off", in: watch, timeout: 30)
    }

    @MainActor
    func test2_StatusCameraLive() async throws {
        try await launchPhoneLive()
        let watch = launchWatch()
        waitForText("Camera live", in: watch, timeout: 30)
    }

    // MARK: - 2. Ask by text (the Siri path, WatchMessage.askText)

    @MainActor
    func test3_AskByTextReturnsTheServersAnswer() async throws {
        try await launchPhoneLive()
        try await post("/_test/log/clear")
        let question = "What does the sign say?"
        let watch = launchWatch(["-uiTestAskText", question])
        let answer = watch.descendants(matching: .any)["uitest.siriAnswer"]
        XCTAssertTrue(answer.waitForExistence(timeout: 60), watch.debugDescription)
        XCTAssertEqual(answer.label, Self.answer)
        let log = try await serverLog()
        XCTAssertEqual(log.questions, [question], "the phone must have asked the server exactly the watch's question")
    }

    // MARK: - 3. Ask from the watch button

    @MainActor
    func test4_AskButtonRecordsAndShowsTheAnswer() async throws {
        // The simulator's on-device speech engines never finish a recorded file; the phone would
        // fall through to server STT after their time limits (18 s), this goes straight there.
        try await launchPhone(["-uiTestSkipDisclaimer", "-uiTestFakeCamera", "-uiTestServerSTT"])
        try await post("/_test/log/clear")
        let watch = launchWatch()
        waitForText("Camera live", in: watch, timeout: 30)

        let ask = watch.buttons["Ask Blinder"]
        XCTAssertTrue(ask.waitForExistence(timeout: 10), watch.debugDescription)
        ask.tap()
        allowMicrophoneIfAsked(watch)

        let listening = watch.buttons["Listening. Tap to send."]
        XCTAssertTrue(listening.waitForExistence(timeout: 15), watch.debugDescription)
        sleep(2) // "say" the question (the simulator's microphone)
        listening.tap()

        let result = watch.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", Self.answer, Self.didntHear)
        ).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 60), watch.debugDescription)
        let log = try await serverLog()
        let heard = result.label.contains(Self.answer) ? "the server's answer" : "\"I didn't hear a question\""
        let note = "Watch button: the watch showed \(heard). Server saw questions=\(log.questions), "
            + "stt calls=\(log.stt) (\(log.sttBytes) bytes of audio). Card: \(result.label)"
        print("E2E-RESULT \(note)")
        XCTContext.runActivity(named: note) { _ in }
        if result.label.contains(Self.answer) {
            XCTAssertFalse(log.questions.isEmpty, "an answer from the server means the phone asked it")
        }
        XCTAssertEqual(log.stt, 1, "the watch's recording must have reached the phone and its STT")
        XCTAssertGreaterThan(log.sttBytes.first ?? 0, 0, "the recording must not be empty")
        // Back to the Ask button, ready for the next question.
        XCTAssertTrue(watch.buttons["Ask Blinder"].waitForExistence(timeout: 5))
    }

    // MARK: - Quick questions

    @MainActor
    func test4b_QuickQuestionAsksWithoutRecording() async throws {
        try await launchPhone(["-uiTestSkipDisclaimer", "-uiTestFakeCamera"])
        try await post("/_test/log/clear")
        let watch = launchWatch()
        waitForText("Camera live", in: watch, timeout: 30)

        let quick = watch.buttons["What's in front of me?"]
        if !quick.waitForExistence(timeout: 5) || !quick.isHittable { watch.swipeUp() }
        XCTAssertTrue(quick.waitForExistence(timeout: 10), watch.debugDescription)
        quick.tap()

        let card = watch.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", Self.answer)
        ).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 30), watch.debugDescription)
        let log = try await serverLog()
        XCTAssertEqual(log.questions, ["What's in front of me?"], "the button's own question, asked once")
        XCTAssertEqual(log.stt, 0, "no recording, no speech-to-text")
    }

    // MARK: - 4. Door alert

    @MainActor
    func test5_DoorAlertShowsDoorAhead() async throws {
        try await launchPhoneLive()
        let watch = launchWatch()
        waitForText("Camera live", in: watch, timeout: 30)
        sleep(2) // let both sides see each other as reachable
        try await post("/_test/log/clear")

        try await post("/_test/phone/door")
        let banner = watch.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Door ahead.")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 5), watch.debugDescription)
        // The banner goes away on its own after about 4 s.
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: banner)
        await fulfillment(of: [gone], timeout: 10)
        let log = try await serverLog()
        XCTAssertEqual(log.alerts, 1, "the phone also reports the door to the server (POST /api/alerts)")
    }

    // MARK: - 1 (again). Signed out

    @MainActor
    func test6_StatusSignedOut() async throws {
        try await launchPhone(["-signedOut", "-uiTestSkipDisclaimer"])
        let watch = launchWatch()
        waitForText("Sign in to Blinder on your iPhone.", in: watch, timeout: 30)

        // And the Ask button says so instead of recording.
        let ask = watch.buttons["Ask Blinder"]
        XCTAssertTrue(ask.waitForExistence(timeout: 10))
        ask.tap()
        XCTAssertTrue(watch.buttons["Sign in to Blinder on your iPhone."].waitForExistence(timeout: 5),
                      watch.debugDescription)
    }

    // MARK: - Helpers

    private func launchPhoneLive() async throws {
        try await launchPhone(["-uiTestSkipDisclaimer", "-uiTestFakeCamera"])
    }

    /// Relaunches Blinder on the paired iPhone (through the stand-in server's simctl route).
    private func launchPhone(_ extra: [String]) async throws {
        let args = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-language", "en",
                    "-serverOverride", server] + extra
        try await post("/_test/phone/launch", ["args": args])
    }

    @MainActor
    private func launchWatch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + extra
        app.launch()
        return app
    }

    @MainActor
    private func waitForText(_ text: String, in app: XCUIApplication, timeout: TimeInterval) {
        let element = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "\"\(text)\" not shown:\n\(app.debugDescription)")
    }

    /// The microphone prompt, the first time (scripts/watch-e2e.sh grants it beforehand).
    @MainActor
    private func allowMicrophoneIfAsked(_ app: XCUIApplication) {
        let allow = app.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "OK"])).firstMatch
        if allow.waitForExistence(timeout: 3) { allow.tap() }
    }

    private struct ServerLog: Decodable {
        var questions: [String]
        var stt: Int
        var sttBytes: [Int]
        var alerts: Int

        enum CodingKeys: String, CodingKey {
            case questions, stt, alerts
            case sttBytes = "stt_bytes"
        }
    }

    private func serverLog() async throws -> ServerLog {
        let (data, _) = try await URLSession.shared.data(from: URL(string: server + "/_test/log")!)
        return try JSONDecoder().decode(ServerLog.self, from: data)
    }

    @discardableResult
    private func post(_ path: String, _ body: [String: Any] = [:]) async throws -> Data {
        var request = URLRequest(url: URL(string: server + path)!, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        XCTAssertEqual(status, 200, "\(path): \(String(decoding: data, as: UTF8.self))")
        return data
    }
}
