import XCTest
@testable import Michael

/// Offline tests of FriendshipManager, AvatarManager and LocationUploader.
@MainActor
final class SharingTests: XCTestCase {
    private var database: Database!
    private var accountStore: AccountStore!
    private var avatarStore: AvatarStore!
    private var taskSender: TaskSender!
    private var friendships: FriendshipManager!
    private var avatars: AvatarManager!
    private var preferences: Preferences!
    private var me: Account!
    private let server = StubServer.serverConfig()

    private let alice = Sodium.generateKeyPair()
    private let bob = Sodium.generateKeyPair()

    override func setUp() async throws {
        try Sodium.initialize()
        StubServer.reset()
        database = try Database(path: ":memory:")

        let keys = Sodium.generateKeyPair()
        me = Account(userID: Data(repeating: 0x01, count: 16), username: "myself", accessToken: "test-token",
                     publicKey: keys.publicKey, secretKey: keys.secretKey,
                     passwordSalt: Data(count: 16), symmetricKey: Sodium.randomBytes(count: 32))
        accountStore = temporaryAccountStore()
        try accountStore.save(me)

        let avatarDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: avatarDirectory, withIntermediateDirectories: true)
        avatarStore = AvatarStore(directory: avatarDirectory)

        taskSender = TaskSender(database: database, accountStore: accountStore, server: server)
        taskSender.sendsAutomatically = false
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "sharing-tests"))
        defaults.removePersistentDomain(forName: "sharing-tests")
        preferences = Preferences(defaults: defaults)
        let backups = BackupScheduler(database: database, accountStore: accountStore, avatarStore: avatarStore,
                                      preferences: preferences, server: server)
        backups.delay = .seconds(3600)
        avatars = AvatarManager(database: database, accountStore: accountStore, taskSender: taskSender, avatarStore: avatarStore, backupScheduler: backups)
        friendships = FriendshipManager(database: database, accountStore: accountStore, taskSender: taskSender, avatarManager: avatars, backupScheduler: backups, server: server)
    }

    override func tearDown() async throws {
        try accountStore.delete()
        StubServer.reset()
    }

    private func takeQueuedTasks() throws -> [QueuedTask] {
        var tasks: [QueuedTask] = []
        while let next = try database.nextTask() {
            tasks.append(try JSONDecoder().decode(QueuedTask.self, from: next.task.payload))
            try database.deleteTask(id: next.task.id)
        }
        return tasks
    }

    private func decrypt(_ task: QueuedTask, recipient: KeyPair) throws -> UserComm {
        let message = try XCTUnwrap(task.message)
        return try UserComm.decode(try Sodium.publicKeyDecrypt(cipherText: message.cipherText, nonce: message.nonce, senderPublicKey: me.publicKey, receiverSecretKey: recipient.secretKey))
    }

    // MARK: - Friendships

    func testFindUserLooksUpAndStores() async throws {
        let aliceID = Data(repeating: 0xa1, count: 16)
        let aliceIDBase64 = aliceID.base64EncodedString()
        let aliceKeyBase64 = alice.publicKey.base64EncodedString()
        StubServer.respond = { request in
            if request.path == "users?username=alice" {
                return .ok(Data(#"{"id":"\#(aliceIDBase64)","username":"alice","public_key":"\#(aliceKeyBase64)"}"#.utf8))
            }
            if request.path == "users?username=mallory" {
                // A server answering for a different name.
                return .ok(Data(#"{"id":"\#(aliceIDBase64)","username":"alice","public_key":"\#(aliceKeyBase64)"}"#.utf8))
            }
            return .error(status: 404, code: OscarErrorCode.userNotFound)
        }

        let found = try await friendships.findUser(username: " Alice ")
        XCTAssertEqual(found?.userID, aliceID)
        XCTAssertEqual(try database.user(username: "alice")?.publicKey, alice.publicKey)

        // Stored users are found without asking the server again.
        StubServer.requests = []
        _ = try await friendships.findUser(username: "alice")
        XCTAssertEqual(StubServer.requests.count, 0)

        let nobody = try await friendships.findUser(username: "nobody")
        XCTAssertNil(nobody)
        let mallory = try await friendships.findUser(username: "mallory")
        XCTAssertNil(mallory)
    }

    func testAddFriendSendsGrantAndAvatar() throws {
        let user = try database.addUser(userID: Data(repeating: 0xa1, count: 16), username: "alice", publicKey: alice.publicKey)
        try friendships.addFriend(user)

        let friend = try XCTUnwrap(database.friend(user: user))
        let boxID = try XCTUnwrap(friend.sendingBoxID)
        XCTAssertEqual(boxID.count, 16)
        XCTAssertNil(friend.receivingBoxID)

        // With no avatar yet, adding a friend sends only the grant.
        var tasks = try takeQueuedTasks()
        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(tasks[0].userID, user.userID)
        XCTAssertEqual(tasks[0].message?.urgent, false)
        XCTAssertEqual(tasks[0].message?.isTransient, false)
        XCTAssertEqual(try decrypt(tasks[0], recipient: alice), UserComm.locationSharingGrant(boxID: boxID))

        // Adding again sends the same grant again.
        try friendships.addFriend(user)
        tasks = try takeQueuedTasks()
        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(try decrypt(tasks[0], recipient: alice).dropBox, boxID)
        XCTAssertEqual(try database.friend(user: user)?.sendingBoxID, boxID)

        // With an avatar, starting to share also sends it.
        let bobUser = try database.addUser(userID: Data(repeating: 0xb0, count: 16), username: "bobby", publicKey: bob.publicKey)
        XCTAssertTrue(try avatarStore.saveMine(tinyJPEG()))
        try friendships.addFriend(bobUser)
        tasks = try takeQueuedTasks()
        XCTAssertEqual(tasks.count, 2)
        XCTAssertEqual(try decrypt(tasks[0], recipient: bob).type, CommType.locationSharingGrant)
        XCTAssertEqual(try decrypt(tasks[1], recipient: bob).type, CommType.avatarUpdate)
    }

    func testStartAndStopSharing() throws {
        let user = try database.addUser(userID: Data(repeating: 0xa1, count: 16), username: "alice", publicKey: alice.publicKey)
        try database.sharingGranted(by: user, boxID: Data(repeating: 0x77, count: 16))

        try friendships.startSharing(with: user)
        let first = try XCTUnwrap(database.friend(user: user)?.sendingBoxID)
        _ = try takeQueuedTasks()

        try friendships.stopSharing(with: user)
        XCTAssertNil(try database.friend(user: user)?.sendingBoxID)
        XCTAssertEqual(try database.friend(user: user)?.receivingBoxID, Data(repeating: 0x77, count: 16))
        let tasks = try takeQueuedTasks()
        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(try decrypt(tasks[0], recipient: alice).type, CommType.locationSharingRevocation)

        // Sharing again uses a new box.
        try friendships.startSharing(with: user)
        XCTAssertNotEqual(try database.friend(user: user)?.sendingBoxID, first)
    }

    func testRemoveFriend() throws {
        let user = try database.addUser(userID: Data(repeating: 0xa1, count: 16), username: "alice", publicKey: alice.publicKey)
        try friendships.addFriend(user)
        _ = try takeQueuedTasks()

        let friend = try XCTUnwrap(database.friend(user: user))
        try friendships.removeFriend(friend)
        XCTAssertNil(try database.friend(user: user))
        let tasks = try takeQueuedTasks()
        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(try decrypt(tasks[0], recipient: alice).type, CommType.locationSharingRevocation)
    }

    func testSetMyAvatarSendsToFriendsWeShareWith() throws {
        let aliceUser = try database.addUser(userID: Data(repeating: 0xa1, count: 16), username: "alice", publicKey: alice.publicKey)
        let bobUser = try database.addUser(userID: Data(repeating: 0xb0, count: 16), username: "bobby", publicKey: bob.publicKey)
        try database.startSharing(with: aliceUser, boxID: Data(repeating: 0x01, count: 16))
        try database.sharingGranted(by: bobUser, boxID: Data(repeating: 0x02, count: 16))

        XCTAssertFalse(try avatars.setMyAvatar(Data("not an image".utf8)))
        XCTAssertTrue(try avatars.setMyAvatar(tinyJPEG()))
        let tasks = try takeQueuedTasks()
        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(tasks[0].userID, aliceUser.userID)
        XCTAssertEqual(try decrypt(tasks[0], recipient: alice).avatar, try tinyJPEG())
    }

    // MARK: - Location uploads

    func testUploadDropsOnePackagePerBox() async throws {
        let aliceUser = try database.addUser(userID: Data(repeating: 0xa1, count: 16), username: "alice", publicKey: alice.publicKey)
        let bobUser = try database.addUser(userID: Data(repeating: 0xb0, count: 16), username: "bobby", publicKey: bob.publicKey)
        let aliceBox = Data(repeating: 0x0a, count: 16)
        try database.startSharing(with: aliceUser, boxID: aliceBox)
        try database.sharingGranted(by: bobUser, boxID: Data(repeating: 0x0b, count: 16))   // not shared with bob

        let viewer = Sodium.generateKeyPair()
        let shareBox = Data(repeating: 0x5c, count: 16)
        try database.addLimitedShare(publicKey: viewer.publicKey, sendingBoxID: shareBox)
        preferences.timedShareEndMillis = currentTimeMillis() + 60_000

        let uploader = LocationUploader(database: database, accountStore: accountStore, preferences: preferences, server: server)
        let fix = LocationFix(latitude: 34.17, longitude: -118.84, timeMillis: 1762630000000, accuracy: 8, speed: 0.5, bearing: 90)
        let uploaded = await uploader.upload(fix, battery: BatteryState(level: 64, isCharging: true))
        XCTAssertTrue(uploaded)
        XCTAssertEqual(preferences.lastLocationUploadMillis, 1762630000000)

        XCTAssertEqual(StubServer.requests.count, 1)
        let request = StubServer.requests[0]
        XCTAssertEqual(request.path, "drop-boxes/send")
        let parts = try multipartParts(request)
        XCTAssertEqual(Set(parts.keys), [Hex.encode(aliceBox), Hex.encode(shareBox)])

        let alicePackage = try WireJSON.decoder().decode(EncryptedData.self, from: try XCTUnwrap(parts[Hex.encode(aliceBox)]))
        let comm = try UserComm.decode(try Sodium.publicKeyDecrypt(cipherText: alicePackage.cipherText, nonce: alicePackage.nonce, senderPublicKey: me.publicKey, receiverSecretKey: alice.secretKey))
        XCTAssertEqual(comm.type, CommType.locationInfo)
        XCTAssertEqual(comm.latitude, 34.17)
        XCTAssertEqual(comm.batteryLevel, 64)
        XCTAssertEqual(comm.batteryCharging, true)

        // The timed share viewer decrypts with the ephemeral secret key, as
        // the Lucille web page does.
        let sharePackage = try WireJSON.decoder().decode(EncryptedData.self, from: try XCTUnwrap(parts[Hex.encode(shareBox)]))
        XCTAssertNoThrow(try Sodium.publicKeyDecrypt(cipherText: sharePackage.cipherText, nonce: sharePackage.nonce, senderPublicKey: me.publicKey, receiverSecretKey: viewer.secretKey))

        // An older or repeated fix is ignored.
        let repeated = await uploader.upload(fix, battery: BatteryState(level: 64, isCharging: true))
        XCTAssertFalse(repeated)
        XCTAssertEqual(StubServer.requests.count, 1)
    }

    func testExpiredTimedShareIsDeleted() throws {
        let viewer = Sodium.generateKeyPair()
        try database.addLimitedShare(publicKey: viewer.publicKey, sendingBoxID: Data(repeating: 0x5c, count: 16))
        preferences.timedShareEndMillis = currentTimeMillis() - 1000

        let uploader = LocationUploader(database: database, accountStore: accountStore, preferences: preferences, server: server)
        let fix = LocationFix(latitude: 1, longitude: 2, timeMillis: 1, accuracy: nil, speed: nil, bearing: nil)
        let packages = try uploader.makePackages(fix, battery: BatteryState(level: -1, isCharging: false), account: me)
        XCTAssertTrue(packages.isEmpty)
        XCTAssertNil(try database.limitedShare())
    }

    func testUploadReportsInvalidAccessToken() async throws {
        let user = try database.addUser(userID: Data(repeating: 0xa1, count: 16), username: "alice", publicKey: alice.publicKey)
        try database.startSharing(with: user, boxID: Data(repeating: 0x0a, count: 16))
        StubServer.respond = { request in
            return .error(status: 401, code: OscarErrorCode.invalidAccessToken)
        }
        var calls = 0
        let uploader = LocationUploader(database: database, accountStore: accountStore, preferences: preferences, server: server)
        uploader.onInvalidAccessToken = {
            calls += 1
        }
        let fix = LocationFix(latitude: 1, longitude: 2, timeMillis: 5, accuracy: nil, speed: nil, bearing: nil)
        let uploaded = await uploader.upload(fix, battery: BatteryState(level: 10, isCharging: false))
        XCTAssertFalse(uploaded)
        XCTAssertEqual(calls, 1)
    }

    // MARK: - Helpers

    /// MultipartParts returns the parts of a multipart/form-data request,
    /// keyed by form name.
    private func multipartParts(_ request: RecordedRequest) throws -> [String: Data] {
        let contentType = try XCTUnwrap(request.headers["Content-Type"])
        let marker = "boundary="
        let range = try XCTUnwrap(contentType.range(of: marker))
        let boundary = String(contentType[range.upperBound...])
        let body = String(decoding: request.body, as: UTF8.self)

        var parts: [String: Data] = [:]
        for section in body.components(separatedBy: "--" + boundary) {
            guard let headerEnd = section.range(of: "\r\n\r\n") else {
                continue
            }
            let headers = String(section[..<headerEnd.lowerBound])
            guard let nameStart = headers.range(of: "name=\""),
                  let nameEnd = headers[nameStart.upperBound...].range(of: "\"") else {
                continue
            }
            let name = String(headers[nameStart.upperBound..<nameEnd.lowerBound])
            var content = String(section[headerEnd.upperBound...])
            if content.hasSuffix("\r\n") {
                content.removeLast()
            }
            parts[name] = Data(content.utf8)
        }
        return parts
    }

    private func tinyJPEG() throws -> Data {
        let base64 = "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/wAALCAABAAEBAREA/8QAFAABAAAAAAAAAAAAAAAAAAAACf/EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAIAQEAAD8AKp//2Q=="
        return try XCTUnwrap(Data(base64Encoded: base64))
    }
}
