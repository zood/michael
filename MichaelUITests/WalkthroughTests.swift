import XCTest

/// WalkthroughTests walks through the app: signing in, onboarding, the map,
/// the info panel, the timed share, Add Friend and Settings. It signs in to
/// the production server with the test account; use tools/ui-tests.sh.
final class WalkthroughTests: XCTestCase {
    @MainActor
    func testWalkthrough() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let username = environment["ZOOD_TEST_USERNAME_1"],
              let password = environment["ZOOD_TEST_PASSWORD"] else {
            throw XCTSkip("run with tools/ui-tests.sh")
        }

        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-reset"]
        app.launch()
        Thread.sleep(forTimeInterval: 1)

        app.buttons["welcome.signIn"].tap()
        Thread.sleep(forTimeInterval: 1.2)

        // Validation messages for empty fields.
        app.buttons["signIn.submit"].tap()
        Thread.sleep(forTimeInterval: 0.5)

        app.textFields["signIn.username"].tap()
        tapKeys(app, username)
        app.secureTextFields["signIn.password"].tap()
        tapKeys(app, password + "x")
        app.buttons["signIn.submit"].tap()
        XCTAssertTrue(app.staticTexts["Incorrect username or password"].waitForExistence(timeout: 20))

        // iOS clears a secure field when editing starts again, so the
        // whole password is typed.
        app.secureTextFields["signIn.password"].tap()
        tapKeys(app, password)
        app.buttons["signIn.submit"].tap()

        let next = app.buttons["onboarding.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 30))
        // iOS offers to save the password after signing in.
        // The prompt ignores taps while it is still appearing.
        let notNow = app.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 3) {
            Thread.sleep(forTimeInterval: 1)
            notNow.tap()
            Thread.sleep(forTimeInterval: 0.5)
        }
        Thread.sleep(forTimeInterval: 0.6)
        // A tap during a page's animation can be lost, so each page is
        // tapped to until its title shows.
        var page = 2
        for title in ["Share location", "Safe and secure", "One more thing!"] {
            let heading = app.staticTexts[title]
            var taps = 0
            while !heading.isHittable && taps < 3 {
                next.tap()
                Thread.sleep(forTimeInterval: 1)
                taps += 1
            }
            XCTAssertTrue(heading.isHittable, "onboarding page \(page)")
            page += 1
        }

        var taps = 0
        while next.exists && taps < 3 {
            next.tap()
            Thread.sleep(forTimeInterval: 1)
            taps += 1
        }
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 4)

        // Select a friend. The info panel slides in and the map flies to
        // the friend.
        let first = app.buttons["friend.screenshotcharacter02"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        first.tap()
        Thread.sleep(forTimeInterval: 4)

        // Selecting another friend updates the panel in place.
        app.buttons["friend.screenshotcharacter05"].tap()
        Thread.sleep(forTimeInterval: 4)

        // Tapping the map away from markers hides the panel.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.3)).tap()
        Thread.sleep(forTimeInterval: 1.5)

        // For the timed share, open the sheet, turn sharing on, add time,
        // close it to the peek strip, select a friend, then turn sharing off.
        // The timed-share button is tapped by coordinate. A tap on the
        // element itself doesn't reach this glass button in the test runner.
        let fab = app.buttons["Timed share"]
        fab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 1)
        let toggle = app.switches["timedShare.toggle"]
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertTrue(switchIsOn(toggle), "timed share didn't start")
        app.buttons["Add time"].tap()
        Thread.sleep(forTimeInterval: 1.2)
        app.buttons["timedShare.close"].tap()
        Thread.sleep(forTimeInterval: 1)
        app.buttons["friend.screenshotcharacter05"].tap()
        Thread.sleep(forTimeInterval: 3)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.3)).tap()
        Thread.sleep(forTimeInterval: 1)
        fab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 1)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 1)
        // A share left running would go on uploading the simulator's
        // location to its link after the test.
        XCTAssertFalse(switchIsOn(toggle), "timed share didn't stop")

        // Add Friend checks the username as it is typed.
        app.buttons["Add friend"].firstMatch.tap()
        let field = app.textFields["Username"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        tapKeys(app, "screenshotcharacter03")
        Thread.sleep(forTimeInterval: 3)
        app.buttons["Cancel"].tap()
        Thread.sleep(forTimeInterval: 1)

        app.buttons["Settings"].tap()
        Thread.sleep(forTimeInterval: 1.5)
        app.buttons["Licenses"].tap()
    }

    /// SwitchIsOn reports whether a switch is on. XCTest gives a switch's
    /// value as 1 or 0. A switch in a closed sheet is gone, which counts as
    /// off.
    @MainActor
    private func switchIsOn(_ element: XCUIElement) -> Bool {
        guard element.exists, let value = element.value else {
            return false
        }
        return "\(value)" == "1"
    }
}
