import XCTest
@testable import Michael

/// These tests pin the JSON formats shared with george and oscar. The input
/// strings are written the way george's Gson configuration produces them,
/// with snake_case names, standard base64, null fields omitted, and primitive
/// fields (latitude, longitude, time) always present.
final class WireFormatTests: XCTestCase {
    // Base64 of the bytes 0x00...0x0f.
    private let boxIDBase64 = "AAECAwQFBgcICQoLDA0ODw=="
    private let boxID = Data([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15])

    private func jsonObject(_ data: Data) throws -> NSDictionary {
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    func testDecodeGeorgeLocationInfo() throws {
        let json = """
        {"type":"location_info","latitude":37.42,"longitude":-122.08,"time":1730000000000,"accuracy":5.0,"speed":0.0,"bearing":123.4,"movement":"unknown","battery_level":85,"battery_charging":false}
        """
        let comm = try UserComm.decode(Data(json.utf8))
        XCTAssertEqual(comm.type, CommType.locationInfo)
        XCTAssertEqual(comm.latitude, 37.42)
        XCTAssertEqual(comm.longitude, -122.08)
        XCTAssertEqual(comm.time, 1730000000000)
        XCTAssertEqual(comm.accuracy, 5.0)
        XCTAssertEqual(comm.speed, 0.0)
        XCTAssertEqual(comm.bearing, 123.4)
        XCTAssertEqual(comm.movement, "unknown")
        XCTAssertEqual(comm.batteryLevel, 85)
        XCTAssertEqual(comm.batteryCharging, false)
        XCTAssertTrue(comm.isValid())
    }

    func testDecodeGeorgeMessagesWithZeroPrimitives() throws {
        // Gson always writes the primitive location fields, even for types
        // that don't use them.
        let request = try UserComm.decode(Data(#"{"type":"avatar_request","latitude":0.0,"longitude":0.0,"time":0}"#.utf8))
        XCTAssertEqual(request.type, CommType.avatarRequest)
        XCTAssertTrue(request.isValid())

        let grant = try UserComm.decode(Data(#"{"type":"location_sharing_grant","drop_box":"\#(boxIDBase64)","latitude":0.0,"longitude":0.0,"time":0}"#.utf8))
        XCTAssertEqual(grant.type, CommType.locationSharingGrant)
        XCTAssertEqual(grant.dropBox, boxID)
        XCTAssertTrue(grant.isValid())

        let reply = try UserComm.decode(Data(#"{"type":"location_update_request_received","latitude":0.0,"longitude":0.0,"time":0,"location_update_request_action":"too_soon"}"#.utf8))
        XCTAssertEqual(reply.locationUpdateRequestAction, "too_soon")
        XCTAssertTrue(reply.isValid())

        let scream = try UserComm.decode(Data(#"{"type":"scream","latitude":0.0,"longitude":0.0,"time":0}"#.utf8))
        XCTAssertEqual(scream.type, CommType.scream)
    }

    func testDecodeRejectsUnknownTypeAndWrongTypes() {
        XCTAssertThrowsError(try UserComm.decode(Data(#"{"type":"teleport"}"#.utf8)))
        // george writes battery_level as an Integer.
        XCTAssertThrowsError(try UserComm.decode(Data(#"{"type":"location_info","latitude":1,"longitude":2,"time":3,"battery_level":85.5}"#.utf8)))
        XCTAssertThrowsError(try UserComm.decode(Data(#"{"type":"location_sharing_grant","drop_box":"not base64!"}"#.utf8)))
    }

    func testEncodeLocationInfo() throws {
        let comm = UserComm.locationInfo(latitude: 34.17, longitude: -118.84, timeMillis: 1762630000123, accuracy: 4.5, speed: nil, bearing: 0, batteryLevel: 77, batteryCharging: true)
        let object = try jsonObject(try comm.encoded())
        let expected: NSDictionary = [
            "type": "location_info",
            "latitude": 34.17,
            "longitude": -118.84,
            "time": 1762630000123,
            "accuracy": 4.5,
            "movement": "unknown",
            "battery_level": 77,
            "battery_charging": true,
        ]
        XCTAssertEqual(object, expected)

        // time and battery_level must be JSON integers for george's parser.
        let text = String(decoding: try comm.encoded(), as: UTF8.self)
        XCTAssertTrue(text.contains("\"time\":1762630000123"), text)
        XCTAssertTrue(text.contains("\"battery_level\":77"), text)
    }

    func testEncodeGrantAndReply() throws {
        let grant = try jsonObject(try UserComm.locationSharingGrant(boxID: boxID).encoded())
        XCTAssertEqual(grant, ["type": "location_sharing_grant", "drop_box": boxIDBase64] as NSDictionary)

        let reply = try jsonObject(try UserComm.locationUpdateRequestReceived(.finished).encoded())
        XCTAssertEqual(reply, ["type": "location_update_request_received", "location_update_request_action": "finished"] as NSDictionary)
    }

    func testEncodeDoesNotEscapeSlashes() throws {
        // 0xff 0xff 0xff encodes to "////" in base64.
        let comm = UserComm.avatarUpdate(jpeg: Data([0xff, 0xff, 0xff]))
        let text = String(decoding: try comm.encoded(), as: UTF8.self)
        XCTAssertTrue(text.contains("\"avatar\":\"////\""), text)
    }

    func testEncodeRejectsNaN() {
        let comm = UserComm.locationInfo(latitude: Double.nan, longitude: 0, timeMillis: 1, accuracy: nil, speed: nil, bearing: nil, batteryLevel: 50, batteryCharging: false)
        XCTAssertThrowsError(try comm.encoded())
    }

    func testIsValid() {
        XCTAssertFalse(UserComm(type: .avatarUpdate).isValid())
        XCTAssertFalse(UserComm(type: .debug).isValid())
        XCTAssertFalse(UserComm(type: .deviceInfo).isValid())
        XCTAssertFalse(UserComm.locationSharingGrant(boxID: Data(count: 15)).isValid())
        XCTAssertTrue(UserComm.locationSharingGrant(boxID: boxID).isValid())
        XCTAssertFalse(UserComm(type: .locationUpdateRequestReceived, locationUpdateRequestAction: "later").isValid())

        var location = UserComm.locationInfo(latitude: 10, longitude: 20, timeMillis: 1, accuracy: nil, speed: nil, bearing: nil, batteryLevel: -1, batteryCharging: false)
        XCTAssertTrue(location.isValid())
        location.latitude = 90.5
        XCTAssertFalse(location.isValid())
        location.latitude = 10
        location.longitude = -180.5
        XCTAssertFalse(location.isValid())
        location.longitude = 20
        location.time = 0
        XCTAssertFalse(location.isValid())
        location.time = 1
        location.batteryLevel = 101
        XCTAssertFalse(location.isValid())
        location.batteryLevel = nil
        XCTAssertTrue(location.isValid())
        location.latitude = nil
        XCTAssertFalse(location.isValid())
    }

    func testDecodeAuthenticationChallenge() throws {
        let json = """
        {"user":{"public_key":"\(boxIDBase64)","wrapped_secret_key":"\(boxIDBase64)","wrapped_secret_key_nonce":"\(boxIDBase64)","password_salt":"\(boxIDBase64)","password_hash_algorithm":"argon2id13","password_hash_operations_limit":30,"password_hash_memory_limit":67108864},"challenge":"\(boxIDBase64)","creation_date":"\(boxIDBase64)"}
        """
        let challenge = try WireJSON.decoder().decode(AuthenticationChallenge.self, from: Data(json.utf8))
        XCTAssertEqual(challenge.user.passwordHashAlgorithm, "argon2id13")
        XCTAssertEqual(challenge.user.passwordHashOperationsLimit, 30)
        XCTAssertEqual(challenge.user.passwordHashMemoryLimit, 67108864)
        XCTAssertEqual(challenge.user.passwordSalt, boxID)
        XCTAssertEqual(challenge.challenge, boxID)
    }

    func testEncodeRequestBodies() throws {
        let message = OutboundMessage(cipherText: boxID, nonce: boxID, urgent: true, isTransient: true)
        let messageObject = try jsonObject(try WireJSON.encoder().encode(message))
        XCTAssertEqual(messageObject, ["cipher_text": boxIDBase64, "nonce": boxIDBase64, "urgent": true, "transient": true] as NSDictionary)

        let finished = FinishedAuthenticationChallenge(challenge: EncryptedData(cipherText: boxID, nonce: boxID), creationDate: EncryptedData(cipherText: boxID, nonce: boxID))
        let finishedObject = try jsonObject(try WireJSON.encoder().encode(finished))
        let encrypted: NSDictionary = ["cipher_text": boxIDBase64, "nonce": boxIDBase64]
        XCTAssertEqual(finishedObject, ["challenge": encrypted, "creation_date": encrypted] as NSDictionary)

        let user = NewUser(username: "zoodtest", passwordSalt: boxID, passwordHashAlgorithm: "argon2id13", passwordHashOperationsLimit: 30, passwordHashMemoryLimit: 67108864, publicKey: boxID, wrappedSecretKey: boxID, wrappedSecretKeyNonce: boxID, wrappedSymmetricKey: boxID, wrappedSymmetricKeyNonce: boxID, email: nil)
        let userObject = try jsonObject(try WireJSON.encoder().encode(user))
        XCTAssertEqual(userObject.allKeys.count, 10)    // email is omitted when nil
        XCTAssertEqual(userObject["password_hash_memory_limit"] as? Int, 67108864)
    }

    func testDecodeMessagesAndErrors() throws {
        let list = """
        [{"id":42,"sender_id":"\(boxIDBase64)","cipher_text":"\(boxIDBase64)","nonce":"\(boxIDBase64)","sent_date":1762630000}]
        """
        let messages = try WireJSON.decoder().decode([Message].self, from: Data(list.utf8))
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0].id, 42)
        XCTAssertEqual(messages[0].senderID, boxID)
        XCTAssertEqual(messages[0].sentDate, 1762630000)

        // The map oscar sends through the websocket and push services
        // (messages.go pushMessageToUser).
        let pushed = """
        {"id":"0","cipher_text":"\(boxIDBase64)","nonce":"\(boxIDBase64)","sender_id":"\(boxIDBase64)","sent_date":"1762630000","type":"message_received"}
        """
        let push = try WireJSON.decoder().decode(PushedMessage.self, from: Data(pushed.utf8))
        XCTAssertEqual(push.id, "0")
        XCTAssertEqual(push.sentDate, "1762630000")

        let error = try WireJSON.decoder().decode(OscarErrorResponse.self, from: Data(#"{"error_message":"invalid access token","error_code":15}"#.utf8))
        XCTAssertEqual(error.code, OscarErrorCode.invalidAccessToken)
    }

    func testSafetyNumberMatchesGeorgeVectors() {
        // From george's SafetyNumberTest.
        XCTAssertEqual(SafetyNumber.format(Data([182, 36]), columns: 1, spacing: " "), "46628")
        XCTAssertEqual(SafetyNumber.format(Data([20, 181]), columns: 1, spacing: " "), "05301")
        XCTAssertEqual(SafetyNumber.format(Data([182, 36, 20, 181]), columns: 2, spacing: " "), "46628 05301")
        XCTAssertEqual(SafetyNumber.format(Data([182, 36, 20, 181]), columns: 1, spacing: " "), "46628\n05301")
        let sentence = Data("put on the tellie, TO THE BBC!!!".utf8)
        XCTAssertEqual(SafetyNumber.format(sentence, columns: 4, spacing: " "),
                       "28789 29728 28526 08308\n26725 08308 25964 27753\n25900 08276 20256 21576\n17696 16962 17185 08481")
    }

    func testSafetyNumberIsTheSameForBothUsers() {
        let alicesKey = Data(repeating: 0x01, count: 32)
        let bobsKey = Data(repeating: 0xfe, count: 32)
        let onAlicesPhone = SafetyNumber.forUsers(myUsername: "alice", myPublicKey: alicesKey, otherUsername: "Bob", otherPublicKey: bobsKey)
        let onBobsPhone = SafetyNumber.forUsers(myUsername: "bob", myPublicKey: bobsKey, otherUsername: "alice", otherPublicKey: alicesKey)
        XCTAssertEqual(onAlicesPhone, onBobsPhone)

        // alice sorts first, so her key (0x0101 = 257) comes first.
        let lines = onAlicesPhone.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 8)
        XCTAssertEqual(lines[0], "00257  00257  00257  00257")
        XCTAssertEqual(lines[7], "65278  65278  65278  65278")
    }

    func testAvatarColorsMatchGeorge() {
        // The last byte of MD5(username) picks the color.
        XCTAssertEqual(AvatarColors.forUsername("ivan").background, 0x5CD1FF)     // 17
        XCTAssertEqual(AvatarColors.forUsername("nora").background, 0xE41C16)     // 60
        XCTAssertEqual(AvatarColors.forUsername("heidi").background, 0x3C4466)    // 99
        XCTAssertEqual(AvatarColors.forUsername("carol").background, 0xF6921E)    // 168
        XCTAssertEqual(AvatarColors.forUsername("zood"), AvatarColors(background: 0xFFE422, letter: 0x46585E)) // 171
        XCTAssertEqual(AvatarColors.forUsername("frank").background, 0x46585E)    // 230
    }
}
