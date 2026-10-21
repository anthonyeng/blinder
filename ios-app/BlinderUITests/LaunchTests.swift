import XCTest

/// Rule 7 at launch: the "helper, not a replacement" notice is the first thing on screen,
/// readable by VoiceOver, with a big Continue button.
final class LaunchTests: XCTestCase {
    @MainActor
    func testDisclaimerIsShownFirstAndAccessible() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-language", "en"]
        app.launch()

        let notice = app.staticTexts["disclaimer.text"]
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertTrue(notice.label.contains("white cane"), "the notice must mention the white cane: \(notice.label)")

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
        XCTAssertTrue(notice.label.contains("canne blanche"), notice.label)
        XCTAssertTrue(app.buttons["Continuer"].exists)
    }
}
