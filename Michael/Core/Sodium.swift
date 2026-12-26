import Clibsodium
import Foundation

/// SodiumError reports a failed libsodium operation.
nonisolated enum SodiumError: Error {
    case initializationFailed
    case invalidKeyLength
    case invalidNonceLength
    case invalidSaltLength
    case cipherTextTooShort
    case decryptionFailed
    case encryptionFailed
    case passwordHashFailed
}

/// An EncryptedData holds a cipher text and the nonce used to produce it.
///
/// The JSON form, {"cipher_text": "<base64>", "nonce": "<base64>"}, is used
/// by oscar's message, drop box and backup endpoints.
nonisolated struct EncryptedData: Codable, Equatable {
    var cipherText: Data
    var nonce: Data

    enum CodingKeys: String, CodingKey {
        case cipherText = "cipher_text"
        case nonce = "nonce"
    }
}

/// A KeyPair holds a Curve25519 key pair for public-key encryption.
nonisolated struct KeyPair {
    var publicKey: Data
    var secretKey: Data
}

/// A HashAlgorithm names an Argon2 variant. The raw value is the name oscar
/// stores in the password_hash_algorithm field.
nonisolated enum HashAlgorithm: String {
    case argon2i13 = "argon2i13"
    case argon2id13 = "argon2id13"
}

/// A HashConfig holds the parameters for stretching a password.
nonisolated struct HashConfig: Equatable {
    var algorithm: HashAlgorithm
    var operationsLimit: UInt64
    var memoryLimit: Int

    /// The zoodSensitive configuration is used for every new account. It
    /// matches george's HashConfig(Argon2id13, ZoodSensitive, Interactive).
    static let zoodSensitive = HashConfig(algorithm: .argon2id13, operationsLimit: 30, memoryLimit: 67108864)
}

