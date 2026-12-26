import XCTest
@testable import Michael

/// A StorePlace is where a friend appears in the App Store screenshots,
/// and the avatar they have there.
struct StorePlace {
    var username: String
    var avatarFile: String
    var latitude: Double
    var longitude: Double
}

/// StoreSceneTests sets up the friends that the App Store screenshots show.
/// It makes screenshotcharacter02 to 07, each with an avatar and a location
/// in Thousand Oaks, the only friends of screenshotcharacter01. It is the
/// only test that writes to 06 and 07.
///
/// Friends' avatars reach screenshotcharacter01 as messages, which the
/// first sign-in consumes, so tools/store-screenshots.sh runs this before
/// each set of screenshots. It also makes the locations recent.
///
/// It runs only with tools/integration-test.sh --store-scene, which crops
/// the avatars out of ../art/avatars.jpg.
@MainActor
final class StoreSceneTests: XCTestCase {
    /// Places lists each friend's avatar and location. The locations are
    /// also in tools/refresh-store-scene/main.go.
    private let places = [
        StorePlace(username: "screenshotcharacter02", avatarFile: "02.jpg", latitude: 34.173067, longitude: -118.847932),
        StorePlace(username: "screenshotcharacter03", avatarFile: "03.jpg", latitude: 34.163438, longitude: -118.824188),
        StorePlace(username: "screenshotcharacter04", avatarFile: "04.jpg", latitude: 34.151675, longitude: -118.825544),
        StorePlace(username: "screenshotcharacter05", avatarFile: "05.jpg", latitude: 34.157673, longitude: -118.828853),
        StorePlace(username: "screenshotcharacter06", avatarFile: "06.jpg", latitude: 34.187691, longitude: -118.873862),
        StorePlace(username: "screenshotcharacter07", avatarFile: "07.jpg", latitude: 34.197719, longitude: -118.868074),
    ]

    func testStoreScene() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["ZOOD_TEST_ALLOW_WRITES"] == "1",
              let password = environment["ZOOD_TEST_PASSWORD"],
              let avatarDirectory = environment["ZOOD_TEST_STORE_AVATARS"] else {
            throw XCTSkip("run with tools/integration-test.sh --store-scene")
        }
        try Sodium.initialize()

        // screenshotcharacter01's friends are exactly the six above.
        let viewer = try await TestUser.logIn(username: "screenshotcharacter01", password: password)
        for friend in try viewer.database.friends() {
            var inScene = false
            for place in places {
                if friend.user.username == place.username {
                    inScene = true
                }
            }
            if !inScene {
                try viewer.friendships.removeFriend(friend)
            }
        }
        await viewer.taskSender.sendPendingTasks()
        XCTAssertEqual(try viewer.database.taskCount(), 0, "01's messages weren't all sent")
        try await viewer.backups.uploadNow()

        for place in places {
            let friend = try await TestUser.logIn(username: place.username, password: password)
            XCTAssertNotNil(try friend.friend(named: "screenshotcharacter01").sendingBoxID,
                            "\(place.username) doesn't share with 01")

            let avatarURL = URL(fileURLWithPath: avatarDirectory).appendingPathComponent(place.avatarFile)
            let jpeg = try Data(contentsOf: avatarURL)
            XCTAssertTrue(try friend.avatars.setMyAvatar(jpeg), "\(place.avatarFile) isn't an image")
            await friend.taskSender.sendPendingTasks()
            XCTAssertEqual(try friend.database.taskCount(), 0, "\(place.username)'s avatar wasn't sent")

            let fix = LocationFix(latitude: place.latitude, longitude: place.longitude,
                                  timeMillis: currentTimeMillis(), accuracy: 10, speed: nil, bearing: nil)
            let uploaded = await friend.uploader.upload(fix, battery: BatteryState(level: 100, isCharging: false))
            XCTAssertTrue(uploaded, "\(place.username)'s location wasn't uploaded")

            // The backup keeps the avatar for the account's next sign-in.
            try await friend.backups.uploadNow()
        }
    }
}
