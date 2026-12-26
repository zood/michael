import Foundation

/// SafetyNumber formats the number two friends compare to verify each
/// other's public keys. It produces the same text as george's SafetyNumber
/// and SafetyNumberFragment, so an iPhone and an Android phone show the same
/// number.
nonisolated enum SafetyNumber {
    /// ForUsers returns the safety number for two users.
    ///
    /// The key of the user whose username sorts first (ignoring ASCII case)
    /// comes first, then the other key. The 64 bytes are shown as 32 groups
    /// of five digits, four groups per line.
    static func forUsers(myUsername: String, myPublicKey: Data, otherUsername: String, otherPublicKey: Data) -> String {
        var bytes = Data()
        if otherUsername.lowercased() < myUsername.lowercased() {
            bytes.append(otherPublicKey)
            bytes.append(myPublicKey)
        } else {
            bytes.append(myPublicKey)
            bytes.append(otherPublicKey)
        }
        return format(bytes, columns: 4, spacing: "  ")
    }

    /// Format returns bytes as groups of five decimal digits, one group per
    /// pair of bytes (a big-endian unsigned 16-bit value), with columns groups
    /// per line separated by spacing. The byte count must be even.
    static func format(_ bytes: Data, columns: Int, spacing: String) -> String {
        let values = [UInt8](bytes)
        var result = ""
        var column = 0
        var i = 0
        while i + 1 < values.count {
            let value = (Int(values[i]) << 8) | Int(values[i + 1])
            result += String(format: "%05d", value)
            column += 1
            if column >= columns {
                result += "\n"
                column = 0
            } else {
                result += spacing
            }
            i += 2
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
