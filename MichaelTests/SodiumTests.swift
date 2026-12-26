import XCTest
@testable import Michael

/// KnownAnswers is the format of Fixtures/sodium-kat.json, whose values
/// were made with libsodium's C library directly. All binary values are hex.
private struct KnownAnswers: Decodable {
    struct PasswordHash: Decodable {
        var name: String
        var password: String
        var salt: String
        var algorithm: Int
        var operationsLimit: UInt64
        var memoryLimit: Int
        var key: String

        enum CodingKeys: String, CodingKey {
            case name = "name"
            case password = "password"
            case salt = "salt"
            case algorithm = "algorithm"
            case operationsLimit = "operations_limit"
            case memoryLimit = "memory_limit"
            case key = "key"
        }
    }

    struct SecretBox: Decodable {
        var key: String
        var nonce: String
        var message: String
        var cipherText: String

        enum CodingKeys: String, CodingKey {
            case key = "key"
            case nonce = "nonce"
            case message = "message"
            case cipherText = "cipher_text"
        }
    }

    struct Box: Decodable {
        var senderPublicKey: String
        var senderSecretKey: String
        var receiverPublicKey: String
        var receiverSecretKey: String
        var nonce: String
        var message: String
        var cipherText: String

        enum CodingKeys: String, CodingKey {
            case senderPublicKey = "sender_public_key"
            case senderSecretKey = "sender_secret_key"
            case receiverPublicKey = "receiver_public_key"
            case receiverSecretKey = "receiver_secret_key"
            case nonce = "nonce"
            case message = "message"
            case cipherText = "cipher_text"
        }
    }

    var libsodiumVersion: String
    var passwordHashes: [PasswordHash]
    var secretBox: SecretBox
    var box: Box

    enum CodingKeys: String, CodingKey {
        case libsodiumVersion = "libsodium_version"
        case passwordHashes = "pwhash"
        case secretBox = "secretbox"
        case box = "box"
    }
}

final class SodiumTests: XCTestCase {
    private var answers: KnownAnswers!

    override func setUpWithError() throws {
        try Sodium.initialize()
        let url = try XCTUnwrap(Bundle(for: SodiumTests.self).url(forResource: "sodium-kat", withExtension: "json"))
        answers = try JSONDecoder().decode(KnownAnswers.self, from: Data(contentsOf: url))
    }

    private func hex(_ string: String) throws -> Data {
        return try XCTUnwrap(Hex.decode(string), "invalid hex: \(string)")
    }

    func testPasswordHashKnownAnswers() throws {
        XCTAssertEqual(answers.passwordHashes.count, 4)
        for vector in answers.passwordHashes {
            var algorithm = HashAlgorithm.argon2id13
            if vector.algorithm == 1 {
                algorithm = HashAlgorithm.argon2i13
            }
            let config = HashConfig(algorithm: algorithm, operationsLimit: vector.operationsLimit, memoryLimit: vector.memoryLimit)

            // The password goes through a String, as it does when a user
            // types it, to check that no normalization happens on the way to
            // the UTF-8 bytes.
            let password = String(decoding: try hex(vector.password), as: UTF8.self)
            XCTAssertEqual(Data(password.utf8), try hex(vector.password), vector.name)

            let key = try Sodium.stretchPassword(password, salt: try hex(vector.salt), config: config)
            XCTAssertEqual(Hex.encode(key), vector.key, vector.name)
        }
    }

    func testZoodSensitiveMatchesProductionAccounts() {
        // Every production account uses these parameters.
        XCTAssertEqual(HashConfig.zoodSensitive.algorithm.rawValue, "argon2id13")
        XCTAssertEqual(HashConfig.zoodSensitive.operationsLimit, 30)
        XCTAssertEqual(HashConfig.zoodSensitive.memoryLimit, 67108864)
        XCTAssertEqual(Sodium.passwordSaltLength, 16)
    }

    func testSecretBoxKnownAnswer() throws {
        let vector = answers.secretBox
        let cipherText = try Sodium.symmetricKeyEncrypt(message: try hex(vector.message), nonce: try hex(vector.nonce), key: try hex(vector.key))
        XCTAssertEqual(Hex.encode(cipherText), vector.cipherText)

        let message = try Sodium.symmetricKeyDecrypt(cipherText: try hex(vector.cipherText), nonce: try hex(vector.nonce), key: try hex(vector.key))
        XCTAssertEqual(Hex.encode(message), vector.message)
    }

    func testBoxKnownAnswer() throws {
        let vector = answers.box
        let cipherText = try Sodium.publicKeyEncrypt(message: try hex(vector.message), nonce: try hex(vector.nonce), receiverPublicKey: try hex(vector.receiverPublicKey), senderSecretKey: try hex(vector.senderSecretKey))
        XCTAssertEqual(Hex.encode(cipherText), vector.cipherText)

        let message = try Sodium.publicKeyDecrypt(cipherText: try hex(vector.cipherText), nonce: try hex(vector.nonce), senderPublicKey: try hex(vector.senderPublicKey), receiverSecretKey: try hex(vector.receiverSecretKey))
        XCTAssertEqual(Hex.encode(message), vector.message)
    }

