import Foundation

/// An Account holds the signed-in user's identity and secrets.
nonisolated struct Account: Codable, Equatable {
    var userID: Data
    var username: String        // lowercase
    var accessToken: String
    var publicKey: Data
    var secretKey: Data
    var passwordSalt: Data
    var symmetricKey: Data      // encrypts the backup

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case username = "username"
        case accessToken = "access_token"
        case publicKey = "public_key"
        case secretKey = "secret_key"
        case passwordSalt = "password_salt"
        case symmetricKey = "symmetric_key"
    }
}

/// AccountStore keeps the Account in a file.
///
/// The secrets never leave the device. The file is in a directory excluded
/// from device and iCloud backups (Storage), and it isn't stored in the
/// Keychain, whose contents are included in backups. The file uses the
/// data protection class that makes it readable once the device has been
/// unlocked after a restart, so background work can use it while the
/// device is locked.
nonisolated struct AccountStore {
    var fileURL: URL

    /// App returns the store the app uses.
    static func app() throws -> AccountStore {
        return AccountStore(fileURL: try Storage.baseDirectory().appendingPathComponent("account.json"))
    }

    /// Load returns the stored account, or nil when no one is signed in.
    func load() throws -> Account? {
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            return nil
        }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode(Account.self, from: data)
    }

    /// IsSignedIn reports whether accessToken is the stored account's.
    func isSignedIn(accessToken: String) -> Bool {
        do {
            guard let account = try load() else {
                return false
            }
            return account.accessToken == accessToken
        } catch {
            return false
        }
    }

    /// Save stores account, replacing any stored account.
    func save(_ account: Account) throws {
        let data = try JSONEncoder().encode(account)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])

        // The directory is already excluded from backups. The file is marked
        // too, in case it is ever stored somewhere else.
        var url = fileURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    /// Delete removes the stored account. It succeeds when there is none.
    func delete() throws {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }
}
