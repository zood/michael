import XCTest

/// WelcomeTests checks the welcome screen's back button, showing the
/// password, and the registration form's password confirmation. They never
/// submit a valid form, so they don't reach the server or create an account.
final class WelcomeTests: XCTestCase {
    /// TestShowingPassword types a password while showing and hiding it.
    /// A hidden UIKit password field clears itself when typing resumes, so
    /// this checks that every keystroke is kept.
    @MainActor
    func testShowingPassword() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-reset"]
        app.launch()
        app.buttons["welcome.signIn"].tap()
        Thread.sleep(forTimeInterval: 1.5)
        app.textFields["signIn.username"].tap()
        tapKeys(app, "someone")
        app.secureTextFields["signIn.password"].tap()
        tapKeys(app, "abc")

        let showPassword = app.buttons["Show password"].firstMatch
        showPassword.tap()
        tapKeys(app, "d")
        showPassword.tap()
        tapKeys(app, "e")
        showPassword.tap()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(app.textFields["signIn.password"].value as? String, "abcde")
    }

    @MainActor
    func testBackButton() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-reset"]
        app.launch()
        let back = app.buttons["welcome.back"]
        let register = app.buttons["welcome.register"]
        let signIn = app.buttons["welcome.signIn"]
        XCTAssertTrue(register.waitForExistence(timeout: 5))
        XCTAssertFalse(back.exists, "back button on the welcome")

        // Sign in and back.
        signIn.tap()
        Thread.sleep(forTimeInterval: 1.5)
        app.textFields["signIn.username"].tap()
        tapKeys(app, "someone")
        back.tap()
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertTrue(register.isHittable, "welcome after leaving sign-in")
        XCTAssertFalse(back.exists, "back button after returning")
        XCTAssertEqual(app.keyboards.count, 0, "keyboard after returning")

        // Register. The username typed for signing in is gone.
        register.tap()
        Thread.sleep(forTimeInterval: 1.5)
        let registerUsername = app.textFields["register.username"]
        XCTAssertNotEqual(registerUsername.value as? String, "someone")
        registerUsername.tap()
        tapKeys(app, "someone")

        // A tap beside the title, outside the fields, puts the keyboard
        // away.
        let title = app.staticTexts["Register"].firstMatch
        title.coordinate(withNormalizedOffset: CGVector(dx: -0.6, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(app.keyboards.count, 0, "keyboard after tapping outside the fields")

        // The back button stays while typing, and returns to the welcome.
        registerUsername.tap()
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertTrue(back.isHittable, "back button while typing")
        back.tap()
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertTrue(signIn.isHittable, "welcome after leaving registration")
        XCTAssertEqual(app.keyboards.count, 0, "keyboard after leaving registration")
    }

    @MainActor
    func testMismatchedPasswords() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-reset"]
        app.launch()
        app.buttons["welcome.register"].tap()
        Thread.sleep(forTimeInterval: 1.5)

        app.textFields["register.username"].tap()
        tapKeys(app, "notanaccount")

        type("first password", into: app.secureTextFields["register.password"], app: app)
        type("second password", into: app.secureTextFields["register.passwordConfirmation"], app: app)
        // The focused field is centered above the keyboard, which leaves
        // the Register button in view.
        XCTAssertTrue(app.buttons["register.submit"].isHittable, "Register button above the keyboard")

        app.buttons["register.submit"].tap()
        XCTAssertTrue(app.staticTexts["The passwords don't match"].waitForExistence(timeout: 2))

        // Changing either password clears the message.
        type("x", into: app.secureTextFields["register.passwordConfirmation"], app: app)
        XCTAssertFalse(app.staticTexts["The passwords don't match"].exists)
    }

    /// Type adds text to a password field. iOS offers a strong password
    /// when a new-password field gets focus, in a panel that covers the
    /// keyboard; the panel is closed first.
    @MainActor
    private func type(_ text: String, into field: XCUIElement, app: XCUIApplication) {
        field.tap()
        Thread.sleep(forTimeInterval: 1)
        let closeOffer = app.buttons["xmark"]
        if closeOffer.exists {
            closeOffer.tap()
            Thread.sleep(forTimeInterval: 1)
        }
        var before = 0
        if let value = field.value as? String, value != field.placeholderValue {
            before = value.count
        }
        tapKeys(app, text)
        // A secure field's value is one dot per character.
        var after = 0
        if let value = field.value as? String {
            after = value.count
        }
        XCTAssertEqual(after, before + text.count, "typing into \(field.identifier) lost characters")
    }
}
