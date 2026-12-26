import Foundation

/// AuthenticationError reports why registration or login failed.
nonisolated enum AuthenticationError: Error, Equatable {
    case userNotFound
    /// The password didn't decrypt the account's secret key. It can also
    /// mean the username belongs to a different account than intended.
    case incorrectPassword
    case usernameNotAvailable
    case unknownPasswordHashAlgorithm(String)
    case invalidPasswordHashParameters
    case network(URLError.Code)
    /// The server returned an error or a response in an unexpected format.
    case server(String)
    /// The server rejected the encrypted challenge.
    case challengeFailed
    case symmetricKeyDecryptionFailed
    case backupDecryptionFailed
    case backupParsingFailed
    /// The backup was written by a newer version of Zood.
    case outdatedClient
    case restoreFailed
}

/// A LoginResult holds the signed-in account and the avatar restored from
/// the account's backup, if the backup had one.
nonisolated struct LoginResult {
    var account: Account
    var avatar: Data?
}

/// AuthenticationManager registers accounts and signs users in and out.
///
/// The key derivation uses exactly the parameters oscar stored for the
/// account.
final class AuthenticationManager {
    private let database: Database
    private let accountStore: AccountStore
    private let server: ServerConfig

    init(database: Database, accountStore: AccountStore, server: ServerConfig = ServerConfig.production) {
        self.database = database
        self.accountStore = accountStore
        self.server = server
    }

    /// NormalizedUsername returns username the way it is sent to oscar and
    /// stored, without surrounding whitespace and in lowercase. oscar
    /// lowercases usernames too.
    static func normalizedUsername(_ username: String) -> String {
        return username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// IsValidUsername reports whether username (already normalized) can be
    /// registered, which requires 5 to 32 characters, all a-z or 0-9.
    static func isValidUsername(_ username: String) -> Bool {
        if username.count < 5 || username.count > Constants.maximumUsernameLength {
            return false
        }
        for scalar in username.unicodeScalars {
            let isLetter = scalar >= "a" && scalar <= "z"
            let isDigit = scalar >= "0" && scalar <= "9"
            if !isLetter && !isDigit {
                return false
            }
        }
        return true
    }

    // MARK: - Registration

    /// Register creates an account on oscar and then signs in to it.
    ///
    /// Creating the account can fail with the account created anyway. The
    /// response can be lost after oscar made it, and trying again then finds
    /// the username taken. After a network error or a taken username,
    /// Register signs in with the same username and password; if that works,
    /// the account is the user's own. Otherwise the original error stands.
    func register(username rawUsername: String, password: String, email: String?) async throws -> LoginResult {
        let username = AuthenticationManager.normalizedUsername(rawUsername)
        let newUser = try await AuthenticationManager.makeNewUser(username: username, password: password, email: email)

        let client = OscarClient(accessToken: nil, server: server)
        do {
            _ = try await client.createUser(newUser)
        } catch let error as OscarError {
            var failure = AuthenticationManager.authenticationError(error)
            if error.code == OscarErrorCode.usernameNotAvailable {
                failure = AuthenticationError.usernameNotAvailable
            }
            if !AuthenticationManager.mayHaveCreatedAccount(failure) {
                throw failure
            }
            do {
                return try await logIn(username: username, password: password)
            } catch {
                throw failure
            }
        }
        return try await logIn(username: username, password: password)
    }

    /// MayHaveCreatedAccount reports whether creating an account that failed
    /// with error might still have created it.
    private static func mayHaveCreatedAccount(_ error: AuthenticationError) -> Bool {
        switch error {
        case .network, .usernameNotAvailable:
            return true
        default:
            return false
        }
    }

    /// MakeNewUser creates the keys for a new account and returns the body
    /// of the registration request.
    ///
    /// The account's secret key and a new random symmetric key are both
    /// encrypted with a key derived from the password, so oscar stores them
    /// without being able to read them.
    static func makeNewUser(username: String, password: String, email: String?) async throws -> NewUser {
        let keyPair = Sodium.generateKeyPair()
        let salt = Sodium.passwordSalt()
        let config = HashConfig.zoodSensitive
        let passwordKey = try await stretchPasswordConcurrently(password, salt: salt, config: config)

        let symmetricKey = Sodium.randomBytes(count: Sodium.symmetricKeyLength)
        let wrappedSymmetricKey = try Sodium.symmetricKeyEncrypt(message: symmetricKey, key: passwordKey)
        let wrappedSecretKey = try Sodium.symmetricKeyEncrypt(message: keyPair.secretKey, key: passwordKey)

        var trimmedEmail: String? = nil
        if let email = email {
            let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                trimmedEmail = trimmed
            }
        }

        return NewUser(username: username,
                       passwordSalt: salt,
                       passwordHashAlgorithm: config.algorithm.rawValue,
                       passwordHashOperationsLimit: Int64(config.operationsLimit),
                       passwordHashMemoryLimit: Int64(config.memoryLimit),
                       publicKey: keyPair.publicKey,
                       wrappedSecretKey: wrappedSecretKey.cipherText,
                       wrappedSecretKeyNonce: wrappedSecretKey.nonce,
                       wrappedSymmetricKey: wrappedSymmetricKey.cipherText,
                       wrappedSymmetricKeyNonce: wrappedSymmetricKey.nonce,
                       email: trimmedEmail)
    }

