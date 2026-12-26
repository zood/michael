import Foundation

/// Hex converts between bytes and lowercase hexadecimal strings, the format
/// george uses for user ids and box ids in URL paths and for the timed-share
/// link.
nonisolated enum Hex {
    private static let digits: [Character] = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e", "f"]

    /// Encode returns the lowercase hexadecimal form of data.
    static func encode(_ data: Data) -> String {
        var result = ""
        for byte in data {
            result.append(digits[Int(byte >> 4)])
            result.append(digits[Int(byte & 0x0f)])
        }
        return result
    }

    /// Decode returns the bytes of a hexadecimal string, or nil if the string
    /// has an odd length or a character that isn't a hex digit. Upper and
    /// lower case digits are both accepted.
    static func decode(_ string: String) -> Data? {
        let chars = [UInt8](string.utf8)
        if chars.count % 2 != 0 {
            return nil
        }

        var result = Data()
        var i = 0
        while i < chars.count {
            guard let high = value(of: chars[i]), let low = value(of: chars[i + 1]) else {
                return nil
            }
            result.append((high << 4) | low)
            i += 2
        }
        return result
    }

    private static func value(of char: UInt8) -> UInt8? {
        switch char {
        case UInt8(ascii: "0")...UInt8(ascii: "9"):
            return char - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"):
            return char - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"):
            return char - UInt8(ascii: "A") + 10
        default:
            return nil
        }
    }
}
