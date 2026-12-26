import Foundation

/// StorageError reports that the app's files can't be reached.
nonisolated enum StorageError: Error {
    /// The app group container is missing, which means the app was signed
    /// without the com.apple.security.application-groups entitlement.
    case appGroupUnavailable
}

/// Storage returns the locations of the app's files.
///
/// Everything lives under one directory that is excluded from device and
/// iCloud backups. A restored or new phone starts signed out and gets its
/// data from the account's backup on oscar instead.
///
/// The directory is in the app group container, which the location push
/// extension can also read, because the extension runs in its own process
/// with its own sandbox, and needs the account and the friends to answer a
/// location request.
nonisolated enum Storage {
    static let appGroupIdentifier = "group.xyz.zood.michael"

    /// BaseDirectory returns the directory that holds the account, the
    /// database and avatars, creating it if needed.
    static func baseDirectory() throws -> URL {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) else {
            throw StorageError.appGroupUnavailable
        }
        var directory = container.appendingPathComponent("Zood", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        return directory
    }

    static func databaseURL() throws -> URL {
        return try baseDirectory().appendingPathComponent("zood.sqlite")
    }

    static func avatarsDirectory() throws -> URL {
        let directory = try baseDirectory().appendingPathComponent("avatars", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
