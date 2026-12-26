import CryptoKit
import Foundation

/// AvatarColors holds the colors of the placeholder avatar shown for a user
/// with no photo. The placeholder is a filled circle with the first letter
/// of the username.
nonisolated struct AvatarColors: Equatable {
    var background: UInt32  // 0xRRGGBB
    var letter: UInt32      // 0xRRGGBB

    /// ForUsername returns the placeholder colors george's AvatarRenderer
    /// uses for username. The choice depends on the last byte of the MD5
    /// hash of the username's UTF-8 bytes, so a user gets the same color on
    /// every device.
    static func forUsername(_ username: String) -> AvatarColors {
        var digest: [UInt8] = []
        for byte in Insecure.MD5.hash(data: Data(username.utf8)) {
            digest.append(byte)
        }
        let value = digest[15]

        let white: UInt32 = 0xFFFFFF
        if value < 42 {
            return AvatarColors(background: 0x5CD1FF, letter: white)    // blue
        } else if value < 85 {
            return AvatarColors(background: 0xE41C16, letter: white)    // red
        } else if value < 128 {
            return AvatarColors(background: 0x3C4466, letter: white)    // navy
        } else if value < 170 {
            return AvatarColors(background: 0xF6921E, letter: white)    // orange
        } else if value < 213 {
            return AvatarColors(background: 0xFFE422, letter: 0x46585E) // canary
        } else {
            return AvatarColors(background: 0x46585E, letter: white)    // grey
        }
    }
}