    // MARK: - Login

    /// LogIn signs in, restores the account's backup into the database, and
    /// stores the account in the AccountStore.
    ///
    /// Nothing is stored unless every step succeeds. A failed restore leaves
    /// the database unchanged.
    func logIn(username rawUsername: String, password: String) async throws -> LoginResult {
        do {
            return try await logInOnce(username: rawUsername, password: password)
        } catch AuthenticationError.challengeFailed {
            // oscar keeps one challenge per account, for two minutes, and
            // another sign-in to the account replaces it.
            return try await logInOnce(username: rawUsername, password: password)
        }
    }

    private func logInOnce(username rawUsername: String, password: String) async throws -> LoginResult {
        let username = AuthenticationManager.normalizedUsername(rawUsername)
        let client = OscarClient(accessToken: nil, server: server)

        let challenge: AuthenticationChallenge
        do {
            challenge = try await client.authenticationChallenge(username: username)
        } catch let error as OscarError {
            if error.code == OscarErrorCode.userNotFound {
                throw AuthenticationError.userNotFound
            }
            throw AuthenticationManager.authenticationError(error)
        }

        let config = try AuthenticationManager.hashConfig(for: challenge.user)
        let passwordKey: Data
        do {
            passwordKey = try await AuthenticationManager.stretchPasswordConcurrently(password, salt: challenge.user.passwordSalt, config: config)
        } catch {
            throw AuthenticationError.invalidPasswordHashParameters
        }

        let secretKey: Data
        do {
            secretKey = try Sodium.symmetricKeyDecrypt(cipherText: challenge.user.wrappedSecretKey, nonce: challenge.user.wrappedSecretKeyNonce, key: passwordKey)
        } catch {
            throw AuthenticationError.incorrectPassword
        }

        // The server's public key is fetched for every login.
        let serverPublicKey: Data
        let finished: FinishedAuthenticationChallenge
        do {
            serverPublicKey = try await client.serverPublicKey()
            finished = FinishedAuthenticationChallenge(
                challenge: try Sodium.publicKeyEncrypt(message: challenge.challenge, receiverPublicKey: serverPublicKey, senderSecretKey: secretKey),
                creationDate: try Sodium.publicKeyEncrypt(message: challenge.creationDate, receiverPublicKey: serverPublicKey, senderSecretKey: secretKey))
        } catch let error as OscarError {
            throw AuthenticationManager.authenticationError(error)
        } catch {
            throw AuthenticationError.server("invalid server public key")
        }

        let login: LoginResponse
        do {
            login = try await client.completeAuthenticationChallenge(username: username, finished)
        } catch let error as OscarError {
            if case .network(let urlError) = error {
                throw AuthenticationError.network(urlError.code)
            }
            throw AuthenticationError.challengeFailed
        }

        let symmetricKey: Data
        do {
            symmetricKey = try Sodium.symmetricKeyDecrypt(cipherText: login.wrappedSymmetricKey, nonce: login.wrappedSymmetricKeyNonce, key: passwordKey)
        } catch {
            throw AuthenticationError.symmetricKeyDecryptionFailed
        }

        let avatar = try await restoreBackup(client: OscarClient(accessToken: login.accessToken, server: server), symmetricKey: symmetricKey)

        let account = Account(userID: login.id,
                              username: username,
                              accessToken: login.accessToken,
                              publicKey: challenge.user.publicKey,
                              secretKey: secretKey,
                              passwordSalt: challenge.user.passwordSalt,
                              symmetricKey: symmetricKey)
        try accountStore.save(account)
        return LoginResult(account: account, avatar: avatar)
    }

