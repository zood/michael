import Foundation

/// A Snapshot is the backup of an account's friends and users, stored on
/// oscar (PUT/GET /1/users/me/backup) encrypted with the account's symmetric
/// key. It is restored at login.
///
/// The JSON form matches george's io.pijun.george.database.Snapshot, so a
/// backup written by either app restores in the other.
nonisolated struct Snapshot: Codable {
    nonisolated struct Friend: Codable, Equatable {
        var userID: Data
        var sendingBoxID: Data?
        var receivingBoxID: Data?

        enum CodingKeys: String, CodingKey {
            case userID = "user_id"
            case sendingBoxID = "sending_box_id"
            case receivingBoxID = "receiving_box_id"
        }
    }

    nonisolated struct User: Codable, Equatable {
        var userID: Data
        var publicKey: Data
        var username: String

        enum CodingKeys: String, CodingKey {
            case userID = "user_id"
            case publicKey = "public_key"
            case username = "username"
        }
    }

    /// The currentSchemaVersion is the snapshot format this app writes and
    /// the newest it can restore. george writes 1 and refuses anything newer.
    static let currentSchemaVersion = 1

    var friends: [Friend]
    var users: [User]
    var avatar: Data?           // JPEG of the account's own avatar
    var schemaVersion: Int
    var timestamp: Int64        // milliseconds since 1970

    enum CodingKeys: String, CodingKey {
        case friends = "friends"
        case users = "users"
        case avatar = "avatar"
        case schemaVersion = "schema_version"
        case timestamp = "timestamp"
    }

    init(friends: [Friend], users: [User], avatar: Data?, schemaVersion: Int, timestamp: Int64) {
        self.friends = friends
        self.users = users
        self.avatar = avatar
        self.schemaVersion = schemaVersion
        self.timestamp = timestamp
    }

    // A missing friends or users list reads as empty, and missing numbers
    // read as 0, which is how Gson reads george's Snapshot class.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        friends = try container.decodeIfPresent([Friend].self, forKey: .friends) ?? []
        users = try container.decodeIfPresent([User].self, forKey: .users) ?? []
        avatar = try container.decodeIfPresent(Data.self, forKey: .avatar)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
        timestamp = try container.decodeIfPresent(Int64.self, forKey: .timestamp) ?? 0
    }

    /// Encrypt returns the snapshot's JSON encrypted with the account's
    /// symmetric key, in the form PUT /1/users/me/backup expects.
    func encrypt(symmetricKey: Data) throws -> EncryptedData {
        let json = try WireJSON.encoder().encode(self)
        return try Sodium.symmetricKeyEncrypt(message: json, key: symmetricKey)
    }

    /// Decrypt returns the snapshot held in a backup from
    /// GET /1/users/me/backup.
    static func decrypt(_ backup: EncryptedData, symmetricKey: Data) throws -> Snapshot {
        let json = try Sodium.symmetricKeyDecrypt(cipherText: backup.cipherText, nonce: backup.nonce, key: symmetricKey)
        return try WireJSON.decoder().decode(Snapshot.self, from: json)
    }
}
