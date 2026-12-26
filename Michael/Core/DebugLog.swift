import Foundation

/// DebugLog keeps a short text log of what the app did (connections,
/// uploads, messages, sign-outs), for diagnosing background behavior on a
/// real device.
///
/// The log stays on the device, in the directory excluded from backups. It
/// records event names, never locations, keys or message contents. When it
/// passes 512 KB, the older half is dropped.
enum DebugLog {
    private static let maxBytes = 512 * 1024

    static func fileURL() -> URL? {
        do {
            return try Storage.baseDirectory().appendingPathComponent("debug-log.txt")
        } catch {
            return nil
        }
    }

    /// Write appends a timestamped line.
    static func write(_ message: String) {
        guard let url = fileURL() else {
            return
        }
        let line = Date().formatted(.iso8601) + " " + message + "\n"
        var data = Data()
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                data = try Data(contentsOf: url)
            }
            data.append(Data(line.utf8))
            if data.count > maxBytes {
                data = Data(data.suffix(maxBytes / 2))
            }
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // The log is only a diagnostic aid; a failed write loses a line.
            return
        }
    }

    static func read() -> String {
        guard let url = fileURL(), let data = try? Data(contentsOf: url) else {
            // No log has been written yet.
            return ""
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func clear() {
        guard let url = fileURL() else {
            return
        }
        // A log that can't be deleted is overwritten as it grows.
        try? FileManager.default.removeItem(at: url)
    }
}
