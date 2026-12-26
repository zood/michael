import XCTest
@testable import Michael

/// Tests of Database, including the backup format checks that let a backup
/// move between george and this app.
@MainActor
final class DatabaseTests: XCTestCase {
    private var db: Database!

    override func setUp() async throws {
        try Sodium.initialize()
        db = try Database(path: ":memory:")
    }

    private func id(_ byte: UInt8) -> Data {
        return Data(repeating: byte, count: 16)
    }

    private func key(_ byte: UInt8) -> Data {
        return Data(repeating: byte, count: 32)
    }

    func testAddAndGetUser() throws {
        let added = try db.addUser(userID: id(1), username: "alice", publicKey: key(1))
        XCTAssertEqual(try db.user(userID: id(1)), added)
        XCTAssertEqual(try db.user(username: "ALICE"), added)
        XCTAssertEqual(try db.user(id: added.id), added)
        XCTAssertNil(try db.user(userID: id(2)))

        // Any username is stored as given, even an emoji.
        let emoji = try db.addUser(userID: id(2), username: "😀", publicKey: key(2))
        XCTAssertEqual(try db.user(username: "😀"), emoji)

        // user_id is unique.
        XCTAssertThrowsError(try db.addUser(userID: id(1), username: "other", publicKey: key(3)))
    }

    func testFindOrAddUser() throws {
        let added = try db.findOrAddUser(userID: id(1), username: "alice", publicKey: key(1))
        XCTAssertEqual(try db.user(userID: id(1)), added)

        // A user already stored comes back unchanged, keeping the first key.
        let again = try db.findOrAddUser(userID: id(1), username: "other", publicKey: key(9))
        XCTAssertEqual(again, added)
        XCTAssertEqual(try db.user(userID: id(1))?.publicKey, key(1))
    }

    func testSharingStates() throws {
        let alice = try db.addUser(userID: id(1), username: "alice", publicKey: key(1))
        let bob = try db.addUser(userID: id(2), username: "bob", publicKey: key(2))
        XCTAssertEqual(try db.friends().count, 0)

        // Sharing with alice only.
        try db.startSharing(with: alice, boxID: id(0xa1))
        // Bob shares with us only.
        try db.sharingGranted(by: bob, boxID: id(0xb1))

        let friends = try db.friends()
        XCTAssertEqual(friends.count, 2)
        XCTAssertEqual(friends[0].user, alice)
        XCTAssertEqual(friends[0].sendingBoxID, id(0xa1))
        XCTAssertNil(friends[0].receivingBoxID)
        XCTAssertEqual(friends[1].user, bob)
        XCTAssertNil(friends[1].sendingBoxID)
        XCTAssertEqual(friends[1].receivingBoxID, id(0xb1))

        XCTAssertEqual(try db.friendsToShareWith().count, 1)
        XCTAssertEqual(try db.friend(receivingBoxID: id(0xb1))?.user, bob)
        XCTAssertNil(try db.friend(receivingBoxID: id(0xa1)))

        // Full sharing with bob.
        try db.startSharing(with: bob, boxID: id(0xb2))
        XCTAssertEqual(try db.friend(user: bob)?.sendingBoxID, id(0xb2))
        XCTAssertEqual(try db.friend(user: bob)?.receivingBoxID, id(0xb1))

        try db.sharingRevoked(by: bob)
        XCTAssertNil(try db.friend(user: bob)?.receivingBoxID)
        try db.stopSharing(with: bob)
        let bobFriend = try XCTUnwrap(db.friend(user: bob))
        XCTAssertNil(bobFriend.sendingBoxID)
        XCTAssertNil(bobFriend.receivingBoxID)

        try db.removeFriend(bobFriend)
        XCTAssertNil(try db.friend(user: bob))
        XCTAssertNotNil(try db.user(userID: id(2)), "removing a friend keeps the user")
    }

