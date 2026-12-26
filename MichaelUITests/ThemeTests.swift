import XCTest

/// ThemeTests checks that the theme chosen in Settings takes effect each
/// time it changes, including after Settings is closed and opened again.
/// It signs in to the production server with the test account. Run it with
/// tools/ui-tests.sh, which sets the simulator to the dark appearance with
/// the "dark" argument.
final class ThemeTests: XCTestCase {
    @MainActor
    func testThemeChanges() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let username = environment["ZOOD_TEST_USERNAME_1"],
              let password = environment["ZOOD_TEST_PASSWORD"] else {
            throw XCTSkip("run with tools/ui-tests.sh")
        }

        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-reset"]
        app.launch()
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
        // A tap during a page's animation can be lost, so it taps until the
        // map appears.
        var taps = 0
        while next.exists && taps < 8 {
            next.tap()
            Thread.sleep(forTimeInterval: 1)
            taps += 1
        }
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2)

        openSettings(app)
        let systemIsDark = settingsAreDark()

        choose("Light", in: app)
        XCTAssertFalse(settingsAreDark(), "Light, first time")
        closeSettings(app)
        app.swipeLeft()

        openSettings(app)
        XCTAssertFalse(settingsAreDark(), "Light, reopened")
        choose("Dark", in: app)
        XCTAssertTrue(settingsAreDark(), "Dark after Light")
        choose("Light", in: app)
        XCTAssertFalse(settingsAreDark(), "Light after Dark")
        choose("System default", in: app)
        XCTAssertEqual(settingsAreDark(), systemIsDark, "System default after Light")
        closeSettings(app)

        openSettings(app)
        XCTAssertEqual(settingsAreDark(), systemIsDark, "System default, reopened")
        choose("Dark", in: app)
        closeSettings(app)
        openSettings(app)
        XCTAssertTrue(settingsAreDark(), "Dark, reopened")
        choose("System default", in: app)
        XCTAssertEqual(settingsAreDark(), systemIsDark, "System default after Dark")

        // The theme that differs from the system's is applied at launch.
        var opposite = "Dark"
        if systemIsDark {
            opposite = "Light"
        }
        choose(opposite, in: app)
        closeSettings(app)
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2)
        openSettings(app)
        XCTAssertEqual(settingsAreDark(), !systemIsDark, "\(opposite) after relaunch")
        choose("System default", in: app)
        XCTAssertEqual(settingsAreDark(), systemIsDark, "System default after relaunch")
        closeSettings(app)
    }

    @MainActor
    private func openSettings(_ app: XCUIApplication) {
        app.buttons["Settings"].tap()
        Thread.sleep(forTimeInterval: 1.5)
    }

    @MainActor
    private func closeSettings(_ app: XCUIApplication) {
        app.buttons["Done"].tap()
        Thread.sleep(forTimeInterval: 1)
    }

    @MainActor
    private func choose(_ theme: String, in app: XCUIApplication) {
        app.buttons["settings.theme"].tap()
        let option = app.buttons[theme]
        XCTAssertTrue(option.waitForExistence(timeout: 5), "no \(theme) option")
        option.tap()
        Thread.sleep(forTimeInterval: 1)
    }

    /// SettingsAreDark reports whether the background beside the settings
    /// list, on the left edge halfway down, is dark.
    @MainActor
    private func settingsAreDark() -> Bool {
        let image = XCUIScreen.main.screenshot().image
        guard let cgImage = image.cgImage else {
            XCTFail("screenshot has no bitmap")
            return false
        }
        let x = cgImage.width / 30
        let y = cgImage.height / 2
        guard let pixel = cgImage.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else {
            XCTFail("unable to crop the screenshot")
            return false
        }
        var rgba: [UInt8] = [0, 0, 0, 0]
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: space, bitmapInfo: info) else {
            XCTFail("unable to make a bitmap context")
            return false
        }
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let brightness = (Int(rgba[0]) + Int(rgba[1]) + Int(rgba[2])) / 3
        return brightness < 128
    }
}