    func testSymmetricRoundTrip() throws {
        let key = Sodium.randomBytes(count: Sodium.symmetricKeyLength)
        let message = Data("hello zood".utf8)
        let encrypted = try Sodium.symmetricKeyEncrypt(message: message, key: key)
        XCTAssertEqual(encrypted.nonce.count, 24)
        XCTAssertEqual(encrypted.cipherText.count, message.count + 16)

        let decrypted = try Sodium.symmetricKeyDecrypt(cipherText: encrypted.cipherText, nonce: encrypted.nonce, key: key)
        XCTAssertEqual(decrypted, message)

        let otherKey = Sodium.randomBytes(count: Sodium.symmetricKeyLength)
        XCTAssertThrowsError(try Sodium.symmetricKeyDecrypt(cipherText: encrypted.cipherText, nonce: encrypted.nonce, key: otherKey))
    }

    func testPublicKeyRoundTrip() throws {
        let sender = Sodium.generateKeyPair()
        let receiver = Sodium.generateKeyPair()
        XCTAssertEqual(sender.publicKey.count, 32)
        XCTAssertEqual(sender.secretKey.count, 32)

        let message = Data("{\"type\":\"location_update_request\"}".utf8)
        let encrypted = try Sodium.publicKeyEncrypt(message: message, receiverPublicKey: receiver.publicKey, senderSecretKey: sender.secretKey)
        let decrypted = try Sodium.publicKeyDecrypt(cipherText: encrypted.cipherText, nonce: encrypted.nonce, senderPublicKey: sender.publicKey, receiverSecretKey: receiver.secretKey)
        XCTAssertEqual(decrypted, message)

        // A message to yourself, such as device_info.
        let toSelf = try Sodium.publicKeyEncrypt(message: message, receiverPublicKey: sender.publicKey, senderSecretKey: sender.secretKey)
        let fromSelf = try Sodium.publicKeyDecrypt(cipherText: toSelf.cipherText, nonce: toSelf.nonce, senderPublicKey: sender.publicKey, receiverSecretKey: sender.secretKey)
        XCTAssertEqual(fromSelf, message)
    }

    func testDecryptRejectsEmptyMessages() throws {
        // george's sodium.c rejects a cipher text that holds an empty message.
        let key = Sodium.randomBytes(count: Sodium.symmetricKeyLength)
        let encrypted = try Sodium.symmetricKeyEncrypt(message: Data(), key: key)
        XCTAssertThrowsError(try Sodium.symmetricKeyDecrypt(cipherText: encrypted.cipherText, nonce: encrypted.nonce, key: key)) { error in
            XCTAssertEqual(error as? SodiumError, SodiumError.cipherTextTooShort)
        }

        let pair = Sodium.generateKeyPair()
        let boxed = try Sodium.publicKeyEncrypt(message: Data(), receiverPublicKey: pair.publicKey, senderSecretKey: pair.secretKey)
        XCTAssertThrowsError(try Sodium.publicKeyDecrypt(cipherText: boxed.cipherText, nonce: boxed.nonce, senderPublicKey: pair.publicKey, receiverSecretKey: pair.secretKey)) { error in
            XCTAssertEqual(error as? SodiumError, SodiumError.cipherTextTooShort)
        }
    }

    func testRejectsWrongLengths() {
        let key = Sodium.randomBytes(count: Sodium.symmetricKeyLength)
        let nonce = Sodium.randomBytes(count: Sodium.symmetricNonceLength)
        let message = Data("x".utf8)

        XCTAssertThrowsError(try Sodium.symmetricKeyEncrypt(message: message, nonce: nonce, key: Data(count: 31)))
        XCTAssertThrowsError(try Sodium.symmetricKeyEncrypt(message: message, nonce: Data(count: 23), key: key))
        XCTAssertThrowsError(try Sodium.symmetricKeyDecrypt(cipherText: Data(count: 10), nonce: nonce, key: key))
        XCTAssertThrowsError(try Sodium.publicKeyEncrypt(message: message, receiverPublicKey: Data(count: 31), senderSecretKey: key))
        XCTAssertThrowsError(try Sodium.stretchPassword("password", salt: Data(count: 15), config: HashConfig.zoodSensitive))
    }

    func testHex() {
        XCTAssertEqual(Hex.encode(Data([0x00, 0x0f, 0xa0, 0xff])), "000fa0ff")
        XCTAssertEqual(Hex.decode("000fa0ff"), Data([0x00, 0x0f, 0xa0, 0xff]))
        XCTAssertEqual(Hex.decode("000FA0FF"), Data([0x00, 0x0f, 0xa0, 0xff]))
        XCTAssertEqual(Hex.decode(""), Data())
        XCTAssertNil(Hex.decode("abc"))
        XCTAssertNil(Hex.decode("zz"))
    }
}
