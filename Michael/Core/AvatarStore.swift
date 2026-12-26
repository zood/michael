import Foundation
import ImageIO

/// AvatarStore keeps avatar images as JPEG files, one per username, plus the
/// account's own avatar.
nonisolated struct AvatarStore {
    var directory: URL

    private static let myAvatarName = "me"

    /// Save stores jpeg as the avatar of username. It returns false without
    /// storing anything when the data isn't an image.
    func save(_ jpeg: Data, username: String) throws -> Bool {
        return try write(jpeg, name: username.lowercased())
    }

    func load(username: String) -> Data? {
        return read(name: username.lowercased())
    }

    /// SaveMine stores the account's own avatar. It returns false without
    /// storing anything when the data isn't an image.
    func saveMine(_ jpeg: Data) throws -> Bool {
        return try write(jpeg, name: AvatarStore.myAvatarName)
    }

    func loadMine() -> Data? {
        return read(name: AvatarStore.myAvatarName)
    }

    /// DeleteAll removes every stored avatar.
    func deleteAll() throws {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for file in files {
            try FileManager.default.removeItem(at: file)
        }
    }

    private func write(_ data: Data, name: String) throws -> Bool {
        if !AvatarStore.isImage(data) {
            return false
        }
        try data.write(to: fileURL(name: name), options: .atomic)
        return true
    }

    private func read(name: String) -> Data? {
        // A missing file means there is no avatar.
        return try? Data(contentsOf: fileURL(name: name))
    }

    private func fileURL(name: String) -> URL {
        // Usernames are [a-z0-9], but a file name must never come from
        // unchecked input, so anything else is replaced.
        var safe = ""
        for scalar in name.unicodeScalars {
            let isLetter = scalar >= "a" && scalar <= "z"
            let isDigit = scalar >= "0" && scalar <= "9"
            if isLetter || isDigit {
                safe.unicodeScalars.append(scalar)
            } else {
                safe += "_"
            }
        }
        return directory.appendingPathComponent(safe + ".jpg")
    }

    /// IsImage reports whether data decodes as an image.
    static func isImage(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return false
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }
}
