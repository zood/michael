import XCTest

/// TapKeys types text on the on-screen keyboard, once it's up. A character
/// that isn't on the keyboard's current plane is looked for on the next
/// one, which the "more" key switches to.
///
/// The UI tests type this way rather than with typeText, which hides the
/// simulator's on-screen keyboard until the next touch, and in later tests
/// too. That touch brings it back and moves the form, and a tap on a moving
/// form is lost.
@MainActor
func tapKeys(_ app: XCUIApplication, _ text: String) {
    XCTAssertTrue(app.keys["more"].waitForExistence(timeout: 3), "no keyboard to type on")
    Thread.sleep(forTimeInterval: 0.8)
    for character in text {
        var key = String(character)
        if key == " " {
            key = "space"
        }
        var switches = 0
        while !app.keys[key].exists && switches < 2 {
            app.keys["more"].tap()
            switches += 1
        }
        app.keys[key].tap()
    }
}
