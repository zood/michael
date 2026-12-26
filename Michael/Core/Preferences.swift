import Foundation

/// Preferences holds the app's non-secret settings in UserDefaults.
nonisolated struct Preferences {
    var defaults: UserDefaults

    private static let deviceIDKey = "device_id"
    private static let lastLocationUploadKey = "last_location_upload_millis"
    private static let timedShareEndKey = "timed_share_end_millis"
    private static let apnsTokenKey = "apns_token"
    private static let locationPushTokenKey = "location_push_token"
    private static let backupNeededKey = "backup_needed"

    /// BackupNeeded is true while a change to friends or users hasn't been
    /// uploaded in a backup yet. It's kept here, rather than only in memory,
    /// so a backup the app didn't get to upload before it quit is uploaded
    /// at the next launch (BackupScheduler).
    var backupNeeded: Bool {
        get {
            return defaults.bool(forKey: Preferences.backupNeededKey)
        }
        nonmutating set {
            defaults.set(newValue, forKey: Preferences.backupNeededKey)
        }
    }

    /// APNSToken is the device token (hex) last registered with oscar, or
    /// nil.
    var apnsToken: String? {
        get {
            return defaults.string(forKey: Preferences.apnsTokenKey)
        }
        nonmutating set {
            defaults.set(newValue, forKey: Preferences.apnsTokenKey)
        }
    }

    /// LocationPushToken is the location-push token (hex) last registered
    /// with oscar, or nil. Location pushes wake the location push extension.
    var locationPushToken: String? {
        get {
            return defaults.string(forKey: Preferences.locationPushTokenKey)
        }
        nonmutating set {
            defaults.set(newValue, forKey: Preferences.locationPushTokenKey)
        }
    }

    /// LastLocationUploadMillis is the fix time (milliseconds since 1970) of
    /// the last location uploaded to friends, or 0.
    var lastLocationUploadMillis: Int64 {
        get {
            return Int64(defaults.integer(forKey: Preferences.lastLocationUploadKey))
        }
        nonmutating set {
            defaults.set(Int(newValue), forKey: Preferences.lastLocationUploadKey)
        }
    }

    /// TimedShareEndMillis is when the running timed share ends
    /// (milliseconds since 1970), or 0 when none is running.
    var timedShareEndMillis: Int64 {
        get {
            return Int64(defaults.integer(forKey: Preferences.timedShareEndKey))
        }
        nonmutating set {
            defaults.set(Int(newValue), forKey: Preferences.timedShareEndKey)
        }
    }

    /// DeviceID returns the 8 random bytes that identify this installation
    /// in device_info messages, creating them the first time.
    func deviceID() -> Data {
        if let hex = defaults.string(forKey: Preferences.deviceIDKey), let id = Hex.decode(hex), id.count == Constants.deviceIDLength {
            return id
        }
        let id = Sodium.randomBytes(count: Constants.deviceIDLength)
        defaults.set(Hex.encode(id), forKey: Preferences.deviceIDKey)
        return id
    }
}

/// CurrentDeviceInfo returns the device_info that describes this device.
nonisolated func currentDeviceInfo(id: Data) -> DeviceInfo {
    var size = 0
    sysctlbyname("hw.machine", nil, &size, nil, 0)
    var machine = [CChar](repeating: 0, count: max(size, 1))
    sysctlbyname("hw.machine", &machine, &size, nil, 0)
    var model = ""
    for char in machine {
        if char == 0 {
            break
        }
        model.unicodeScalars.append(UnicodeScalar(UInt8(bitPattern: char)))
    }

    let version = ProcessInfo.processInfo.operatingSystemVersion
    let osVersion = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    return DeviceInfo(id: id, manufacturer: "Apple", model: model, os: "iOS", osVersion: osVersion)
}
