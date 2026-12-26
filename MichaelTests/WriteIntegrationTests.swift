import XCTest
@testable import Michael

/// A TestUser is a signed-in production test account with its own database
/// and services, as one device would have.
@MainActor
final class TestUser {
    let database: Database
    let accountStore: AccountStore
    let avatarStore: AvatarStore
    let preferences: Preferences
    let taskSender: TaskSender
    let backups: BackupScheduler
    let processor: MessageProcessor
    let friendships: FriendshipManager
    let avatars: AvatarManager
    let uploader: LocationUploader
    let socket = SocketClient()
    let account: Account
    var events: [MessageEvent] = []

    private init(database: Database, accountStore: AccountStore, avatarStore: AvatarStore, account: Account) throws {
        self.database = database
        self.accountStore = accountStore
        self.avatarStore = avatarStore
        self.account = account
        let suite = "test-user-" + account.username
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        preferences = Preferences(defaults: defaults)
        taskSender = TaskSender(database: database, accountStore: accountStore)
        taskSender.sendsAutomatically = false
        backups = BackupScheduler(database: database, accountStore: accountStore, avatarStore: avatarStore, preferences: preferences)
        backups.delay = .seconds(3600)
        processor = MessageProcessor(database: database, accountStore: accountStore, taskSender: taskSender,
                                     avatarStore: avatarStore, backupScheduler: backups, preferences: preferences)
        avatars = AvatarManager(database: database, accountStore: accountStore, taskSender: taskSender, avatarStore: avatarStore, backupScheduler: backups)
        friendships = FriendshipManager(database: database, accountStore: accountStore, taskSender: taskSender, avatarManager: avatars, backupScheduler: backups)
        uploader = LocationUploader(database: database, accountStore: accountStore, preferences: preferences)
        processor.onEvent = { [weak self] event in
            self?.events.append(event)
        }
        socket.onFrame = { [weak self] frame in
            self?.handle(frame)
        }
    }

    /// LogIn signs in to username, restoring its backup and avatar.
    static func logIn(username: String, password: String) async throws -> TestUser {
        let database = try Database(path: ":memory:")
        let accountStore = temporaryAccountStore()
        let avatarDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: avatarDirectory, withIntermediateDirectories: true)
        let avatarStore = AvatarStore(directory: avatarDirectory)

        let result = try await AuthenticationManager(database: database, accountStore: accountStore).logIn(username: username, password: password)
        if let avatar = result.avatar {
            // Keep the avatar so a backup uploaded by the test still has it.
            _ = try avatarStore.saveMine(avatar)
        }
        return try TestUser(database: database, accountStore: accountStore, avatarStore: avatarStore, account: result.account)
    }

    var packages: [(boxID: Data, package: Data)] = []

    private func handle(_ frame: SocketFrame) {
        switch frame {
        case .package(let boxID, let package):
            packages.append((boxID, package))
            _ = processor.processPackage(boxID: boxID, package: package)
        case .pushedMessage(let message):
            Task {
                _ = await processor.processPushedMessage(message)
                await taskSender.sendPendingTasks()
            }
        }
    }

    func friend(named username: String) throws -> FriendRecord {
        guard let user = try database.user(username: username), let friend = try database.friend(user: user) else {
            throw XCTSkip("\(account.username) isn't friends with \(username)")
        }
        return friend
    }
}

