import Foundation

/// DatabaseError reports a failed Database operation that isn't a SQLite
/// error.
nonisolated enum DatabaseError: Error {
    case unexpectedRowCount(Int)
    case snapshotFromNewerVersion(Int)
    case friendWithoutUser
}

/// A UserRecord is a Zood user this device has looked up, whether a friend,
/// someone who sent a message, or someone found by username search.
nonisolated struct UserRecord: Equatable {
    var id: Int64           // local row id
    var userID: Data        // oscar's 16-byte user id
    var username: String
    var publicKey: Data
}

/// A FriendRecord is a user we share our location with, who shares theirs
/// with us, or both. Either box id may be nil.
nonisolated struct FriendRecord: Equatable {
    var id: Int64
    var user: UserRecord
    var sendingBoxID: Data?     // the drop box we put our location in for them
    var receivingBoxID: Data?   // the drop box they put their location in for us
}

/// A FriendLocation is the latest location received from a friend.
nonisolated struct FriendLocation: Equatable {
    var friendID: Int64
    var latitude: Double
    var longitude: Double
    var time: Int64             // milliseconds since 1970
    var accuracy: Double?
    var speed: Double?
    var bearing: Double?
    var movement: String?
    var batteryLevel: Int?
    var batteryCharging: Bool?
}

/// A LimitedShare is a running timed share. It holds the ephemeral public key
/// the location is encrypted to, and the drop box it goes in.
nonisolated struct LimitedShare: Equatable {
    var id: Int64
    var publicKey: Data
    var sendingBoxID: Data
}

/// Database stores users, friends, friend locations, the timed share, and
/// the queue of requests waiting to be sent to oscar.
final class Database {
    private let connection: SQLiteConnection

    /// Init opens the database at path, creating the tables if needed. Pass
    /// ":memory:" for a database that lives only in memory.
    init(path: String) throws {
        connection = try SQLiteConnection(path: path)
        try migrate()
    }

    private func migrate() throws {
        let version = try connection.userVersion()
        if version >= 1 {
            return
        }
        try connection.transaction {
            try connection.execute("""
                CREATE TABLE friends (
                    id INTEGER PRIMARY KEY,
                    user_id INTEGER UNIQUE NOT NULL,
                    sending_box_id BLOB,
                    receiving_box_id BLOB)
                """)
            try connection.execute("""
                CREATE TABLE locations (
                    friend_id INTEGER PRIMARY KEY,
                    latitude REAL NOT NULL,
                    longitude REAL NOT NULL,
                    time INTEGER NOT NULL,
                    accuracy REAL,
                    speed REAL,
                    bearing REAL,
                    movement TEXT,
                    battery_level INTEGER,
                    battery_charging INTEGER)
                """)
            try connection.execute("""
                CREATE TABLE users (
                    id INTEGER PRIMARY KEY,
                    user_id BLOB UNIQUE NOT NULL,
                    username TEXT NOT NULL,
                    public_key BLOB NOT NULL)
                """)
            try connection.execute("""
                CREATE TABLE limited_shares (
                    id INTEGER PRIMARY KEY,
                    public_key BLOB NOT NULL,
                    sending_box_id BLOB NOT NULL)
                """)
            try connection.execute("""
                CREATE TABLE tasks (
                    id INTEGER PRIMARY KEY,
                    payload BLOB NOT NULL,
                    attempts INTEGER NOT NULL DEFAULT 0,
                    not_before INTEGER NOT NULL DEFAULT 0)
                """)
            try connection.setUserVersion(1)
        }
    }

    // MARK: - Users

    /// AddUser stores a user and returns the new record. It fails if a user
    /// with the same userID exists.
    func addUser(userID: Data, username: String, publicKey: Data) throws -> UserRecord {
        try connection.execute("INSERT INTO users (user_id, username, public_key) VALUES (?, ?, ?)",
                               [.blob(userID), .text(username), .blob(publicKey)])
        return UserRecord(id: connection.lastInsertRowID(), userID: userID, username: username, publicKey: publicKey)
    }

    /// FindOrAddUser returns the user with userID, storing them first if
    /// they aren't stored yet. A user already stored is returned unchanged,
    /// so the first public key seen for a user is the one trusted. Two
    /// lookups of the same new user that overlap, such as a message arriving
    /// both over the websocket and as a push, both get the one record
    /// instead of the second failing.
    func findOrAddUser(userID: Data, username: String, publicKey: Data) throws -> UserRecord {
        try connection.execute("""
            INSERT INTO users (user_id, username, public_key) VALUES (?, ?, ?)
            ON CONFLICT (user_id) DO NOTHING
            """, [.blob(userID), .text(username), .blob(publicKey)])
        guard let user = try user(userID: userID) else {
            throw DatabaseError.unexpectedRowCount(0)
        }
        return user
    }

