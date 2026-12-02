import XCTest

/// Rule 7 at launch: the "it can make mistakes, press Continue" notice is the first thing on screen,
/// readable by VoiceOver, with a big Continue button. A signed-out phone signs in next.
final class LaunchTests: XCTestCase {
    @MainActor
    func testDisclaimerIsShownFirstAndAccessible() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-language", "en"]
        app.launch()

        let notice = app.staticTexts["disclaimer.text"]
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertTrue(notice.label.contains("Press Continue to start"), "the notice must say how to start: \(notice.label)")

        let button = app.buttons["disclaimer.continue"]
        XCTAssertTrue(button.exists)
        XCTAssertTrue(button.isHittable)
        XCTAssertGreaterThanOrEqual(button.frame.height, 60, "touch target must be at least 60 pt tall")
    }

    @MainActor
    func testDisclaimerFollowsTheChosenLanguage() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-language", "fr"]
        app.launch()
        let notice = app.staticTexts["disclaimer.text"]
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertTrue(notice.label.contains("Appuyez sur Continuer"), notice.label)
        XCTAssertTrue(app.buttons["Continuer"].exists)
    }

    /// After the notice, a signed-out phone gets Sign in with Apple and the email form — no QR code.
    @MainActor
    func testSigningInComesAfterTheNotice() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-language", "en", "-signedOut"]
        app.launch()

        let proceed = app.buttons["disclaimer.continue"]
        XCTAssertTrue(proceed.waitForExistence(timeout: 10))
        proceed.tap()

        let apple = app.buttons.matching(NSPredicate(format: "identifier == 'account.apple' OR label CONTAINS[c] 'Apple'")).firstMatch
        XCTAssertTrue(apple.waitForExistence(timeout: 10), "Sign in with Apple must be offered")
        XCTAssertGreaterThanOrEqual(apple.frame.height, 44)

        let email = app.textFields["account.email"]
        XCTAssertTrue(email.exists)
        XCTAssertTrue(app.secureTextFields["account.password"].exists)
        let submit = app.buttons["account.submit"]
        XCTAssertTrue(submit.isHittable)
        XCTAssertGreaterThanOrEqual(submit.frame.height, 60, "touch target must be at least 60 pt tall")

        // A mistake is caught on the phone, before anything is sent. The keyboard's "next" goes
        // from the email to the password, and its "go" submits (the button is under the keyboard).
        email.tap()
        email.typeText("not-an-email\n")
        app.secureTextFields["account.password"].typeText("secret12\n")
        let message = app.descendants(matching: .any).matching(identifier: "account.message").firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(message.label, "Enter a valid email address.")

        // "Create an account" adds the optional name field.
        app.buttons["account.switch"].tap()
        XCTAssertTrue(app.textFields["account.name"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["account.submit"].label.contains("Create account"), app.buttons["account.submit"].label)
    }
}
