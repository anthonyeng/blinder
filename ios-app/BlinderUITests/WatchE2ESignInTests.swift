import XCTest

/// Step 1 of the Apple Watch end-to-end test (`scripts/watch-e2e.sh`): sign this phone in, with
/// the email form, against the stand-in server (tests/watch_standin/server.py). The watch
/// tests (BlinderWatchUITests) then need a signed-in phone. Skipped outside that script.
final class WatchE2ESignInTests: XCTestCase {
    @MainActor
    func testSignInAgainstTheStandInServer() throws {
        guard let server = ProcessInfo.processInfo.environment["STANDIN_URL"], !server.isEmpty else {
            throw XCTSkip("Only run by scripts/watch-e2e.sh (STANDIN_URL not set)")
        }
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-language", "en",
                                "-signedOut", "-serverOverride", server]
        app.launch()
        allowSystemPrompts(timeout: 1) // one left over from an earlier run

        let proceed = app.buttons["disclaimer.continue"]
        XCTAssertTrue(proceed.waitForExistence(timeout: 15))
        proceed.tap()

        let email = app.textFields["account.email"]
        XCTAssertTrue(email.waitForExistence(timeout: 10))
        email.tap()
        email.typeText("watch-e2e@blinder.test\n")
        app.secureTextFields["account.password"].typeText("secret123\n")

        // Signed in: the main screen with its Ask button.
        let ask = app.buttons["main.ask"]
        XCTAssertTrue(ask.waitForExistence(timeout: 20), app.debugDescription)

        // Speech recognition can't be granted with `simctl privacy`, and a question from the watch
        // would otherwise raise that prompt on the phone and wait on it. Grant it the way a person
        // does: ask once on the phone and allow.
        ask.tap()
        allowSystemPrompts()
        if ask.waitForExistence(timeout: 2), ask.isHittable { ask.tap() }
    }

    /// Taps "Allow" / "OK" on any system permission alert (SpringBoard), if there is one.
    @MainActor
    private func allowSystemPrompts(timeout: TimeInterval = 5) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<3 {
            let allow = springboard.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "OK"])).firstMatch
            guard allow.waitForExistence(timeout: timeout) else { return }
            allow.tap()
        }
    }
}