    func user(userID: Data) throws -> UserRecord? {
        let rows = try connection.query("SELECT id, user_id, username, public_key FROM users WHERE user_id = ?", [.blob(userID)])
        return readUser(rows.first)
    }

    /// User returns the user with username. The match ignores case, because
    /// usernames are stored lowercase.
    func user(username: String) throws -> UserRecord? {
        let rows = try connection.query("SELECT id, user_id, username, public_key FROM users WHERE username = ?", [.text(username.lowercased())])
        return readUser(rows.first)
    }

    func user(id: Int64) throws -> UserRecord? {
        let rows = try connection.query("SELECT id, user_id, username, public_key FROM users WHERE id = ?", [.integer(id)])
        return readUser(rows.first)
    }

    private func readUser(_ row: SQLiteRow?) -> UserRecord? {
        guard let row = row,
              let id = row.integer("id"),
              let userID = row.blob("user_id"),
              let username = row.text("username"),
              let publicKey = row.blob("public_key") else {
            return nil
        }
        return UserRecord(id: id, userID: userID, username: username, publicKey: publicKey)
    }

    // MARK: - Friends

    private let friendSelect = """
        SELECT friends.id AS friend_id, friends.sending_box_id, friends.receiving_box_id,
               users.id AS user_row_id, users.user_id, users.username, users.public_key
        FROM friends JOIN users ON users.id = friends.user_id
        """

    /// Friends returns every friend, in the order they were added.
    func friends() throws -> [FriendRecord] {
        let rows = try connection.query(friendSelect + " ORDER BY friends.id")
        return readFriends(rows)
    }

    /// FriendsToShareWith returns the friends we send our location to.
    func friendsToShareWith() throws -> [FriendRecord] {
        let rows = try connection.query(friendSelect + " WHERE friends.sending_box_id IS NOT NULL ORDER BY friends.id")
        return readFriends(rows)
    }

    func friend(id: Int64) throws -> FriendRecord? {
        let rows = try connection.query(friendSelect + " WHERE friends.id = ?", [.integer(id)])
        return readFriends(rows).first
    }

    func friend(user: UserRecord) throws -> FriendRecord? {
        let rows = try connection.query(friendSelect + " WHERE friends.user_id = ?", [.integer(user.id)])
        return readFriends(rows).first
    }

    /// returns the friend that writes their location in the drop box
    /// boxID. Location packages don't contain sender info, so this function is
    /// used to match a package with the public key to decrypt it
    func friend(receivingBoxID boxID: Data) throws -> FriendRecord? {
        let rows = try connection.query(friendSelect + " WHERE friends.receiving_box_id = ?", [.blob(boxID)])
        return readFriends(rows).first
    }

    private func readFriends(_ rows: [SQLiteRow]) -> [FriendRecord] {
        var friends: [FriendRecord] = []
        for row in rows {
            guard let friendID = row.integer("friend_id"),
                  let userRowID = row.integer("user_row_id"),
                  let userID = row.blob("user_id"),
                  let username = row.text("username"),
                  let publicKey = row.blob("public_key") else {
                continue
            }
            let user = UserRecord(id: userRowID, userID: userID, username: username, publicKey: publicKey)
            friends.append(FriendRecord(id: friendID, user: user, sendingBoxID: row.blob("sending_box_id"), receivingBoxID: row.blob("receiving_box_id")))
        }
        return friends
    }

    private func addFriend(user: UserRecord, sendingBoxID: Data?, receivingBoxID: Data?) throws {
        try connection.execute("INSERT INTO friends (user_id, sending_box_id, receiving_box_id) VALUES (?, ?, ?)",
                               [.integer(user.id), .optionalBlob(sendingBoxID), .optionalBlob(receivingBoxID)])
    }

    /// StartSharing records that we put our location in boxID for user,
    /// creating the friend record if needed.
    func startSharing(with user: UserRecord, boxID: Data) throws {
        if try friend(user: user) == nil {
            try addFriend(user: user, sendingBoxID: boxID, receivingBoxID: nil)
            return
        }
        try connection.execute("UPDATE friends SET sending_box_id = ? WHERE user_id = ?", [.blob(boxID), .integer(user.id)])
        try requireOneChange()
    }

    /// StopSharing records that we no longer send our location to user.
    func stopSharing(with user: UserRecord) throws {
        try connection.execute("UPDATE friends SET sending_box_id = NULL WHERE user_id = ?", [.integer(user.id)])
        try requireOneChange()
    }