    func testStopSharingWithNonFriendFails() throws {
        let alice = try db.addUser(userID: id(1), username: "alice", publicKey: key(1))
        XCTAssertThrowsError(try db.stopSharing(with: alice))
    }

    func testFriendLocation() throws {
        let alice = try db.addUser(userID: id(1), username: "alice", publicKey: key(1))
        try db.sharingGranted(by: alice, boxID: id(0xa1))
        let friend = try XCTUnwrap(db.friend(user: alice))

        let location = FriendLocation(friendID: friend.id, latitude: 34.17, longitude: -118.84, time: 1762630000123,
                                      accuracy: 4.5, speed: 1, bearing: 270, movement: "walking", batteryLevel: 50, batteryCharging: true)
        try db.setFriendLocation(location)
        XCTAssertEqual(try db.friendLocation(friendID: friend.id), location)

        // A newer location replaces the old one; "unknown" movement is not stored.
        let newer = FriendLocation(friendID: friend.id, latitude: 1, longitude: 2, time: 1762630000999,
                                   accuracy: nil, speed: nil, bearing: nil, movement: "unknown", batteryLevel: nil, batteryCharging: false)
        try db.setFriendLocation(newer)
        let stored = try XCTUnwrap(db.friendLocation(friendID: friend.id))
        XCTAssertEqual(stored.latitude, 1)
        XCTAssertNil(stored.movement)
        XCTAssertNil(stored.accuracy)
        XCTAssertEqual(stored.batteryCharging, false)
    }

    func testLimitedShareKeepsOnlyOne() throws {
        try db.addLimitedShare(publicKey: key(1), sendingBoxID: id(1))
        try db.addLimitedShare(publicKey: key(2), sendingBoxID: id(2))
        let share = try XCTUnwrap(db.limitedShare())
        XCTAssertEqual(share.publicKey, key(2))
        XCTAssertEqual(share.sendingBoxID, id(2))
        try db.deleteLimitedShares()
        XCTAssertNil(try db.limitedShare())
    }

    func testDeleteAllData() throws {
        let alice = try db.addUser(userID: id(1), username: "alice", publicKey: key(1))
        try db.startSharing(with: alice, boxID: id(0xa1))
        try db.addLimitedShare(publicKey: key(9), sendingBoxID: id(9))
        try db.deleteAllData()
        XCTAssertNil(try db.user(userID: id(1)))
        XCTAssertEqual(try db.friends().count, 0)
        XCTAssertNil(try db.limitedShare())
    }

    func testSnapshotRoundTrip() throws {
        let alice = try db.addUser(userID: id(1), username: "alice", publicKey: key(1))
        let bob = try db.addUser(userID: id(2), username: "bob", publicKey: key(2))
        _ = try db.addUser(userID: id(3), username: "carol", publicKey: key(3))    // searched for, never friended
        try db.startSharing(with: alice, boxID: id(0xa1))
        try db.sharingGranted(by: bob, boxID: id(0xb1))
        try db.addLimitedShare(publicKey: key(9), sendingBoxID: id(9))

        let symmetricKey = Sodium.randomBytes(count: 32)
        let snapshot = try db.snapshot(avatar: Data([0xff, 0xd8, 0xff]), timestampMillis: 1762630000000)
        XCTAssertEqual(snapshot.users.count, 3)
        XCTAssertEqual(snapshot.friends.count, 2)
        let backup = try snapshot.encrypt(symmetricKey: symmetricKey)

        let other = try Database(path: ":memory:")
        let restored = try Snapshot.decrypt(backup, symmetricKey: symmetricKey)
        XCTAssertEqual(restored.avatar, Data([0xff, 0xd8, 0xff]))
        try other.restore(restored)

        let friends = try other.friends()
        XCTAssertEqual(friends.count, 2)
        XCTAssertEqual(friends[0].user.username, "alice")
        XCTAssertEqual(friends[0].sendingBoxID, id(0xa1))
        XCTAssertEqual(friends[1].user.username, "bob")
        XCTAssertEqual(friends[1].receivingBoxID, id(0xb1))
        XCTAssertNotNil(try other.user(username: "carol"))
        XCTAssertNil(try other.limitedShare(), "timed shares aren't backed up")
    }