    /// RestoreBackup downloads the account's backup and restores it into the
    /// database, returning the backed-up avatar. An account with no backup
    /// (new, or never changed) is not an error.
    private func restoreBackup(client: OscarClient, symmetricKey: Data) async throws -> Data? {
        let backup: EncryptedData
        do {
            backup = try await client.backup()
        } catch let error as OscarError {
            if error.code == OscarErrorCode.backupNotFound {
                try database.deleteAllData()
                return nil
            }
            throw AuthenticationManager.authenticationError(error)
        }

        let json: Data
        do {
            json = try Sodium.symmetricKeyDecrypt(cipherText: backup.cipherText, nonce: backup.nonce, key: symmetricKey)
        } catch {
            throw AuthenticationError.backupDecryptionFailed
        }

        let snapshot: Snapshot
        do {
            snapshot = try WireJSON.decoder().decode(Snapshot.self, from: json)
        } catch {
            throw AuthenticationError.backupParsingFailed
        }
        if snapshot.schemaVersion > Snapshot.currentSchemaVersion {
            throw AuthenticationError.outdatedClient
        }

        do {
            try database.restore(snapshot)
        } catch {
            throw AuthenticationError.restoreFailed
        }
        return snapshot.avatar
    }

    // MARK: - Logout

    /// LogOut deletes the account from the AccountStore and all local data.
    func logOut() throws {
        var firstError: Error?
        do {
            try accountStore.delete()
        } catch {
            firstError = error
        }
        do {
            try database.deleteAllData()
        } catch {
            if firstError == nil {
                firstError = error
            }
        }
        if let firstError = firstError {
            throw firstError
        }
    }

    // MARK: - Helpers

    /// HashConfig returns the password hashing parameters stored for the
    /// account, unchanged. Substituting local defaults would lock out any
    /// account registered with different parameters.
    static func hashConfig(for user: AuthenticationChallenge.User) throws -> HashConfig {
        guard let algorithm = HashAlgorithm(rawValue: user.passwordHashAlgorithm) else {
            throw AuthenticationError.unknownPasswordHashAlgorithm(user.passwordHashAlgorithm)
        }
        if user.passwordHashOperationsLimit <= 0 || user.passwordHashMemoryLimit <= 0 {
            throw AuthenticationError.invalidPasswordHashParameters
        }
        return HashConfig(algorithm: algorithm,
                          operationsLimit: UInt64(user.passwordHashOperationsLimit),
                          memoryLimit: Int(user.passwordHashMemoryLimit))
    }

    /// StretchPasswordConcurrently runs Sodium.stretchPassword off the main
    /// actor; it takes about a second of CPU time.
    @concurrent
    nonisolated static func stretchPasswordConcurrently(_ password: String, salt: Data, config: HashConfig) async throws -> Data {
        return try Sodium.stretchPassword(password, salt: salt, config: config)
    }

    private static func authenticationError(_ error: OscarError) -> AuthenticationError {
        switch error {
        case .network(let urlError):
            return AuthenticationError.network(urlError.code)
        case .server(let status, let response):
            if let response = response {
                return AuthenticationError.server(response.message)
            }
            return AuthenticationError.server("HTTP status \(status)")
        case .invalidResponse(let message):
            return AuthenticationError.server(message)
        }
    }
}
