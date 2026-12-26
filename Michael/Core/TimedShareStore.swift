import Foundation

/// A TimedShare is a running timed share. Anyone with the link can watch
/// the user's location until endMillis.
///
/// The location is encrypted to publicKey and dropped in boxID. The link
/// carries the matching secretKey, so the web viewer (Lucille) can decrypt
/// it without an account.
nonisolated struct TimedShare: Codable, Equatable {
    var publicKey: Data
    var secretKey: Data
    var boxID: Data
    var startMillis: Int64      // when the current duration started (start or last +/-)
    var endMillis: Int64

    enum CodingKeys: String, CodingKey {
        case publicKey = "public_key"
        case secretKey = "secret_key"
        case boxID = "box_id"
        case startMillis = "start_millis"
        case endMillis = "end_millis"
    }

    /// Link returns the URL to send, in george's format:
    /// https://locationshare.zood.xyz/#u=<username>&k=<hex secret key>&b=<hex box id>&i=<hex user id>
    func link(username: String, userID: Data) -> String {
        return "https://locationshare.zood.xyz/#u=\(username)&k=\(Hex.encode(secretKey))&b=\(Hex.encode(boxID))&i=\(Hex.encode(userID))"
    }

    /// New returns a share with a new key pair and drop box, lasting
    /// durationMillis from nowMillis.
    static func new(nowMillis: Int64, durationMillis: Int64) -> TimedShare {
        let keyPair = Sodium.generateKeyPair()
        return TimedShare(publicKey: keyPair.publicKey, secretKey: keyPair.secretKey,
                          boxID: Sodium.randomBytes(count: Constants.dropBoxIDLength),
                          startMillis: nowMillis, endMillis: nowMillis + durationMillis)
    }

    /// AddedTime returns the time the + button adds. It adds 5 minutes under
    /// 20 minutes left, 10 minutes under an hour, and an hour otherwise.
    static func addedTime(remainingMillis: Int64) -> Int64 {
        let minute: Int64 = 60_000
        if remainingMillis < 20 * minute {
            return 5 * minute
        }
        if remainingMillis < 60 * minute {
            return 10 * minute
        }
        return 60 * minute
    }

    /// RemovedTime returns the time the - button removes, or nil when the
    /// share should stop instead (a minute or less left).
    static func removedTime(remainingMillis: Int64) -> Int64? {
        let minute: Int64 = 60_000
        if remainingMillis <= minute {
            return nil
        }
        if remainingMillis > 120 * minute {
            return 60 * minute
        }
        if remainingMillis > 60 * minute {
            return 30 * minute
        }
        if remainingMillis > 20 * minute {
            return 10 * minute
        }
        if remainingMillis > 10 * minute {
            return 5 * minute
        }
        return minute
    }
}

/// TimedShareStore keeps the running TimedShare in a file next to the
/// account, so a share survives the app being closed and restarted. Like
/// the account, the file is excluded from backups.
nonisolated struct TimedShareStore {
    var fileURL: URL

    static func app() throws -> TimedShareStore {
        return TimedShareStore(fileURL: try Storage.baseDirectory().appendingPathComponent("timed-share.json"))
    }

    func load() throws -> TimedShare? {
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            return nil
        }
        return try JSONDecoder().decode(TimedShare.self, from: Data(contentsOf: fileURL))
    }

    func save(_ share: TimedShare) throws {
        let data = try JSONEncoder().encode(share)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func delete() throws {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }
}
