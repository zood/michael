import XCTest

/// StoreScreenshotTests takes the seven App Store screenshots. They are
/// three onboarding pages, the map with friends, the timed-share sheet, a
/// friend's info panel, and Add Friend. It signs in as screenshotcharacter01,
/// whose friends StoreSceneTests sets up. Run it with
/// tools/store-screenshots.sh.
///
/// The screenshots are taken in an order that needs no tap on the map,
/// because on iPhone Duo's inner display XCTest's taps at a point on the
/// map don't reach the app.
final class StoreScreenshotTests: XCTestCase {
    private var directory = ""
    /// CapturesFromHost is true when the script captures the screen, for
    /// iPhone Duo's inner display, which XCTest's screenshots don't show.
    private var capturesFromHost = false

    @MainActor
    func testStoreScreenshots() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let username = environment["ZOOD_TEST_USERNAME_1"],
              let password = environment["ZOOD_TEST_PASSWORD"],
              let outputDirectory = environment["STORE_SCREENSHOT_DIR"],
              let camera = environment["STORE_CAMERA"] else {
            throw XCTSkip("run with tools/store-screenshots.sh")
        }
        directory = outputDirectory
        capturesFromHost = environment["STORE_CAPTURE"] == "host"

        let app = XCUIApplication()
        app.launchArguments = ["-ui-test-reset", "-ui-test-camera", camera,
                               "-ui-test-shown-name", "screenshotcharacter02=jill"]
        app.launch()
        signIn(app, username: username, password: password)

        // Onboarding.
        let next = app.buttons["onboarding.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 30))
        // iOS offers to save the password after signing in. The prompt
        // ignores taps while it is still appearing.
        let notNow = app.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 3) {
            Thread.sleep(forTimeInterval: 1)
            notNow.tap()
            Thread.sleep(forTimeInterval: 0.5)
        }
        Thread.sleep(forTimeInterval: 1)
        capture("1-add-friends")
        showPage(app, title: "Share location")
        capture("2-share-location")
        showPage(app, title: "Safe and secure")
        capture("3-safe-and-secure")

        var taps = 0
        while next.exists && taps < 4 {
            next.tap()
            Thread.sleep(forTimeInterval: 1)
            taps += 1
        }

        // The map, once the friends' avatars, locations and map tiles have
        // arrived.
        XCTAssertTrue(app.buttons["friend.screenshotcharacter02"].waitForExistence(timeout: 15))
        Thread.sleep(forTimeInterval: 10)
        capture("4-map")

        // The timed-share sheet, with sharing on.
        let fab = app.buttons["Timed share"]
        fab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 1)
        let toggle = app.switches["timedShare.toggle"]
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 2)
        XCTAssertTrue(switchIsOn(toggle), "timed share didn't start")
        capture("6-timed-share")
        // Turning sharing off closes the sheet.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertFalse(switchIsOn(toggle), "timed share didn't stop")

        // A friend's info panel.
        app.buttons["friend.screenshotcharacter02"].tap()
        Thread.sleep(forTimeInterval: 5)
        capture("5-info-panel")

        // Add Friend.
        app.buttons["Add friend"].firstMatch.tap()
        XCTAssertTrue(app.textFields["Username"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1.5)
        capture("7-add-friend")
        app.buttons["Cancel"].tap()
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

    /// ShowPage taps NEXT until the onboarding page with title shows. A tap
    /// during a page's animation can be lost.
    @MainActor
    private func showPage(_ app: XCUIApplication, title: String) {
        let heading = app.staticTexts[title]
        var taps = 0
        while !heading.isHittable && taps < 3 {
            app.buttons["onboarding.next"].tap()
            Thread.sleep(forTimeInterval: 1)
            taps += 1
        }
        XCTAssertTrue(heading.isHittable, "onboarding page \(title)")
        Thread.sleep(forTimeInterval: 0.5)
    }

    /// SwitchIsOn reports whether a switch is on. XCTest gives a switch's
    /// value as 1 or 0.
    @MainActor
    /// SwitchIsOn reports whether a switch is on. A switch in a closed sheet
    /// is gone, which counts as off.
    private func switchIsOn(_ element: XCUIElement) -> Bool {
        guard element.exists, let value = element.value else {
            return false
        }
        return "\(value)" == "1"
    }

    /// Capture saves a screenshot named name.png in the output directory.
    ///
    /// When the script captures the screen, this writes name.request and
    /// waits until the script has written name.png.
    @MainActor
    private func capture(_ name: String) {
        let folder = URL(fileURLWithPath: directory)
        let image = folder.appendingPathComponent(name + ".png")
        if !capturesFromHost {
            do {
                try XCUIScreen.main.screenshot().pngRepresentation.write(to: image)
            } catch {
                XCTFail("unable to save \(name): \(error)")
            }
            return
        }

        let request = folder.appendingPathComponent(name + ".request")
        do {
            try Data().write(to: request)
        } catch {
            XCTFail("unable to request \(name): \(error)")
            return
        }
        var waited = 0.0
        while !FileManager.default.fileExists(atPath: image.path) && waited < 60 {
            Thread.sleep(forTimeInterval: 0.5)
            waited += 0.5
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: image.path), "the script didn't capture \(name)")
    }
}