    func testRestoreGeorgeBackup() throws {
        // A snapshot as george's Gson writes it. Bob's friend entry has no
        // receiving_box_id, so Gson omits it.
        let a = "AQEBAQEBAQEBAQEBAQEBAQ=="   // 16 x 0x01
        let b = "AgICAgICAgICAgICAgICAg=="   // 16 x 0x02
        let pk = "AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM="  // 32 x 0x03
        let json = """
        {"friends":[{"user_id":"\(a)","sending_box_id":"\(b)","receiving_box_id":"\(a)"},{"user_id":"\(b)","sending_box_id":"\(a)"}],"users":[{"user_id":"\(a)","public_key":"\(pk)","username":"alice"},{"user_id":"\(b)","public_key":"\(pk)","username":"bob"}],"schema_version":1,"timestamp":1762630000000}
        """
        let snapshot = try WireJSON.decoder().decode(Snapshot.self, from: Data(json.utf8))
        XCTAssertNil(snapshot.avatar)
        try db.restore(snapshot)

        let friends = try db.friends()
        XCTAssertEqual(friends.count, 2)
        XCTAssertEqual(friends[0].receivingBoxID, id(1))
        XCTAssertEqual(friends[1].user.username, "bob")
        XCTAssertNil(friends[1].receivingBoxID)
    }

    func testSnapshotJSONMatchesGeorgeFormat() throws {
        let alice = try db.addUser(userID: id(1), username: "alice", publicKey: key(3))
        try db.startSharing(with: alice, boxID: id(2))
        let snapshot = try db.snapshot(avatar: nil, timestampMillis: 1762630000000)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: WireJSON.encoder().encode(snapshot)) as? NSDictionary)

        let expected: NSDictionary = [
            "friends": [["user_id": "AQEBAQEBAQEBAQEBAQEBAQ==", "sending_box_id": "AgICAgICAgICAgICAgICAg=="]],
            "users": [["user_id": "AQEBAQEBAQEBAQEBAQEBAQ==", "public_key": "AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM=", "username": "alice"]],
            "schema_version": 1,
            "timestamp": 1762630000000,
        ]
        XCTAssertEqual(object, expected)
    }

    func testRestoreFailuresLeaveDataUnchanged() throws {
        _ = try db.addUser(userID: id(7), username: "existing", publicKey: key(7))

        let newer = Snapshot(friends: [], users: [], avatar: nil, schemaVersion: 2, timestamp: 0)
        XCTAssertThrowsError(try db.restore(newer)) { error in
            guard case DatabaseError.snapshotFromNewerVersion(2) = error else {
                XCTFail("unexpected error \(error)")
                return
            }
        }

        let orphan = Snapshot(friends: [Snapshot.Friend(userID: id(1), sendingBoxID: id(2), receivingBoxID: nil)],
                              users: [], avatar: nil, schemaVersion: 1, timestamp: 0)
        XCTAssertThrowsError(try db.restore(orphan)) { error in
            guard case DatabaseError.friendWithoutUser = error else {
                XCTFail("unexpected error \(error)")
                return
            }
        }

        let duplicate = Snapshot(friends: [], users: [Snapshot.User(userID: id(1), publicKey: key(1), username: "a"),
                                                      Snapshot.User(userID: id(1), publicKey: key(1), username: "a")],
                                 avatar: nil, schemaVersion: 1, timestamp: 0)
        XCTAssertThrowsError(try db.restore(duplicate))

        XCTAssertNotNil(try db.user(username: "existing"), "a failed restore rolls back")
    }
}
