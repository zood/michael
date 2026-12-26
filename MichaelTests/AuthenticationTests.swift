import XCTest
@testable import Michael

/// Offline checks of registration, the username rules and the account
/// store. IntegrationTests covers login against the server.
@MainActor
final class AuthenticationTests: XCTestCase {
    override func setUp() async throws {
        try Sodium.initialize()
    }

    func testNewUserUnwrapsWithPassword() async throws {
        let user = try await AuthenticationManager.makeNewUser(username: "zoodtest", password: "pässword", email: "  ")
        XCTAssertEqual(user.passwordHashAlgorithm, "argon2id13")
        XCTAssertEqual(user.passwordHashOperationsLimit, 30)
        XCTAssertEqual(user.passwordHashMemoryLimit, 67108864)
        XCTAssertEqual(user.passwordSalt.count, 16)
        XCTAssertNil(user.email, "a blank email is omitted")

        // Do what login does with the values oscar would echo back.
        let challengeUser = AuthenticationChallenge.User(publicKey: user.publicKey,
                                                         wrappedSecretKey: user.wrappedSecretKey,
                                                         wrappedSecretKeyNonce: user.wrappedSecretKeyNonce,
                                                         passwordSalt: user.passwordSalt,
                                                         passwordHashAlgorithm: user.passwordHashAlgorithm,
                                                         passwordHashOperationsLimit: user.passwordHashOperationsLimit,
                                                         passwordHashMemoryLimit: user.passwordHashMemoryLimit)
        let config = try AuthenticationManager.hashConfig(for: challengeUser)
        let key = try await AuthenticationManager.stretchPasswordConcurrently("pässword", salt: user.passwordSalt, config: config)
        let secretKey = try Sodium.symmetricKeyDecrypt(cipherText: user.wrappedSecretKey, nonce: user.wrappedSecretKeyNonce, key: key)
        XCTAssertEqual(secretKey.count, 32)
        let symmetricKey = try Sodium.symmetricKeyDecrypt(cipherText: user.wrappedSymmetricKey, nonce: user.wrappedSymmetricKeyNonce, key: key)
        XCTAssertEqual(symmetricKey.count, 32)

        // The secret key belongs to the public key. A message to ourselves
        // decrypts.
        let boxed = try Sodium.publicKeyEncrypt(message: Data("hi".utf8), receiverPublicKey: user.publicKey, senderSecretKey: secretKey)
        XCTAssertEqual(try Sodium.publicKeyDecrypt(cipherText: boxed.cipherText, nonce: boxed.nonce, senderPublicKey: user.publicKey, receiverSecretKey: secretKey), Data("hi".utf8))

        let wrongKey = try await AuthenticationManager.stretchPasswordConcurrently("password", salt: user.passwordSalt, config: config)
        XCTAssertThrowsError(try Sodium.symmetricKeyDecrypt(cipherText: user.wrappedSecretKey, nonce: user.wrappedSecretKeyNonce, key: wrongKey))
    }

    func testHashConfigUsesServerParameters() throws {
        var user = AuthenticationChallenge.User(publicKey: Data(), wrappedSecretKey: Data(), wrappedSecretKeyNonce: Data(), passwordSalt: Data(),
                                                passwordHashAlgorithm: "argon2i13", passwordHashOperationsLimit: 40, passwordHashMemoryLimit: 33554432)
        XCTAssertEqual(try AuthenticationManager.hashConfig(for: user), HashConfig(algorithm: .argon2i13, operationsLimit: 40, memoryLimit: 33554432))

        user.passwordHashAlgorithm = "scrypt"
        XCTAssertThrowsError(try AuthenticationManager.hashConfig(for: user)) { error in
            XCTAssertEqual(error as? AuthenticationError, AuthenticationError.unknownPasswordHashAlgorithm("scrypt"))
        }

        user.passwordHashAlgorithm = "argon2id13"
        user.passwordHashOperationsLimit = -1
        XCTAssertThrowsError(try AuthenticationManager.hashConfig(for: user))
    }

    func testUsernameRules() {
        XCTAssertEqual(AuthenticationManager.normalizedUsername("  Alice99 \n"), "alice99")
        XCTAssertTrue(AuthenticationManager.isValidUsername("alice"))
        XCTAssertTrue(AuthenticationManager.isValidUsername("a1b2c3"))
        XCTAssertFalse(AuthenticationManager.isValidUsername("abcd"))
        XCTAssertTrue(AuthenticationManager.isValidUsername(String(repeating: "a", count: 32)))
        XCTAssertFalse(AuthenticationManager.isValidUsername(String(repeating: "a", count: 33)))
        XCTAssertFalse(AuthenticationManager.isValidUsername("alice_99"))
        XCTAssertFalse(AuthenticationManager.isValidUsername("alicé"))
        XCTAssertFalse(AuthenticationManager.isValidUsername("Alice"), "callers normalize first")
    }

    func testAccountStore() throws {
        let store = temporaryAccountStore()
        try store.delete()
        XCTAssertNil(try store.load())

        let account = Account(userID: Data(repeating: 1, count: 16), username: "alice", accessToken: "token",
                              publicKey: Data(repeating: 2, count: 32), secretKey: Data(repeating: 3, count: 32),
                              passwordSalt: Data(repeating: 4, count: 16), symmetricKey: Data(repeating: 5, count: 32))
        try store.save(account)
        XCTAssertEqual(try store.load(), account)

        var replaced = account
        replaced.accessToken = "new token"
        try store.save(replaced)
        XCTAssertEqual(try store.load(), replaced)

        try store.delete()
        XCTAssertNil(try store.load())
    }
}
