import XCTest
@testable import Michael

/// Tests against the production API server. They run only when the test
/// account variables are set; use tools/integration-test.sh.
///
/// The tests only read from the accounts. They don't send messages, change
/// sharing or upload backups.
@MainActor
final class IntegrationTests: XCTestCase {
    private var username1 = ""
    private var username2 = ""
    private var password = ""

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let first = environment["ZOOD_TEST_USERNAME_1"],
              let second = environment["ZOOD_TEST_USERNAME_2"],
              let secret = environment["ZOOD_TEST_PASSWORD"] else {
            throw XCTSkip("set ZOOD_TEST_USERNAME_1, ZOOD_TEST_USERNAME_2 and ZOOD_TEST_PASSWORD (see tools/integration-test.sh)")
        }
        username1 = first
        username2 = second
        password = secret
        try Sodium.initialize()
    }

    private func makeManager(_ database: Database) -> AuthenticationManager {
        return AuthenticationManager(database: database, accountStore: temporaryAccountStore())
    }

    func testLogInRestoresBackup() async throws {
        let database = try Database(path: ":memory:")
        let manager = makeManager(database)
        let result = try await manager.logIn(username: "  " + username1.uppercased(), password: password)
        let account = result.account

        XCTAssertEqual(account.username, username1)
        XCTAssertEqual(account.userID.count, 16)
        XCTAssertEqual(account.publicKey.count, 32)
        XCTAssertEqual(account.secretKey.count, 32)
        XCTAssertEqual(account.symmetricKey.count, 32)
        XCTAssertFalse(account.accessToken.isEmpty)

        let friends = try database.friends()
        print("\(username1) has \(friends.count) friends after restore; avatar bytes: \(result.avatar?.count ?? 0)")
        for friend in friends {
            print("  \(friend.user.username) sending=\(friend.sendingBoxID != nil) receiving=\(friend.receivingBoxID != nil)")
        }

        // The access token works for an authenticated request.
        let client = OscarClient(accessToken: account.accessToken)
        let other = try await client.searchUser(username: username2)
        XCTAssertEqual(other.username, username2)
        let info = try await client.userInfo(userID: other.id)
        XCTAssertEqual(info.publicKey, other.publicKey)

        try manager.logOut()
        XCTAssertEqual(try database.friends().count, 0)
    }

    func testIncorrectPassword() async throws {
        let manager = makeManager(try Database(path: ":memory:"))
        do {
            _ = try await manager.logIn(username: username2, password: password + "x")
            XCTFail("login succeeded with the wrong password")
        } catch let error as AuthenticationError {
            XCTAssertEqual(error, AuthenticationError.incorrectPassword)
        }
    }

    func testUnknownUser() async throws {
        let manager = makeManager(try Database(path: ":memory:"))
        let username = "nosuchuser" + Hex.encode(Sodium.randomBytes(count: 6))
        do {
            _ = try await manager.logIn(username: username, password: password)
            XCTFail("login succeeded for a user that doesn't exist")
        } catch let error as AuthenticationError {
            XCTAssertEqual(error, AuthenticationError.userNotFound)
        }
    }

    /// TestWebSocketHandshake checks how oscar's websocket takes the access
    /// token. oscar reads it from the Sec-WebSocket-Protocol header and
    /// doesn't echo a subprotocol back.
    func testWebSocketHandshake() async throws {
        let manager = makeManager(try Database(path: ":memory:"))
        let account = try await manager.logIn(username: username1, password: password).account
        let url = try XCTUnwrap(URL(string: "wss://api.zood.xyz/1/sockets"))

        var headerRequest = URLRequest(url: url)
        headerRequest.setValue(account.accessToken, forHTTPHeaderField: "Sec-WebSocket-Protocol")
        let headerResult = await probe(URLSession.shared.webSocketTask(with: headerRequest))
        print("websocket with token header: \(headerResult)")

        let protocolResult = await probe(URLSession.shared.webSocketTask(with: url, protocols: [account.accessToken]))
        print("websocket with protocols parameter: \(protocolResult)")

        let ticket = try await OscarClient(accessToken: account.accessToken).createSocketTicket()
        let ticketURL = try XCTUnwrap(URL(string: "wss://api.zood.xyz/1/sockets?ticket=" + ticket))
        let ticketResult = await probe(URLSession.shared.webSocketTask(with: ticketURL))
        print("websocket with ticket: \(ticketResult)")

        XCTAssertTrue(headerResult == "ok" || protocolResult == "ok" || ticketResult == "ok")
    }

    /// The socket delivers the current package of each friend's drop box,
    /// and the packages (written by george) decrypt to locations.
    func testSocketDeliversFriendLocations() async throws {
        let database = try Database(path: ":memory:")
        let accountStore = temporaryAccountStore()
        let account = try await AuthenticationManager(database: database, accountStore: accountStore).logIn(username: username1, password: password).account

        let avatarDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: avatarDirectory, withIntermediateDirectories: true)
        let avatarStore = AvatarStore(directory: avatarDirectory)
        let taskSender = TaskSender(database: database, accountStore: accountStore)
        taskSender.sendsAutomatically = false
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "integration-tests"))
        let preferences = Preferences(defaults: defaults)
        let backups = BackupScheduler(database: database, accountStore: accountStore, avatarStore: avatarStore, preferences: preferences)
        backups.delay = .seconds(3600)
        let processor = MessageProcessor(database: database, accountStore: accountStore, taskSender: taskSender, avatarStore: avatarStore,
                                         backupScheduler: backups, preferences: preferences)

        var boxIDs: [Data] = []
        for friend in try database.friends() {
            if let boxID = friend.receivingBoxID {
                boxIDs.append(boxID)
            }
        }
        XCTAssertFalse(boxIDs.isEmpty)

        var results: [MessageResult] = []
        let socket = SocketClient()
        socket.onFrame = { frame in
            if case .package(let boxID, let package) = frame {
                results.append(processor.processPackage(boxID: boxID, package: package))
            }
        }
        socket.connect(accessToken: account.accessToken, boxIDs: boxIDs)

        // Boxes that never received a package send nothing, so wait a fixed
        // time instead of for one package per box.
        var waited = 0
        while results.count < boxIDs.count && waited < 80 {
            try await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
        socket.disconnect()

        print("received \(results.count) packages for \(boxIDs.count) watched boxes: \(results)")
        for friend in try database.friends() {
            if let location = try database.friendLocation(friendID: friend.id) {
                let age = (currentTimeMillis() - location.time) / 1000 / 3600
                print("  \(friend.user.username): \(location.latitude), \(location.longitude) ±\(location.accuracy ?? -1) m, battery \(location.batteryLevel ?? -1), \(age) h old")
            }
        }
        XCTAssertGreaterThan(results.count, 0)
        for result in results {
            XCTAssertEqual(result, MessageResult.success)
        }
        try accountStore.delete()
    }

    /// TestWatchFriend watches the drop box of a friend of account 1
    /// (ZOOD_TEST_WATCH_USERNAME) for ZOOD_TEST_WATCH_MINUTES and prints
    /// each location that arrives, for measuring how often a real device
    /// uploads. It only reads.
    func testWatchFriend() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let friendName = environment["ZOOD_TEST_WATCH_USERNAME"], !friendName.isEmpty,
              let minutes = Int(environment["ZOOD_TEST_WATCH_MINUTES"] ?? "") else {
            throw XCTSkip("set ZOOD_TEST_WATCH_USERNAME and ZOOD_TEST_WATCH_MINUTES")
        }
        let database = try Database(path: ":memory:")
        let accountStore = temporaryAccountStore()
        let account = try await AuthenticationManager(database: database, accountStore: accountStore).logIn(username: username1, password: password).account
        guard let user = try database.user(username: friendName), let friend = try database.friend(user: user), let boxID = friend.receivingBoxID else {
            throw XCTSkip("\(username1) doesn't receive locations from \(friendName)")
        }

        var last: Int64 = 0
        let socket = SocketClient()
        socket.onFrame = { frame in
            guard case .package(_, let package) = frame,
                  let encrypted = try? WireJSON.decoder().decode(EncryptedData.self, from: package),
                  let plaintext = try? Sodium.publicKeyDecrypt(cipherText: encrypted.cipherText, nonce: encrypted.nonce, senderPublicKey: user.publicKey, receiverSecretKey: account.secretKey),
                  let comm = try? UserComm.decode(plaintext), let time = comm.time else {
                print("WATCH package that couldn't be read")
                return
            }
            var gap = ""
            if last > 0 {
                gap = String(format: " (+%.1f s)", Double(time - last) / 1000)
            }
            last = time
            let fixTime = Date(timeIntervalSince1970: Double(time) / 1000).formatted(date: .omitted, time: .standard)
            print("WATCH fix at \(fixTime)\(gap) accuracy \(Int(comm.accuracy ?? -1)) m speed \(comm.speed ?? -1) battery \(comm.batteryLevel ?? -1)")
        }
        socket.onDisconnect = { reason in
            print("WATCH socket disconnected: \(reason)")
        }
        socket.connect(accessToken: account.accessToken, boxIDs: [boxID])
        try await Task.sleep(for: .seconds(minutes * 60))
        socket.disconnect()
    }

    /// Probe opens the socket, sends a nop frame and a ping, and returns "ok"
    /// or a description of the failure.
    private func probe(_ task: URLSessionWebSocketTask) async -> String {
        task.resume()
        defer {
            task.cancel(with: .normalClosure, reason: nil)
        }
        do {
            try await task.send(.data(Data([0x00])))
        } catch {
            return "send failed: \(error)"
        }
        let pingError: Error? = await withCheckedContinuation { continuation in
            task.sendPing { error in
                continuation.resume(returning: error)
            }
        }
        if let pingError = pingError {
            return "ping failed: \(pingError)"
        }
        return "ok"
    }
}