    /// SharingGranted records that user puts their location in boxID for us,
    /// creating the friend record if needed.
    func sharingGranted(by user: UserRecord, boxID: Data) throws {
        if try friend(user: user) == nil {
            try addFriend(user: user, sendingBoxID: nil, receivingBoxID: boxID)
            return
        }
        try connection.execute("UPDATE friends SET receiving_box_id = ? WHERE user_id = ?", [.blob(boxID), .integer(user.id)])
        try requireOneChange()
    }

    /// SharingRevoked records that user no longer sends us their location.
    /// The friend record stays.
    func sharingRevoked(by user: UserRecord) throws {
        try connection.execute("UPDATE friends SET receiving_box_id = NULL WHERE user_id = ?", [.integer(user.id)])
    }

    /// RemoveFriend deletes the friend record and the friend's last
    /// location. The user record stays.
    func removeFriend(_ friend: FriendRecord) throws {
        try connection.transaction {
            try connection.execute("DELETE FROM friends WHERE id = ?", [.integer(friend.id)])
            try requireOneChange()
            try connection.execute("DELETE FROM locations WHERE friend_id = ?", [.integer(friend.id)])
        }
    }

    private func requireOneChange() throws {
        let changes = connection.changes()
        if changes != 1 {
            throw DatabaseError.unexpectedRowCount(changes)
        }
    }

    // MARK: - Locations

