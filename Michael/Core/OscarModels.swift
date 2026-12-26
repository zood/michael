import Foundation

// The request and response bodies of oscar's HTTP API. Field names follow
// george's models in io.pijun.george.api, which Gson serializes with
// LOWER_CASE_WITH_UNDERSCORES.

/// A NewUser is the body of POST /1/users.
nonisolated struct NewUser: Codable {
    var username: String
    var passwordSalt: Data
    var passwordHashAlgorithm: String
    var passwordHashOperationsLimit: Int64
    var passwordHashMemoryLimit: Int64
    var publicKey: Data
    var wrappedSecretKey: Data
    var wrappedSecretKeyNonce: Data
    var wrappedSymmetricKey: Data
    var wrappedSymmetricKeyNonce: Data
    var email: String?

    enum CodingKeys: String, CodingKey {
        case username = "username"
        case passwordSalt = "password_salt"
        case passwordHashAlgorithm = "password_hash_algorithm"
        case passwordHashOperationsLimit = "password_hash_operations_limit"
        case passwordHashMemoryLimit = "password_hash_memory_limit"
        case publicKey = "public_key"
        case wrappedSecretKey = "wrapped_secret_key"
        case wrappedSecretKeyNonce = "wrapped_secret_key_nonce"
        case wrappedSymmetricKey = "wrapped_symmetric_key"
        case wrappedSymmetricKeyNonce = "wrapped_symmetric_key_nonce"
        case email = "email"
    }
}

/// A CreateUserResponse is the response to POST /1/users.
nonisolated struct CreateUserResponse: Codable {
    var id: Data

    enum CodingKeys: String, CodingKey {
        case id = "id"
    }
}

/// An AuthenticationChallenge is the response to
/// POST /1/sessions/{username}/challenge. It carries the account's wrapped
/// secret key and the password hashing parameters chosen at registration.
nonisolated struct AuthenticationChallenge: Codable {
    nonisolated struct User: Codable {
        var publicKey: Data
        var wrappedSecretKey: Data
        var wrappedSecretKeyNonce: Data
        var passwordSalt: Data
        var passwordHashAlgorithm: String
        var passwordHashOperationsLimit: Int64
        var passwordHashMemoryLimit: Int64

        enum CodingKeys: String, CodingKey {
            case publicKey = "public_key"
            case wrappedSecretKey = "wrapped_secret_key"
            case wrappedSecretKeyNonce = "wrapped_secret_key_nonce"
            case passwordSalt = "password_salt"
            case passwordHashAlgorithm = "password_hash_algorithm"
            case passwordHashOperationsLimit = "password_hash_operations_limit"
            case passwordHashMemoryLimit = "password_hash_memory_limit"
        }
    }

    var user: User
    var challenge: Data
    var creationDate: Data

    enum CodingKeys: String, CodingKey {
        case user = "user"
        case challenge = "challenge"
        case creationDate = "creation_date"
    }
}

/// A FinishedAuthenticationChallenge is the body of
/// POST /1/sessions/{username}/challenge-response. It holds the challenge and
/// its creation date, each encrypted to the server's public key with the
/// account's secret key.
nonisolated struct FinishedAuthenticationChallenge: Codable {
    var challenge: EncryptedData
    var creationDate: EncryptedData

    enum CodingKeys: String, CodingKey {
        case challenge = "challenge"
        case creationDate = "creation_date"
    }
}

/// A LoginResponse is the response to a successful challenge-response.
nonisolated struct LoginResponse: Codable {
    var id: Data
    var accessToken: String
    var wrappedSymmetricKey: Data
    var wrappedSymmetricKeyNonce: Data

    enum CodingKeys: String, CodingKey {
        case id = "id"
        case accessToken = "access_token"
        case wrappedSymmetricKey = "wrapped_symmetric_key"
        case wrappedSymmetricKeyNonce = "wrapped_symmetric_key_nonce"
    }
}

/// A ServerPublicKeyResponse is the response to GET /1/public-key.
nonisolated struct ServerPublicKeyResponse: Codable {
    var publicKey: Data

    enum CodingKeys: String, CodingKey {
        case publicKey = "public_key"
    }
}

/// A SearchUserResult is the response to GET /1/users?username=.
nonisolated struct SearchUserResult: Codable {
    var id: Data
    var username: String
    var publicKey: Data

    enum CodingKeys: String, CodingKey {
        case id = "id"
        case username = "username"
        case publicKey = "public_key"
    }
}

/// A UserInfo is the response to GET /1/users/{hex user id}.
nonisolated struct UserInfo: Codable {
    var username: String
    var publicKey: Data

    enum CodingKeys: String, CodingKey {
        case username = "username"
        case publicKey = "public_key"
    }
}

/// An OutboundMessage is the body of POST /1/users/{hex user id}/messages.
///
/// oscar stores the message unless it is transient, and pushes it (FCM or
/// APNS) only if it is urgent.
nonisolated struct OutboundMessage: Codable, Equatable {
    var cipherText: Data
    var nonce: Data
    var urgent: Bool
    var isTransient: Bool

    enum CodingKeys: String, CodingKey {
        case cipherText = "cipher_text"
        case nonce = "nonce"
        case urgent = "urgent"
        case isTransient = "transient"
    }
}

/// A Message is a stored message, as returned by GET /1/messages and
/// GET /1/messages/{id}.
nonisolated struct Message: Codable {
    var id: Int64
    var senderID: Data
    var cipherText: Data
    var nonce: Data
    var sentDate: Int64     // seconds since 1970

    enum CodingKeys: String, CodingKey {
        case id = "id"
        case senderID = "sender_id"
        case cipherText = "cipher_text"
        case nonce = "nonce"
        case sentDate = "sent_date"
    }
}

/// A PushedMessage is a message delivered through the websocket, FCM or
/// APNS (in the "data" dictionary). Unlike Message, id and sent_date are
/// strings, and an id of "0" means the message is transient and wasn't
/// stored.
nonisolated struct PushedMessage: Codable, Equatable {
    var id: String?
    var cipherText: Data
    var nonce: Data
    var senderID: Data
    var sentDate: String

    enum CodingKeys: String, CodingKey {
        case id = "id"
        case cipherText = "cipher_text"
        case nonce = "nonce"
        case senderID = "sender_id"
        case sentDate = "sent_date"
    }
}

/// An OscarErrorResponse is the body oscar returns with a non-2xx status.
nonisolated struct OscarErrorResponse: Codable {
    var message: String
    var code: Int

    enum CodingKeys: String, CodingKey {
        case message = "error_message"
        case code = "error_code"
    }
}

/// OscarErrorCode holds the error_code values oscar returns
/// (george's OscarError constants).
nonisolated enum OscarErrorCode {
    static let none = 0
    static let internalError = 1
    static let badRequest = 2
    static let invalidUsername = 3
    static let invalidPublicKey = 4
    static let invalidWrappedSecretKey = 5
    static let invalidWrappedSecretKeyNonce = 6
    static let invalidWrappedSymmetricKey = 7
    static let invalidWrappedSymmetricKeyNonce = 8
    static let invalidPasswordSalt = 9
    static let usernameNotAvailable = 10
    static let notFound = 11
    static let insufficientPermission = 12
    static let argon2iOpsLimitTooLow = 13
    static let argon2iMemLimitTooLow = 14
    static let invalidAccessToken = 15
    static let userNotFound = 16
    static let challengeNotFound = 17
    static let challengeExpired = 18
    static let loginFailed = 19
    static let backupNotFound = 20
    static let invalidEmail = 21
    static let missingVerificationToken = 22
    static let invalidPasswordHashAlgorithm = 23
}