/// WriteIntegrationTests change production test accounts. They send
/// messages, change sharing, upload locations and backups, and can
/// register an account. They may write to screenshotcharacter01 through
/// 05, and register screenshotcharacter08 and up.
///
/// They run only with tools/integration-test.sh --writes. Each test puts
/// the accounts back as they were. Sharing ends turned on, and an uploaded
/// location keeps the coordinates the friend already had.
///
/// An Android device signed in to one of these accounts can process and
/// delete a message before the test does, which makes the test fail.
@MainActor
final class WriteIntegrationTests: XCTestCase {
    private var password = ""

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["ZOOD_TEST_ALLOW_WRITES"] == "1", let secret = environment["ZOOD_TEST_PASSWORD"] else {
            throw XCTSkip("run with tools/integration-test.sh --writes")
        }
        password = secret
        try Sodium.initialize()
    }

    /// WaitUntil polls condition every 100 ms for up to seconds.
    private func waitUntil(seconds: Double, _ condition: () throws -> Bool) async throws -> Bool {
        var waited = 0.0
        while waited < seconds {
            if try condition() {
                return true
            }
            try await Task.sleep(for: .milliseconds(100))
            waited += 0.1
        }
        return try condition()
    }

    func testStopAndStartSharing() async throws {
        let sharer = try await TestUser.logIn(username: "screenshotcharacter03", password: password)
        let viewer = try await TestUser.logIn(username: "screenshotcharacter01", password: password)
        let viewerAsFriend = try sharer.friend(named: "screenshotcharacter01")
        XCTAssertNotNil(viewerAsFriend.sendingBoxID, "03 should share with 01 before the test")

        try sharer.friendships.stopSharing(with: viewerAsFriend.user)
        await sharer.taskSender.sendPendingTasks()
        XCTAssertEqual(try sharer.database.taskCount(), 0)
        await viewer.processor.retrieveAndProcessMessages()
        await viewer.taskSender.sendPendingTasks()
        XCTAssertNil(try viewer.friend(named: "screenshotcharacter03").receivingBoxID, "the revocation reached 01")

        try sharer.friendships.startSharing(with: viewerAsFriend.user)
        await sharer.taskSender.sendPendingTasks()
        await viewer.processor.retrieveAndProcessMessages()
        await viewer.taskSender.sendPendingTasks()
        let newBox = try XCTUnwrap(sharer.friend(named: "screenshotcharacter01").sendingBoxID)
        XCTAssertEqual(try viewer.friend(named: "screenshotcharacter03").receivingBoxID, newBox, "the new grant reached 01")
        XCTAssertTrue(viewer.events.contains(MessageEvent.friendsChanged))

        // Both accounts' backups must have the new box, or a later login
        // would restore the old one.
        try await sharer.backups.uploadNow()
        try await viewer.backups.uploadNow()
    }

    func testLocationRequestAndReplyOverSocket() async throws {
        let responder = try await TestUser.logIn(username: "screenshotcharacter03", password: password)
        let requester = try await TestUser.logIn(username: "screenshotcharacter01", password: password)
        let responderAsFriend = try requester.friend(named: "screenshotcharacter03")

        responder.socket.connect(accessToken: responder.account.accessToken, boxIDs: [])
        requester.socket.connect(accessToken: requester.account.accessToken, boxIDs: [])
        defer {
            responder.socket.disconnect()
            requester.socket.disconnect()
        }
        try await Task.sleep(for: .seconds(1))

        // The responder has no location update handler, so it answers "finished".
        try requester.taskSender.encryptAndEnqueue(UserComm.locationUpdateRequest(), to: responderAsFriend.user, account: requester.account, urgent: true, isTransient: true)
        await requester.taskSender.sendPendingTasks()

        let expected = MessageEvent.locationUpdateRequestAnswered(friendID: responderAsFriend.id, action: .finished)
        let answered = try await waitUntil(seconds: 10) {
            return requester.events.contains(expected)
        }
        XCTAssertTrue(answered, "events: \(requester.events)")
    }

    func testLocationUploadReachesFriend() async throws {
        let sharer = try await TestUser.logIn(username: "screenshotcharacter03", password: password)
        let viewer = try await TestUser.logIn(username: "screenshotcharacter01", password: password)
        let sharerAsFriend = try viewer.friend(named: "screenshotcharacter03")
        let boxID = try XCTUnwrap(sharerAsFriend.receivingBoxID)

        viewer.socket.connect(accessToken: viewer.account.accessToken, boxIDs: [boxID])
        defer {
            viewer.socket.disconnect()
        }
        // Watching sends the box's current package, the location 01 sees now.
        let gotCurrent = try await waitUntil(seconds: 8) {
            return try viewer.database.friendLocation(friendID: sharerAsFriend.id) != nil
        }
        XCTAssertTrue(gotCurrent)
        let current = try XCTUnwrap(viewer.database.friendLocation(friendID: sharerAsFriend.id))

        // Upload the same place with a new time, so the screenshot scene
        // stays as it was.
        let now = currentTimeMillis()
        let fix = LocationFix(latitude: current.latitude, longitude: current.longitude, timeMillis: now,
                              accuracy: current.accuracy, speed: nil, bearing: current.bearing)
        let battery = BatteryState(level: current.batteryLevel ?? 100, isCharging: current.batteryCharging ?? false)
        let uploaded = await sharer.uploader.upload(fix, battery: battery)
        XCTAssertTrue(uploaded)

        let gotNew = try await waitUntil(seconds: 8) {
            return try viewer.database.friendLocation(friendID: sharerAsFriend.id)?.time == now
        }
        XCTAssertTrue(gotNew, "01 received the uploaded location")
    }

    func testBackupRoundTrip() async throws {
        let first = try await TestUser.logIn(username: "screenshotcharacter05", password: password)
        let friendsBefore = try first.database.friends()
        let avatarBefore = first.avatarStore.loadMine()
        try await first.backups.uploadNow()

        let second = try await TestUser.logIn(username: "screenshotcharacter05", password: password)
        let friendsAfter = try second.database.friends()
        XCTAssertEqual(friendsAfter.count, friendsBefore.count)
        for i in 0..<friendsBefore.count {
            XCTAssertEqual(friendsAfter[i].user.username, friendsBefore[i].user.username)
            XCTAssertEqual(friendsAfter[i].sendingBoxID, friendsBefore[i].sendingBoxID)
            XCTAssertEqual(friendsAfter[i].receivingBoxID, friendsBefore[i].receivingBoxID)
        }
        XCTAssertEqual(second.avatarStore.loadMine(), avatarBefore)
    }

    /// TestRequestLocationFromDevice asks the account signed in on a real
    /// device (ZOOD_TEST_DEVICE_USERNAME) for a fresh location, and checks
    /// that the device answers "starting", then "finished", and that a new
    /// location arrives in its drop box. The device's app must be open, so
    /// its websocket is connected.
    func testRequestLocationFromDevice() async throws {
        guard let deviceUsername = ProcessInfo.processInfo.environment["ZOOD_TEST_DEVICE_USERNAME"], !deviceUsername.isEmpty else {
            throw XCTSkip("set ZOOD_TEST_DEVICE_USERNAME to the account signed in on the device")
        }
        let requester = try await TestUser.logIn(username: "screenshotcharacter01", password: password)
        let device = try requester.friend(named: deviceUsername)
        let boxID = try XCTUnwrap(device.receivingBoxID)
        requester.socket.connect(accessToken: requester.account.accessToken, boxIDs: [boxID])
        defer {
            requester.socket.disconnect()
        }
        try await Task.sleep(for: .seconds(2))
        let before = try requester.database.friendLocation(friendID: device.id)
        let requestTime = currentTimeMillis()

        try requester.taskSender.encryptAndEnqueue(UserComm.locationUpdateRequest(), to: device.user, account: requester.account, urgent: true, isTransient: true)
        await requester.taskSender.sendPendingTasks()

        // Any answer shows the request reached the device. When the device's
        // app is in the background and sent a location less than 2 minutes
        // ago, the answer is too_soon, and nothing more follows.
        let tooSoon = MessageEvent.locationUpdateRequestAnswered(friendID: device.id, action: .tooSoon)
        let starting = MessageEvent.locationUpdateRequestAnswered(friendID: device.id, action: .starting)
        let answered = try await waitUntil(seconds: 30) {
            return requester.events.contains(starting) || requester.events.contains(tooSoon)
        }
        XCTAssertTrue(answered, "no answer from the device; events: \(requester.events)")
        if !answered {
            return
        }
        if requester.events.contains(tooSoon) {
            print("device answered too_soon: it sent a location less than 2 minutes ago")
            return
        }
        print("device answered starting after \((currentTimeMillis() - requestTime) / 1000) s")
        let finished = try await waitUntil(seconds: 45) {
            return requester.events.contains(MessageEvent.locationUpdateRequestAnswered(friendID: device.id, action: .finished))
        }
        XCTAssertTrue(finished, "events: \(requester.events)")
        let after = try XCTUnwrap(requester.database.friendLocation(friendID: device.id))
        print("device location before: \(before?.time ?? 0), after: \(after.time), requested at \(requestTime), accuracy \(after.accuracy ?? -1) m")
        XCTAssertGreaterThan(after.time, requestTime - 30_000, "a fresh fix arrived")
    }

    /// TestRegistration creates the account named by ZOOD_TEST_REGISTER_USERNAME.
    /// Run it once per new account; a second run fails with
    /// usernameNotAvailable.
    func testRegistration() async throws {
        guard let username = ProcessInfo.processInfo.environment["ZOOD_TEST_REGISTER_USERNAME"], !username.isEmpty else {
            throw XCTSkip("set ZOOD_TEST_REGISTER_USERNAME (screenshotcharacter08 or later) to register an account")
        }
        let database = try Database(path: ":memory:")
        let manager = AuthenticationManager(database: database, accountStore: temporaryAccountStore())
        let result = try await manager.register(username: username, password: password, email: nil)
        XCTAssertEqual(result.account.username, username)
        XCTAssertEqual(try database.friends().count, 0)

        // A second login, as from another device, works with the new account.
        let again = try await AuthenticationManager(database: try Database(path: ":memory:"), accountStore: temporaryAccountStore()).logIn(username: username, password: password)
        XCTAssertEqual(again.account.userID, result.account.userID)
        XCTAssertEqual(again.account.publicKey, result.account.publicKey)
    }
}
