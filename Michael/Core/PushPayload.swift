import Foundation

/// A PushPayload is the content of a push notification from oscar.
///
/// oscar sends a background (content-available) push for urgent messages,
/// with a "data" dictionary of strings (messages.go pushMessageToUser). The
/// dictionary holds either the whole message, or, when the message is too
/// large for a push, only its id.
nonisolated enum PushPayload: Equatable {
    case message(PushedMessage)
    case syncNeeded(messageID: Int64)

    /// Parse returns the payload in a notification's userInfo, or nil if it
    /// isn't one from oscar.
    static func parse(_ userInfo: [AnyHashable: Any]) -> PushPayload? {
        guard let data = userInfo["data"] as? [String: Any], let type = data["type"] as? String else {
            return nil
        }
        switch type {
        case "message_received":
            guard let cipherText = base64(data["cipher_text"]),
                  let nonce = base64(data["nonce"]),
                  let senderID = base64(data["sender_id"]),
                  let sentDate = data["sent_date"] as? String else {
                return nil
            }
            let id = data["id"] as? String
            return .message(PushedMessage(id: id, cipherText: cipherText, nonce: nonce, senderID: senderID, sentDate: sentDate))
        case "message_sync_needed":
            guard let idString = data["message_id"] as? String, let id = Int64(idString) else {
                return nil
            }
            return .syncNeeded(messageID: id)
        default:
            return nil
        }
    }

    private static func base64(_ value: Any?) -> Data? {
        guard let string = value as? String else {
            return nil
        }
        return Data(base64Encoded: string)
    }
}
