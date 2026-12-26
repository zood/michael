import XCTest
@testable import Michael

/// Offline tests of the task queue, the message processor and websocket
/// frame parsing, with StubServer standing in for oscar.
@MainActor
final class MessagingTests: XCTestCase {
    private var database: Database!
    private var accountStore: AccountStore!
    private var avatarStore: AvatarStore!
    private var taskSender: TaskSender!
    private var processor: MessageProcessor!
    private var events: [MessageEvent] = []

    private var me: Account!
    private var alice = Sodium.generateKeyPair()
    private let aliceID = Data(repeating: 0xa1, count: 16)
    private let server = StubServer.serverConfig()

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
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "messaging-tests"))
        let preferences = Preferences(defaults: defaults)
        let backups = BackupScheduler(database: database, accountStore: accountStore, avatarStore: avatarStore,
                                      preferences: preferences, server: server)
        backups.delay = .seconds(3600)    // keep uploads out of these tests
        processor = MessageProcessor(database: database, accountStore: accountStore, taskSender: taskSender, avatarStore: avatarStore,
                                     backupScheduler: backups, preferences: preferences, server: server)
        events = []
        processor.onEvent = { event in
            self.events.append(event)
        }
    }

    override func tearDown() async throws {
        try accountStore.delete()
        StubServer.reset()
    }

    /// FromAlice returns comm encrypted from alice to us.
    private func fromAlice(_ comm: UserComm) throws -> EncryptedData {
        return try Sodium.publicKeyEncrypt(message: try comm.encoded(), receiverPublicKey: me.publicKey, senderSecretKey: alice.secretKey)
    }

    private func addAlice() throws -> UserRecord {
        return try database.addUser(userID: aliceID, username: "alice", publicKey: alice.publicKey)
    }

    /// QueuedTasks returns the tasks waiting in the queue, oldest first, and
    /// removes them.
    private func takeQueuedTasks() throws -> [QueuedTask] {
        var tasks: [QueuedTask] = []
        while let next = try database.nextTask() {
            tasks.append(try JSONDecoder().decode(QueuedTask.self, from: next.task.payload))
            try database.deleteTask(id: next.task.id)
        }
        return tasks
    }

    /// DecryptForAlice decrypts a queued message to alice.
    private func decryptForAlice(_ task: QueuedTask) throws -> UserComm {
        let message = try XCTUnwrap(task.message)
        let plaintext = try Sodium.publicKeyDecrypt(cipherText: message.cipherText, nonce: message.nonce, senderPublicKey: me.publicKey, receiverSecretKey: alice.secretKey)
        return try UserComm.decode(plaintext)
    }

    // MARK: - Message processor

    func testGrantFromUnknownUserFetchesUser() async throws {
        let aliceHex = Hex.encode(aliceID)
        let publicKeyBase64 = alice.publicKey.base64EncodedString()
        StubServer.respond = { request in
            if request.method == "GET" && request.path == "users/" + aliceHex {
                return .ok(Data(#"{"username":"alice","public_key":"\#(publicKeyBase64)"}"#.utf8))
            }
            return .error(status: 404, code: OscarErrorCode.notFound)
        }

        let boxID = Data(repeating: 0xb0, count: 16)
        let encrypted = try fromAlice(UserComm.locationSharingGrant(boxID: boxID))
        let result = await processor.decryptAndProcess(senderID: aliceID, cipherText: encrypted.cipherText, nonce: encrypted.nonce)
        XCTAssertEqual(result, MessageResult.success)

        let user = try XCTUnwrap(database.user(userID: aliceID))
        XCTAssertEqual(user.username, "alice")
        let friend = try XCTUnwrap(database.friend(user: user))
        XCTAssertEqual(friend.receivingBoxID, boxID)
        XCTAssertNil(friend.sendingBoxID)
        XCTAssertEqual(events, [MessageEvent.friendsChanged])
        XCTAssertEqual(StubServer.requests.first?.headers["X-Oscar-Access-Token"], "test-token")
    }

    func testOverlappingMessagesFromANewSenderBothSucceed() async throws {
        // The same message arrives over the websocket and as a push. Both
        // copies look the sender up at once, and both find the one record.
        let aliceHex = Hex.encode(aliceID)
        let publicKeyBase64 = alice.publicKey.base64EncodedString()
        StubServer.respond = { request in
            if request.method == "GET" && request.path == "users/" + aliceHex {
                // Slow enough that both lookups wait at the same time.
                Thread.sleep(forTimeInterval: 0.2)
                return .ok(Data(#"{"username":"alice","public_key":"\#(publicKeyBase64)"}"#.utf8))
            }
            return .error(status: 404, code: OscarErrorCode.notFound)
        }

        let boxID = Data(repeating: 0xb0, count: 16)
        let encrypted = try fromAlice(UserComm.locationSharingGrant(boxID: boxID))
        let processor: MessageProcessor = self.processor
        let senderID = aliceID
        let first = Task {
            return await processor.decryptAndProcess(senderID: senderID, cipherText: encrypted.cipherText, nonce: encrypted.nonce)
        }
        let second = Task {
            return await processor.decryptAndProcess(senderID: senderID, cipherText: encrypted.cipherText, nonce: encrypted.nonce)
        }
        let firstResult = await first.value
        let secondResult = await second.value
        XCTAssertEqual(firstResult, MessageResult.success)
        XCTAssertEqual(secondResult, MessageResult.success)

        var lookups = 0
        for request in StubServer.requests {
            if request.method == "GET" {
                lookups += 1
            }
        }
        XCTAssertEqual(lookups, 2, "both lookups should have been waiting at once")
        let user = try XCTUnwrap(database.user(userID: aliceID))
        XCTAssertEqual(try database.friend(user: user)?.receivingBoxID, boxID)
    }

    func testLocationInfoFromFriendAndStranger() async throws {
        let user = try addAlice()
        let comm = UserComm.locationInfo(latitude: 34.17, longitude: -118.84, timeMillis: 1762630000000, accuracy: 12, speed: nil, bearing: nil, batteryLevel: 80, batteryCharging: false)

        var encrypted = try fromAlice(comm)
        var result = await processor.decryptAndProcess(senderID: aliceID, cipherText: encrypted.cipherText, nonce: encrypted.nonce)
        XCTAssertEqual(result, MessageResult.notAFriend)

        try database.sharingGranted(by: user, boxID: Data(repeating: 0xb0, count: 16))
        let friend = try XCTUnwrap(database.friend(user: user))
        encrypted = try fromAlice(comm)
        result = await processor.decryptAndProcess(senderID: aliceID, cipherText: encrypted.cipherText, nonce: encrypted.nonce)
        XCTAssertEqual(result, MessageResult.success)
        XCTAssertEqual(try database.friendLocation(friendID: friend.id)?.latitude, 34.17)
        XCTAssertEqual(events, [MessageEvent.friendLocationUpdated(friendID: friend.id)])
    }

    func testPackageFromDropBox() throws {
        let user = try addAlice()
        let boxID = Data(repeating: 0xb0, count: 16)
        try database.sharingGranted(by: user, boxID: boxID)
        let comm = UserComm.locationInfo(latitude: 1, longitude: 2, timeMillis: 1762630000000, accuracy: nil, speed: nil, bearing: nil, batteryLevel: 50, batteryCharging: true)
        let package = try WireJSON.encoder().encode(try fromAlice(comm))

        XCTAssertEqual(processor.processPackage(boxID: boxID, package: package), MessageResult.success)
        XCTAssertEqual(processor.processPackage(boxID: Data(repeating: 0xcc, count: 16), package: package), MessageResult.notAFriend)

        // A package must hold a location_info.
        let grant = try WireJSON.encoder().encode(try fromAlice(UserComm.locationSharingGrant(boxID: boxID)))
        XCTAssertEqual(processor.processPackage(boxID: boxID, package: grant), MessageResult.invalidCommunication)
    }

    func testLocationUpdateRequestWithoutHandlerRepliesFinished() async throws {
        let user = try addAlice()
        var encrypted = try fromAlice(UserComm.locationUpdateRequest())

        // Not shared with alice, so the request is ignored.
        var result = await processor.decryptAndProcess(senderID: aliceID, cipherText: encrypted.cipherText, nonce: encrypted.nonce)
        XCTAssertEqual(result, MessageResult.success)
        XCTAssertEqual(try takeQueuedTasks().count, 0)

        try database.startSharing(with: user, boxID: Data(repeating: 0x5e, count: 16))
        encrypted = try fromAlice(UserComm.locationUpdateRequest())
        result = await processor.decryptAndProcess(senderID: aliceID, cipherText: encrypted.cipherText, nonce: encrypted.nonce)
        XCTAssertEqual(result, MessageResult.success)

        let tasks = try takeQueuedTasks()
        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(tasks[0].kind, QueuedTask.Kind.sendMessage)
        XCTAssertEqual(tasks[0].userID, aliceID)
        XCTAssertEqual(tasks[0].message?.urgent, true)
        XCTAssertEqual(tasks[0].message?.isTransient, true)
        let reply = try decryptForAlice(tasks[0])
        XCTAssertEqual(reply.type, CommType.locationUpdateRequestReceived)
        XCTAssertEqual(reply.locationUpdateRequestAction, "finished")
    }

    func testAvatarRequestSendsAvatarToFriendsWeShareWith() async throws {
        let user = try addAlice()
        try database.startSharing(with: user, boxID: Data(repeating: 0x5e, count: 16))
        XCTAssertTrue(try avatarStore.saveMine(tinyJPEG()))

        let encrypted = try fromAlice(UserComm.avatarRequest())
        let result = await processor.decryptAndProcess(senderID: aliceID, cipherText: encrypted.cipherText, nonce: encrypted.nonce)
        XCTAssertEqual(result, MessageResult.success)

        let tasks = try takeQueuedTasks()
        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(tasks[0].message?.urgent, false)
        XCTAssertEqual(tasks[0].message?.isTransient, false)
        let update = try decryptForAlice(tasks[0])
        XCTAssertEqual(update.type, CommType.avatarUpdate)
        XCTAssertEqual(update.avatar, try tinyJPEG())
    }

    func testAvatarUpdateFromFriend() async throws {
        let user = try addAlice()
        try database.sharingGranted(by: user, boxID: Data(repeating: 0xb0, count: 16))

        let encrypted = try fromAlice(UserComm.avatarUpdate(jpeg: try tinyJPEG()))
        let result = await processor.decryptAndProcess(senderID: aliceID, cipherText: encrypted.cipherText, nonce: encrypted.nonce)
        XCTAssertEqual(result, MessageResult.success)
        XCTAssertEqual(avatarStore.load(username: "alice"), try tinyJPEG())
        XCTAssertEqual(events, [MessageEvent.avatarUpdated(username: "alice")])

        // Data that isn't an image is not stored.
        let bad = try fromAlice(UserComm.avatarUpdate(jpeg: Data("not a jpeg".utf8)))
        _ = await processor.decryptAndProcess(senderID: aliceID, cipherText: bad.cipherText, nonce: bad.nonce)
        XCTAssertEqual(avatarStore.load(username: "alice"), try tinyJPEG())
    }

    func testTamperedAndMalformedMessages() async throws {
        _ = try addAlice()
        var encrypted = try fromAlice(UserComm.avatarRequest())
        var tampered = [UInt8](encrypted.cipherText)
        tampered[0] ^= 0xff
        var result = await processor.decryptAndProcess(senderID: aliceID, cipherText: Data(tampered), nonce: encrypted.nonce)
        XCTAssertEqual(result, MessageResult.decryptionFailed)

        result = await processor.decryptAndProcess(senderID: Data(count: 5), cipherText: encrypted.cipherText, nonce: encrypted.nonce)
        XCTAssertEqual(result, MessageResult.invalidSenderID)

        encrypted = try Sodium.publicKeyEncrypt(message: Data(#"{"type":"teleport"}"#.utf8), receiverPublicKey: me.publicKey, senderSecretKey: alice.secretKey)
        result = await processor.decryptAndProcess(senderID: aliceID, cipherText: encrypted.cipherText, nonce: encrypted.nonce)
        XCTAssertEqual(result, MessageResult.invalidCommunication)
    }

    func testBrowseDevicesFromSelfRepliesWithDeviceInfo() async throws {
        let request = try Sodium.publicKeyEncrypt(message: try UserComm(type: .browseDevices).encoded(), receiverPublicKey: me.publicKey, senderSecretKey: me.secretKey)
        let result = await processor.decryptAndProcess(senderID: me.userID, cipherText: request.cipherText, nonce: request.nonce)
        XCTAssertEqual(result, MessageResult.success)

        let tasks = try takeQueuedTasks()
        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(tasks[0].userID, me.userID)
        let message = try XCTUnwrap(tasks[0].message)
        let reply = try UserComm.decode(try Sodium.publicKeyDecrypt(cipherText: message.cipherText, nonce: message.nonce, senderPublicKey: me.publicKey, receiverSecretKey: me.secretKey))
        XCTAssertEqual(reply.type, CommType.deviceInfo)
        XCTAssertEqual(reply.deviceInfo?.os, "iOS")
        XCTAssertEqual(reply.deviceInfo?.manufacturer, "Apple")
        XCTAssertEqual(reply.deviceInfo?.id.count, 8)
    }

    func testPushedMessageQueuesDeletionUnlessTransient() async throws {
        _ = try addAlice()
        let encrypted = try fromAlice(UserComm.avatarRequest())
        var pushed = PushedMessage(id: "77", cipherText: encrypted.cipherText, nonce: encrypted.nonce, senderID: aliceID, sentDate: "1762630000")
        _ = await processor.processPushedMessage(pushed)
        XCTAssertEqual(try takeQueuedTasks(), [QueuedTask.deleteMessage(id: 77)])

        pushed.id = "0"
        _ = await processor.processPushedMessage(pushed)
        XCTAssertEqual(try takeQueuedTasks().count, 0)
    }

    // MARK: - Task sender

    func testTaskSenderSendsInOrderAndDeletes() async throws {
        let message = OutboundMessage(cipherText: Data([1, 2, 3]), nonce: Data([4, 5, 6]), urgent: true, isTransient: false)
        try taskSender.enqueue(QueuedTask.sendMessage(to: aliceID, message))
        try taskSender.enqueue(QueuedTask.deleteMessage(id: 9))
        await taskSender.sendPendingTasks()

        XCTAssertEqual(try database.taskCount(), 0)
        XCTAssertEqual(StubServer.requests.count, 2)
        XCTAssertEqual(StubServer.requests[0].method, "POST")
        XCTAssertEqual(StubServer.requests[0].path, "users/" + Hex.encode(aliceID) + "/messages")
        XCTAssertEqual(StubServer.requests[0].headers["X-Oscar-Access-Token"], "test-token")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: StubServer.requests[0].body) as? NSDictionary)
        XCTAssertEqual(body, ["cipher_text": "AQID", "nonce": "BAUG", "urgent": true, "transient": false] as NSDictionary)
        XCTAssertEqual(StubServer.requests[1].method, "DELETE")
        XCTAssertEqual(StubServer.requests[1].path, "messages/9")
    }

    func testConcurrentSendWaitsForTheRunningSend() async throws {
        try taskSender.enqueue(QueuedTask.deleteMessage(id: 1))
        // Start a send, then, while it runs, queue another task and ask
        // again. The second call returns only after both are sent.
        let first = Task {
            await taskSender.sendPendingTasks()
        }
        try taskSender.enqueue(QueuedTask.deleteMessage(id: 2))
        await taskSender.sendPendingTasks()
        XCTAssertEqual(try database.taskCount(), 0)
        XCTAssertEqual(StubServer.requests.count, 2)
        await first.value
    }

    func testTaskSenderRetriesNetworkAndServerErrors() async throws {
        StubServer.respond = { request in
            return .networkFailure
        }
        try taskSender.enqueue(QueuedTask.deleteMessage(id: 1))
        try taskSender.enqueue(QueuedTask.deleteMessage(id: 2))
        await taskSender.sendPendingTasks()
        XCTAssertEqual(try database.taskCount(), 2, "a failed task waits and holds back the next")
        let deferred = try XCTUnwrap(database.nextTask())
        XCTAssertEqual(deferred.task.attempts, 1)
        XCTAssertGreaterThan(deferred.notBefore, currentTimeMillis())

        // A waiting task isn't sent early.
        StubServer.requests = []
        await taskSender.sendPendingTasks()
        XCTAssertEqual(StubServer.requests.count, 0)

        StubServer.respond = { request in
            return .error(status: 503, code: OscarErrorCode.internalError)
        }
        try database.deferTask(id: deferred.task.id, attempts: 1, notBefore: 0)
        await taskSender.sendPendingTasks()
        XCTAssertEqual(try database.nextTask()?.task.attempts, 2)
    }

    func testTaskSenderWaitsAtMostAMinute() async throws {
        StubServer.respond = { request in
            return .networkFailure
        }
        try taskSender.enqueue(QueuedTask.deleteMessage(id: 1))
        let queued = try XCTUnwrap(database.nextTask())
        // A task that has failed many times, as after a long time offline.
        try database.deferTask(id: queued.task.id, attempts: 20, notBefore: 0)
        await taskSender.sendPendingTasks()
        let deferred = try XCTUnwrap(database.nextTask())
        XCTAssertEqual(deferred.task.attempts, 21)
        XCTAssertLessThanOrEqual(deferred.notBefore, currentTimeMillis() + 60_000)
        XCTAssertGreaterThan(deferred.notBefore, currentTimeMillis() + 55_000)
    }

    func testSendNowTriesAWaitingTaskAtOnceInOrder() async throws {
        StubServer.respond = { request in
            return .networkFailure
        }
        try taskSender.enqueue(QueuedTask.deleteMessage(id: 1))
        try taskSender.enqueue(QueuedTask.deleteMessage(id: 2))
        await taskSender.sendPendingTasks()
        XCTAssertEqual(try database.taskCount(), 2)

        // The network is back, but the first task's retry is still waiting.
        StubServer.requests = []
        StubServer.respond = { request in
            return .ok()
        }
        await taskSender.sendPendingTasks()
        XCTAssertEqual(StubServer.requests.count, 0, "the plain send keeps waiting")

        await taskSender.sendPendingTasksNow()
        XCTAssertEqual(try database.taskCount(), 0)
        var paths: [String] = []
        for request in StubServer.requests {
            paths.append(request.path)
        }
        XCTAssertEqual(paths, ["messages/1", "messages/2"])
    }

    func testTaskSenderDropsRejectedTasks() async throws {
        StubServer.respond = { request in
            if request.path == "messages/1" {
                return .error(status: 404, code: OscarErrorCode.notFound)
            }
            return .ok()
        }
        try taskSender.enqueue(QueuedTask.deleteMessage(id: 1))
        try taskSender.enqueue(QueuedTask.deleteMessage(id: 2))
        await taskSender.sendPendingTasks()
        XCTAssertEqual(try database.taskCount(), 0)
        XCTAssertEqual(StubServer.requests.count, 2)
    }

    func testTaskSenderInvalidTokenDropsEverything() async throws {
        var invalidTokenCalls = 0
        taskSender.onInvalidAccessToken = {
            invalidTokenCalls += 1
        }
        StubServer.respond = { request in
            return .error(status: 401, code: OscarErrorCode.invalidAccessToken)
        }
        try taskSender.enqueue(QueuedTask.deleteMessage(id: 1))
        try taskSender.enqueue(QueuedTask.deleteMessage(id: 2))
        await taskSender.sendPendingTasks()
        XCTAssertEqual(try database.taskCount(), 0)
        XCTAssertEqual(invalidTokenCalls, 1)
        XCTAssertEqual(StubServer.requests.count, 1)
    }

    func testTaskSenderIgnoresAnEarlierSessionsRejectedToken() async throws {
        var invalidTokenCalls = 0
        taskSender.onInvalidAccessToken = {
            invalidTokenCalls += 1
        }
        // The user signs in again while a task is being sent.
        var newSession: Account = me
        newSession.accessToken = "new-token"
        let store: AccountStore = accountStore
        StubServer.respond = { request in
            do {
                try store.save(newSession)
            } catch {
                XCTFail("couldn't save the new session: \(error)")
            }
            return .error(status: 401, code: OscarErrorCode.invalidAccessToken)
        }
        try taskSender.enqueue(QueuedTask.deleteMessage(id: 1))
        await taskSender.sendPendingTasks()
        XCTAssertEqual(invalidTokenCalls, 0)
        XCTAssertEqual(try database.taskCount(), 1)
    }

    // MARK: - Socket frames

    func testSocketFrameParsing() throws {
        let boxID = Data(repeating: 0x0b, count: 16)
        var packageFrame = Data([0x01])
        packageFrame.append(boxID)
        packageFrame.append(Data(#"{"cipher_text":"AQID","nonce":"BAUG"}"#.utf8))
        XCTAssertEqual(SocketFrame.parse(packageFrame), SocketFrame.package(boxID: boxID, package: Data(#"{"cipher_text":"AQID","nonce":"BAUG"}"#.utf8)))

        var pushFrame = Data([0x02])
        pushFrame.append(Data(#"{"id":"5","cipher_text":"AQID","nonce":"BAUG","sender_id":"AAECAwQFBgcICQoLDA0ODw==","sent_date":"1762630000","type":"message_received"}"#.utf8))
        guard case .pushedMessage(let message) = SocketFrame.parse(pushFrame) else {
            XCTFail("not a pushed message")
            return
        }
        XCTAssertEqual(message.id, "5")
        XCTAssertEqual(message.senderID.count, 16)

        XCTAssertNil(SocketFrame.parse(Data([0x01, 0x02])))
        XCTAssertNil(SocketFrame.parse(Data([0x01]) + Data(repeating: 0, count: 10)))
        XCTAssertNil(SocketFrame.parse(Data([0x07, 0x00, 0x00, 0x00])))
    }

    /// TinyJPEG returns a valid 1x1 JPEG.
    private func tinyJPEG() throws -> Data {
        let base64 = "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/wAALCAABAAEBAREA/8QAFAABAAAAAAAAAAAAAAAAAAAACf/EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAIAQEAAD8AKp//2Q=="
        return try XCTUnwrap(Data(base64Encoded: base64))
    }
}

/// Tests of parsing oscar's push payloads.
final class PushPayloadTests: XCTestCase {
    func testParsesMessageAndSyncPayloads() {
        let message: [AnyHashable: Any] = [
            "aps": ["content-available": 1],
            "data": ["id": "12", "cipher_text": "AQID", "nonce": "BAUG", "sender_id": "AAECAwQFBgcICQoLDA0ODw==", "sent_date": "1762630000", "type": "message_received"],
        ]
        guard case .message(let pushed) = PushPayload.parse(message) else {
            XCTFail("not a message")
            return
        }
        XCTAssertEqual(pushed.id, "12")
        XCTAssertEqual(pushed.cipherText, Data([1, 2, 3]))
        XCTAssertEqual(pushed.senderID.count, 16)

        let sync: [AnyHashable: Any] = ["data": ["type": "message_sync_needed", "message_id": "99"]]
        XCTAssertEqual(PushPayload.parse(sync), PushPayload.syncNeeded(messageID: 99))

        XCTAssertNil(PushPayload.parse(["aps": ["alert": "hi"]]))
        XCTAssertNil(PushPayload.parse(["data": ["type": "message_received", "cipher_text": "AQID"]]))
    }
}