/// Sodium holds the libsodium operations Zood uses. The names and checks
/// follow george's io.pijun.george.Sodium and its JNI code (sodium.c), so the
/// two clients produce and accept the same bytes.
///
/// Call initialize once before calling any other function.
nonisolated enum Sodium {
    static let publicKeyLength = Int(crypto_box_publickeybytes())
    static let secretKeyLength = Int(crypto_box_secretkeybytes())
    static let publicKeyNonceLength = Int(crypto_box_noncebytes())
    static let publicKeyMACLength = Int(crypto_box_macbytes())
    static let symmetricKeyLength = Int(crypto_secretbox_keybytes())
    static let symmetricNonceLength = Int(crypto_secretbox_noncebytes())
    static let symmetricMACLength = Int(crypto_secretbox_macbytes())
    static let passwordSaltLength = Int(crypto_pwhash_saltbytes())

    /// Initialize initializes libsodium. It is safe to call more than once.
    static func initialize() throws {
        if sodium_init() < 0 {
            throw SodiumError.initializationFailed
        }
    }

    /// RandomBytes returns count bytes from libsodium's random number generator.
    static func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        randombytes_buf(&bytes, count)
        return Data(bytes)
    }

    /// GenerateKeyPair returns a new random key pair for public-key encryption.
    static func generateKeyPair() -> KeyPair {
        var publicKey = [UInt8](repeating: 0, count: publicKeyLength)
        var secretKey = [UInt8](repeating: 0, count: secretKeyLength)
        // crypto_box_keypair always returns 0.
        _ = crypto_box_keypair(&publicKey, &secretKey)
        return KeyPair(publicKey: Data(publicKey), secretKey: Data(secretKey))
    }

    /// PasswordSalt returns a new random salt for stretchPassword.
    static func passwordSalt() -> Data {
        return randomBytes(count: passwordSaltLength)
    }

    /// SymmetricKeyEncrypt encrypts message with key (crypto_secretbox_easy)
    /// using a new random nonce.
    static func symmetricKeyEncrypt(message: Data, key: Data) throws -> EncryptedData {
        let nonce = randomBytes(count: symmetricNonceLength)
        let cipherText = try symmetricKeyEncrypt(message: message, nonce: nonce, key: key)
        return EncryptedData(cipherText: cipherText, nonce: nonce)
    }

    /// SymmetricKeyEncrypt encrypts message with key and nonce
    /// (crypto_secretbox_easy). A nonce must never be used twice with the same
    /// key; outside of tests, use symmetricKeyEncrypt(message:key:).
    static func symmetricKeyEncrypt(message: Data, nonce: Data, key: Data) throws -> Data {
        if key.count != symmetricKeyLength {
            throw SodiumError.invalidKeyLength
        }
        if nonce.count != symmetricNonceLength {
            throw SodiumError.invalidNonceLength
        }

        let messageBytes = [UInt8](message)
        var cipherText = [UInt8](repeating: 0, count: messageBytes.count + symmetricMACLength)
        let result = crypto_secretbox_easy(&cipherText, messageBytes, UInt64(messageBytes.count), [UInt8](nonce), [UInt8](key))
        if result != 0 {
            throw SodiumError.encryptionFailed
        }
        return Data(cipherText)
    }

    /// SymmetricKeyDecrypt decrypts and verifies cipherText
    /// (crypto_secretbox_open_easy).
    ///
    /// It fails with SodiumError.cipherTextTooShort when cipherText holds an
    /// empty message, as george's implementation does, and with
    /// SodiumError.decryptionFailed when verification fails.
    static func symmetricKeyDecrypt(cipherText: Data, nonce: Data, key: Data) throws -> Data {
        if key.count != symmetricKeyLength {
            throw SodiumError.invalidKeyLength
        }
        if nonce.count != symmetricNonceLength {
            throw SodiumError.invalidNonceLength
        }
        if cipherText.count <= symmetricMACLength {
            throw SodiumError.cipherTextTooShort
        }

        let cipherTextBytes = [UInt8](cipherText)
        var message = [UInt8](repeating: 0, count: cipherTextBytes.count - symmetricMACLength)
        let result = crypto_secretbox_open_easy(&message, cipherTextBytes, UInt64(cipherTextBytes.count), [UInt8](nonce), [UInt8](key))
        if result != 0 {
            throw SodiumError.decryptionFailed
        }
        return Data(message)
    }

    /// PublicKeyEncrypt encrypts message from the owner of senderSecretKey to
    /// the owner of receiverPublicKey (crypto_box_easy), using a new random
    /// nonce.
    static func publicKeyEncrypt(message: Data, receiverPublicKey: Data, senderSecretKey: Data) throws -> EncryptedData {
        let nonce = randomBytes(count: publicKeyNonceLength)
        let cipherText = try publicKeyEncrypt(message: message, nonce: nonce, receiverPublicKey: receiverPublicKey, senderSecretKey: senderSecretKey)
        return EncryptedData(cipherText: cipherText, nonce: nonce)
    }

    /// PublicKeyEncrypt encrypts message with the given nonce
    /// (crypto_box_easy). A nonce must never be used twice with the same pair
    /// of keys; outside of tests, use
    /// publicKeyEncrypt(message:receiverPublicKey:senderSecretKey:).
    static func publicKeyEncrypt(message: Data, nonce: Data, receiverPublicKey: Data, senderSecretKey: Data) throws -> Data {
        if receiverPublicKey.count != publicKeyLength || senderSecretKey.count != secretKeyLength {
            throw SodiumError.invalidKeyLength
        }
        if nonce.count != publicKeyNonceLength {
            throw SodiumError.invalidNonceLength
        }

        let messageBytes = [UInt8](message)
        var cipherText = [UInt8](repeating: 0, count: messageBytes.count + publicKeyMACLength)
        let result = crypto_box_easy(&cipherText, messageBytes, UInt64(messageBytes.count), [UInt8](nonce), [UInt8](receiverPublicKey), [UInt8](senderSecretKey))
        if result != 0 {
            throw SodiumError.encryptionFailed
        }
        return Data(cipherText)
    }

    /// PublicKeyDecrypt decrypts and verifies a cipherText sent by the owner
    /// of senderPublicKey to the owner of receiverSecretKey
    /// (crypto_box_open_easy).
    ///
    /// It fails with SodiumError.cipherTextTooShort when cipherText holds an
    /// empty message, as george's implementation does, and with
    /// SodiumError.decryptionFailed when verification fails.
    static func publicKeyDecrypt(cipherText: Data, nonce: Data, senderPublicKey: Data, receiverSecretKey: Data) throws -> Data {
        if senderPublicKey.count != publicKeyLength || receiverSecretKey.count != secretKeyLength {
            throw SodiumError.invalidKeyLength
        }
        if nonce.count != publicKeyNonceLength {
            throw SodiumError.invalidNonceLength
        }
        if cipherText.count <= publicKeyMACLength {
            throw SodiumError.cipherTextTooShort
        }

        let cipherTextBytes = [UInt8](cipherText)
        var message = [UInt8](repeating: 0, count: cipherTextBytes.count - publicKeyMACLength)
        let result = crypto_box_open_easy(&message, cipherTextBytes, UInt64(cipherTextBytes.count), [UInt8](nonce), [UInt8](senderPublicKey), [UInt8](receiverSecretKey))
        if result != 0 {
            throw SodiumError.decryptionFailed
        }
        return Data(message)
    }

    /// StretchPassword derives a symmetric key from password with Argon2
    /// (crypto_pwhash).
    ///
    /// The password is hashed as its UTF-8 bytes with no trimming or Unicode
    /// normalization, which is what george does. Changing that would lock
    /// existing users out of their accounts.
    ///
    /// With the zoodSensitive configuration, this takes about a second of CPU
    /// time and 64 MiB of memory. Don't call it on the main actor.
    static func stretchPassword(_ password: String, salt: Data, config: HashConfig) throws -> Data {
        if salt.count != passwordSaltLength {
            throw SodiumError.invalidSaltLength
        }

        var passwordChars: [CChar] = []
        for byte in password.utf8 {
            passwordChars.append(CChar(bitPattern: byte))
        }

        var algorithmID = crypto_pwhash_alg_argon2id13()
        if config.algorithm == .argon2i13 {
            algorithmID = crypto_pwhash_alg_argon2i13()
        }

        var key = [UInt8](repeating: 0, count: symmetricKeyLength)
        let result = crypto_pwhash(&key, UInt64(key.count), passwordChars, UInt64(passwordChars.count), [UInt8](salt), config.operationsLimit, config.memoryLimit, algorithmID)
        if result != 0 {
            throw SodiumError.passwordHashFailed
        }
        return Data(key)
    }
}
