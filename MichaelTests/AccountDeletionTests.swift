import XCTest
@testable import Michael

/// Offline tests of AccountDeleter check that it revokes sharing with every
/// friend before deleting the account, and retries each request until it
/// succeeds.
@MainActor
final class AccountDeletionTests: XCTestCase {
    private var database: Database!
    private var accountStore: AccountStore!
    private var deleter: AccountDeleter!
    private let server = StubServer.serverConfig()

    private let alice = Sodium.generateKeyPair()
    private let bob = Sodium.generateKeyPair()
    private let aliceID = Data(repeating: 0xa1, count: 16)
    private let bobID = Data(repeating: 0xb0, count: 16)

    override func setUp() async throws {
        try Sodium.initialize()
        StubServer.reset()
        database = try Database(path: ":memory:")

        let keys = Sodium.generateKeyPair()
        let me = Account(userID: Data(repeating: 0x01, count: 16), username: "myself", accessToken: "test-token",
                         publicKey: keys.publicKey, secretKey: keys.secretKey,
                         passwordSalt: Data(count: 16), symmetricKey: Sodium.randomBytes(count: 32))
        accountStore = temporaryAccountStore()
        try accountStore.save(me)

        // Alice and Bob are friends we share with.
        let aliceUser = try database.addUser(userID: aliceID, username: "alice", publicKey: alice.publicKey)
        try database.startSharing(with: aliceUser, boxID: Sodium.randomBytes(count: 16))
        let bobUser = try database.addUser(userID: bobID, username: "bobby", publicKey: bob.publicKey)
        try database.startSharing(with: bobUser, boxID: Sodium.randomBytes(count: 16))

        deleter = AccountDeleter(database: database, accountStore: accountStore, server: server)
        deleter.firstRetryDelay = .milliseconds(10)
        deleter.longestRetryDelay = .milliseconds(40)
    }

    override func tearDown() async throws {
        try accountStore.delete()
        StubServer.reset()
    }

    private func messagePath(_ userID: Data) -> String {
        return "users/" + Hex.encode(userID) + "/messages"
    }

    func testRevokesSharingWithEveryFriendBeforeDeleting() async throws {
        StubServer.respond = { request in
            return StubResponse.ok(Data("{}".utf8))
        }
        var steps: [AccountDeletionStep] = []
        try await deleter.run(onStep: { step in
            steps.append(step)
        })

        var paths: [String] = []
        for request in StubServer.requests {
            paths.append(request.method + " " + request.path)
        }
        XCTAssertEqual(paths, ["POST " + messagePath(aliceID), "POST " + messagePath(bobID), "DELETE users/me"])
        XCTAssertEqual(try database.friendsToShareWith().count, 0)
        XCTAssertEqual(steps, [.revokingSharing, .revokingSharing, .deleting])

        // Alice can read the revocation.
        let body = try JSONDecoder().decode(OutboundMessage.self, from: StubServer.requests[0].body)
        let account = try XCTUnwrap(accountStore.load())
        let plain = try Sodium.publicKeyDecrypt(cipherText: body.cipherText, nonce: body.nonce,
                                                senderPublicKey: account.publicKey, receiverSecretKey: alice.secretKey)
        XCTAssertEqual(try UserComm.decode(plain).type, .locationSharingRevocation)
    }

    func testRetriesARevocationUntilItIsSent() async throws {
        var failures = 3
        StubServer.respond = { request in
            if request.method == "POST" && failures > 0 {
                failures -= 1
                return StubResponse.networkFailure
            }
            return StubResponse.ok(Data("{}".utf8))
        }
        var steps: [AccountDeletionStep] = []
        try await deleter.run(onStep: { step in
            steps.append(step)
        })

        // Three failed tries for Alice, then both revocations and the deletion.
        XCTAssertEqual(StubServer.requests.count, 6)
        XCTAssertEqual(StubServer.requests.last?.method, "DELETE")
        XCTAssertTrue(steps.contains(.waitingForConnection))
    }

    func testDeletesOnlyAfterTheServerRecovers() async throws {
        var deleteAttempts = 0
        StubServer.respond = { request in
            if request.method == "DELETE" {
                deleteAttempts += 1
                if deleteAttempts < 3 {
                    return StubResponse.error(status: 500, code: OscarErrorCode.internalError)
                }
            }
            return StubResponse.ok(Data("{}".utf8))
        }
        var steps: [AccountDeletionStep] = []
        try await deleter.run(onStep: { step in
            steps.append(step)
        })
        XCTAssertEqual(deleteAttempts, 3)
        XCTAssertTrue(steps.contains(.waitingForServer))
    }

    func testRejectedRetryAfterALostResponseMeansDeleted() async throws {
        // The first deletion reaches oscar but its response is lost; the
        // retry is refused because oscar deleted the session too.
        var deleteAttempts = 0
        StubServer.respond = { request in
            if request.method == "DELETE" {
                deleteAttempts += 1
                if deleteAttempts == 1 {
                    return StubResponse.networkFailure
                }
                return StubResponse.error(status: 401, code: OscarErrorCode.invalidAccessToken)
            }
            return StubResponse.ok(Data("{}".utf8))
        }
        try await deleter.run(onStep: { step in
        })
        XCTAssertEqual(deleteAttempts, 2)
    }

    func testExpiredSessionBeforeAnyRevocation() async throws {
        StubServer.respond = { request in
            return StubResponse.error(status: 401, code: OscarErrorCode.invalidAccessToken)
        }
        do {
            try await deleter.run(onStep: { step in
            })
            XCTFail("the deletion should fail")
        } catch AccountDeletionError.sessionExpired {
            // Expected.
        }
        XCTAssertEqual(StubServer.requests.count, 1, "nothing is tried after the token is refused")
    }

    func testExpiredSessionAtTheFirstDeletion() async throws {
        // With no earlier deletion that might have gone through, a refused
        // token means the session expired, not that the account is gone.
        StubServer.respond = { request in
            if request.method == "DELETE" {
                return StubResponse.error(status: 401, code: OscarErrorCode.invalidAccessToken)
            }
            return StubResponse.ok(Data("{}".utf8))
        }
        do {
            try await deleter.run(onStep: { step in
            })
            XCTFail("the deletion should fail")
        } catch AccountDeletionError.sessionExpired {
            // Expected.
        }
    }

    func testSkipsAFriendWhoseAccountIsGone() async throws {
        let alicePath = messagePath(aliceID)
        StubServer.respond = { request in
            if request.path == alicePath {
                return StubResponse.error(status: 404, code: OscarErrorCode.userNotFound)
            }
            return StubResponse.ok(Data("{}".utf8))
        }
        try await deleter.run(onStep: { step in
        })
        XCTAssertEqual(StubServer.requests.count, 3)
        XCTAssertEqual(StubServer.requests.last?.method, "DELETE")
    }

    func testRefusedDeletion() async throws {
        StubServer.respond = { request in
            if request.method == "DELETE" {
                return StubResponse.error(status: 400, code: OscarErrorCode.badRequest)
            }
            return StubResponse.ok(Data("{}".utf8))
        }
        do {
            try await deleter.run(onStep: { step in
            })
            XCTFail("the deletion should fail")
        } catch AccountDeletionError.refused(let message) {
            XCTAssertEqual(message, "stub error")
        }
    }
}