    /// SetFriendLocation replaces the stored location of a friend. A movement
    /// of "unknown" is stored as NULL.
    func setFriendLocation(_ location: FriendLocation) throws {
        var movement = location.movement
        if movement == MovementType.unknown.rawValue {
            movement = nil
        }
        var batteryLevel: SQLiteValue = .null
        if let level = location.batteryLevel {
            batteryLevel = .integer(Int64(level))
        }
        var batteryCharging: SQLiteValue = .null
        if let charging = location.batteryCharging {
            if charging {
                batteryCharging = .integer(1)
            } else {
                batteryCharging = .integer(0)
            }
        }
        try connection.execute("""
            REPLACE INTO locations (friend_id, latitude, longitude, time, accuracy, speed, bearing, movement, battery_level, battery_charging)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [.integer(location.friendID), .real(location.latitude), .real(location.longitude), .integer(location.time),
             .optionalReal(location.accuracy), .optionalReal(location.speed), .optionalReal(location.bearing),
             .optionalText(movement), batteryLevel, batteryCharging])
    }

    func friendLocation(friendID: Int64) throws -> FriendLocation? {
        let rows = try connection.query("""
            SELECT friend_id, latitude, longitude, time, accuracy, speed, bearing, movement, battery_level, battery_charging
            FROM locations WHERE friend_id = ?
            """, [.integer(friendID)])
        guard let row = rows.first,
              let latitude = row.real("latitude"),
              let longitude = row.real("longitude"),
              let time = row.integer("time") else {
            return nil
        }
        var batteryLevel: Int? = nil
        if let level = row.integer("battery_level") {
            batteryLevel = Int(level)
        }
        var batteryCharging: Bool? = nil
        if let charging = row.integer("battery_charging") {
            batteryCharging = charging != 0
        }
        return FriendLocation(friendID: friendID, latitude: latitude, longitude: longitude, time: time,
                              accuracy: row.real("accuracy"), speed: row.real("speed"), bearing: row.real("bearing"),
                              movement: row.text("movement"), batteryLevel: batteryLevel, batteryCharging: batteryCharging)
    }

    // MARK: - Timed share

    /// AddLimitedShare stores a timed share, replacing any existing one.
    /// There is at most one timed share at a time.
    func addLimitedShare(publicKey: Data, sendingBoxID: Data) throws {
        try connection.transaction {
            try connection.execute("DELETE FROM limited_shares")
            try connection.execute("INSERT INTO limited_shares (public_key, sending_box_id) VALUES (?, ?)", [.blob(publicKey), .blob(sendingBoxID)])
        }
    }

    func limitedShare() throws -> LimitedShare? {
        let rows = try connection.query("SELECT id, public_key, sending_box_id FROM limited_shares LIMIT 1")
        guard let row = rows.first,
              let id = row.integer("id"),
              let publicKey = row.blob("public_key"),
              let sendingBoxID = row.blob("sending_box_id") else {
            return nil
        }
        return LimitedShare(id: id, publicKey: publicKey, sendingBoxID: sendingBoxID)
    }

    func deleteLimitedShares() throws {
        try connection.execute("DELETE FROM limited_shares")
    }

    // MARK: - Task queue

    /// A StoredTask is a row of the tasks table.
    nonisolated struct StoredTask {
        var id: Int64
        var payload: Data
        var attempts: Int
    }

    func addTask(payload: Data) throws {
        try connection.execute("INSERT INTO tasks (payload) VALUES (?)", [.blob(payload)])
    }

    /// NextTask returns the oldest task. Tasks run in the order they were
    /// added, so a task that has to wait (notBefore in the future) holds back
    /// the ones after it; nextTask still returns it, and the caller checks
    /// notBefore.
    func nextTask() throws -> (task: StoredTask, notBefore: Int64)? {
        let rows = try connection.query("SELECT id, payload, attempts, not_before FROM tasks ORDER BY id LIMIT 1")
        guard let row = rows.first,
              let id = row.integer("id"),
              let payload = row.blob("payload"),
              let attempts = row.integer("attempts"),
              let notBefore = row.integer("not_before") else {
            return nil
        }
        return (StoredTask(id: id, payload: payload, attempts: Int(attempts)), notBefore)
    }

    /// DeferTask records a failed attempt and the earliest time (milliseconds
    /// since 1970) to try the task again.
    func deferTask(id: Int64, attempts: Int, notBefore: Int64) throws {
        try connection.execute("UPDATE tasks SET attempts = ?, not_before = ? WHERE id = ?", [.integer(Int64(attempts)), .integer(notBefore), .integer(id)])
    }

    /// ClearTaskDelays makes every task ready to send at once, for when the
    /// network is known to work again. Their attempt counts are kept.
    func clearTaskDelays() throws {
        try connection.execute("UPDATE tasks SET not_before = 0")
    }

    func deleteTask(id: Int64) throws {
        try connection.execute("DELETE FROM tasks WHERE id = ?", [.integer(id)])
    }

    func taskCount() throws -> Int {
        let rows = try connection.query("SELECT COUNT(*) AS count FROM tasks")
        guard let first = rows.first, let count = first.integer("count") else {
            return 0
        }
        return Int(count)
    }

    func deleteAllTasks() throws {
        try connection.execute("DELETE FROM tasks")
    }

    // MARK: - All data

    /// DeleteAllData empties every table except the task queue. It is used
    /// at logout and before a restore.
    func deleteAllData() throws {
        try connection.transaction {
            try deleteAllRows()
        }
    }

    private func deleteAllRows() throws {
        try connection.execute("DELETE FROM friends")
        try connection.execute("DELETE FROM locations")
        try connection.execute("DELETE FROM users")
        try connection.execute("DELETE FROM limited_shares")
    }

    /// Snapshot returns the backup of every user and friend in this database.
    /// Locations and the timed share aren't included.
    func snapshot(avatar: Data?, timestampMillis: Int64) throws -> Snapshot {
        var snapshot = Snapshot(friends: [], users: [], avatar: avatar, schemaVersion: Snapshot.currentSchemaVersion, timestamp: timestampMillis)

        let userRows = try connection.query("SELECT id, user_id, username, public_key FROM users ORDER BY id")
        for row in userRows {
            if let user = readUser(row) {
                snapshot.users.append(Snapshot.User(userID: user.userID, publicKey: user.publicKey, username: user.username))
            }
        }
        for friend in try friends() {
            snapshot.friends.append(Snapshot.Friend(userID: friend.user.userID, sendingBoxID: friend.sendingBoxID, receivingBoxID: friend.receivingBoxID))
        }
        return snapshot
    }

    /// Restore replaces all data with the contents of snapshot.
    ///
    /// It fails with DatabaseError.snapshotFromNewerVersion when the
    /// snapshot's schema is newer than this app understands, and with
    /// DatabaseError.friendWithoutUser when a friend has no matching user.
    /// On failure, the database is unchanged.
    ///
    /// The snapshot's avatar isn't stored here; the caller saves it.
    func restore(_ snapshot: Snapshot) throws {
        if snapshot.schemaVersion > Snapshot.currentSchemaVersion {
            throw DatabaseError.snapshotFromNewerVersion(snapshot.schemaVersion)
        }

        try connection.transaction {
            try deleteAllRows()
            for user in snapshot.users {
                _ = try addUser(userID: user.userID, username: user.username, publicKey: user.publicKey)
            }
            for friend in snapshot.friends {
                guard let friendUser = try user(userID: friend.userID) else {
                    throw DatabaseError.friendWithoutUser
                }
                try addFriend(user: friendUser, sendingBoxID: friend.sendingBoxID, receivingBoxID: friend.receivingBoxID)
            }
        }
    }
}
