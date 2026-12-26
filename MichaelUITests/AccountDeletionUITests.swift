import XCTest

/// AccountDeletionUITests deletes a production test account through the
/// app. It signs in, adds screenshotcharacter08 as a friend so there is
/// sharing to revoke, deletes the account in Settings, and checks that the
/// account can't be signed in to afterwards.
///
/// It runs only when ZOOD_TEST_DELETE_USERNAME names the account, which must be
/// screenshotcharacter09 or later, an account registered for this test.
/// Register it first with tools/integration-test.sh --register NAME.
final class AccountDeletionUITests: XCTestCase {
    @MainActor
    func testDeleteAccount() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let username = environment["ZOOD_TEST_DELETE_USERNAME"],
              let password = environment["ZOOD_TEST_PASSWORD"] else {
            throw XCTSkip("set ZOOD_TEST_DELETE_USERNAME to an account registered for this test")
        }
        // Never one of the screenshot accounts, 01 to 08.
        let prefix = "screenshotcharacter"
        guard username.hasPrefix(prefix), let number = Int(username.dropFirst(prefix.count)), number >= 9 else {
            XCTFail("\(username) isn't screenshotcharacter09 or later")
            return
        }

        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-reset"]
        app.launch()
        signIn(app, username: username, password: password)

        // Onboarding.
        let next = app.buttons["onboarding.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 30), "sign-in failed")
        let notNow = app.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 3) {
            Thread.sleep(forTimeInterval: 1)
            notNow.tap()
            Thread.sleep(forTimeInterval: 0.5)
        }
        var taps = 0
        while next.exists && taps < 8 {
            next.tap()
            Thread.sleep(forTimeInterval: 1)
            taps += 1
        }

        // Share with screenshotcharacter08, so there's a revocation to send.
        app.buttons["Add friend"].firstMatch.tap()
        let field = app.textFields["Username"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        tapKeys(app, "screenshotcharacter08")
        let submit = app.buttons["addFriend.submit"]
        let enabled = NSPredicate(format: "isEnabled == true")
        expectation(for: enabled, evaluatedWith: submit)
        waitForExpectations(timeout: 10)
        submit.tap()
        XCTAssertTrue(app.buttons["friend.screenshotcharacter08"].waitForExistence(timeout: 10), "08 wasn't added")
        Thread.sleep(forTimeInterval: 2)

        // Delete the account.
        app.buttons["Settings"].tap()
        let deleteRow = app.buttons["Delete account"].firstMatch
        XCTAssertTrue(deleteRow.waitForExistence(timeout: 5))
        deleteRow.tap()
        Thread.sleep(forTimeInterval: 1)
        // The confirmation's button is the last "Delete account" on screen.
        let deleteButtons = app.buttons.matching(identifier: "Delete account")
        XCTAssertGreaterThan(deleteButtons.count, 1, "no confirmation")
        deleteButtons.element(boundBy: deleteButtons.count - 1).tap()

        // The welcome screen confirms it.
        XCTAssertTrue(app.staticTexts["Your account has been deleted."].waitForExistence(timeout: 120))

        // The account is gone.
        signIn(app, username: username, password: password)
        XCTAssertTrue(app.staticTexts["Unknown username"].waitForExistence(timeout: 30), "the account can still be signed in to")
    }

    @MainActor
    private func signIn(_ app: XCUIApplication, username: String, password: String) {
        app.buttons["welcome.signIn"].tap()
        Thread.sleep(forTimeInterval: 1.2)
        // Each field waits for the form to finish moving up with the
        // keyboard, or the first keystrokes are lost.
        app.textFields["signIn.username"].tap()
        Thread.sleep(forTimeInterval: 0.8)
        tapKeys(app, username)
        app.secureTextFields["signIn.password"].tap()
        Thread.sleep(forTimeInterval: 0.8)
        tapKeys(app, password)
        app.buttons["signIn.submit"].tap()
    }
}
