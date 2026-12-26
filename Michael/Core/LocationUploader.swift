import CoreLocation
import Foundation
import UIKit

/// A LocationFix is a location reading to share.
nonisolated struct LocationFix: Equatable {
    var latitude: Double
    var longitude: Double
    var timeMillis: Int64       // when the fix was taken
    var accuracy: Double?       // meters
    var speed: Double?          // meters per second
    var bearing: Double?        // degrees
}

/// MakeFix converts a CoreLocation fix into a LocationFix, leaving out
/// values the device didn't measure.
nonisolated func makeFix(_ location: CLLocation) -> LocationFix {
    var accuracy: Double? = nil
    if location.horizontalAccuracy >= 0 {
        accuracy = location.horizontalAccuracy
    }
    var speed: Double? = nil
    if location.speed >= 0 {
        speed = location.speed
    }
    var bearing: Double? = nil
    if location.course >= 0 {
        bearing = location.course
    }
    return LocationFix(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                       timeMillis: Int64(location.timestamp.timeIntervalSince1970 * 1000),
                       accuracy: accuracy, speed: speed, bearing: bearing)
}

/// A BatteryState is the battery level (0...100, or -1 when unknown) and
/// whether the device is charging.
nonisolated struct BatteryState: Equatable {
    var level: Int
    var isCharging: Bool
}

/// CurrentBatteryState returns the battery level (0...100, or -1) and
/// whether the device is charging, in the form location_info uses.
func currentBatteryState() -> BatteryState {
    let device = UIDevice.current
    device.isBatteryMonitoringEnabled = true
    var level = -1
    if device.batteryLevel >= 0 {
        level = Int((device.batteryLevel * 100).rounded())
    }
    let charging = device.batteryState == .charging || device.batteryState == .full
    return BatteryState(level: level, isCharging: charging)
}

/// LocationUploader shares location fixes. It encrypts each fix for every
/// friend we share with (and for the running timed share) and drops the
/// packages in their boxes with one request.
final class LocationUploader {
    private let database: Database
    private let accountStore: AccountStore
    private let preferences: Preferences
    private let server: ServerConfig
    private var lastFixTimeMillis: Int64 = 0
    private var lastUpload: Task<Bool, Never>?

    /// OnInvalidAccessToken is called when oscar rejects the signed-in
    /// account's access token.
    var onInvalidAccessToken: (() -> Void)?

    init(database: Database, accountStore: AccountStore, preferences: Preferences, server: ServerConfig = ServerConfig.production) {
        self.database = database
        self.accountStore = accountStore
        self.preferences = preferences
        self.server = server
    }

    /// Upload shares fix. A fix no newer than the last one passed to upload
    /// is ignored. Uploads go out one at a time, so an older fix can't reach
    /// oscar after a newer one, and a fix still waiting for its turn when a
    /// newer one arrives isn't sent. It returns true when the packages were
    /// stored on oscar, and false when there was nothing to send or the
    /// upload failed; a failed upload isn't retried, because a newer fix
    /// replaces it.
    func upload(_ fix: LocationFix, battery: BatteryState) async -> Bool {
        if fix.timeMillis <= lastFixTimeMillis {
            DebugLog.write("location: not sent, older than the last fix")
            return false
        }
        lastFixTimeMillis = fix.timeMillis

        let previous = lastUpload
        let current = Task {
            if let previous = previous {
                _ = await previous.value
            }
            if fix.timeMillis < lastFixTimeMillis {
                DebugLog.write("location: not sent, replaced by a newer fix")
                return false
            }
            return await send(fix, battery: battery)
        }
        lastUpload = current
        return await current.value
    }

    private func send(_ fix: LocationFix, battery: BatteryState) async -> Bool {
        let packages: [Data: EncryptedData]
        let account: Account
        do {
            guard let loaded = try accountStore.load() else {
                DebugLog.write("location: not sent, no one is signed in")
                return false
            }
            account = loaded
            packages = try makePackages(fix, battery: battery, account: account)
        } catch {
            DebugLog.write("location: not sent, couldn't prepare it: \(error)")
            return false
        }
        if packages.isEmpty {
            DebugLog.write("location: not sent, no one to send it to")
            return false
        }

        do {
            try await OscarClient(accessToken: account.accessToken, server: server).dropPackages(packages)
        } catch let error as OscarError {
            DebugLog.write("location: upload failed: \(error)")
            if error.code == OscarErrorCode.invalidAccessToken, accountStore.isSignedIn(accessToken: account.accessToken),
               let onInvalidAccessToken = onInvalidAccessToken {
                onInvalidAccessToken()
            }
            return false
        } catch {
            DebugLog.write("location: upload failed: \(error)")
            return false
        }
        preferences.lastLocationUploadMillis = fix.timeMillis
        return true
    }

    /// MakePackages returns the encrypted location_info for each box,
    /// keyed by box id.
    func makePackages(_ fix: LocationFix, battery: BatteryState, account: Account) throws -> [Data: EncryptedData] {
        let comm = UserComm.locationInfo(latitude: fix.latitude, longitude: fix.longitude, timeMillis: fix.timeMillis,
                                         accuracy: fix.accuracy, speed: fix.speed, bearing: fix.bearing,
                                         batteryLevel: battery.level, batteryCharging: battery.isCharging)
        let json = try comm.encoded()

        var packages: [Data: EncryptedData] = [:]
        for friend in try database.friendsToShareWith() {
            guard let boxID = friend.sendingBoxID else {
                continue
            }
            packages[boxID] = try Sodium.publicKeyEncrypt(message: json, receiverPublicKey: friend.user.publicKey, senderSecretKey: account.secretKey)
        }

        if let share = try database.limitedShare() {
            if preferences.timedShareEndMillis > currentTimeMillis() {
                packages[share.sendingBoxID] = try Sodium.publicKeyEncrypt(message: json, receiverPublicKey: share.publicKey, senderSecretKey: account.secretKey)
            } else {
                // The share ended while the app wasn't running.
                try database.deleteLimitedShares()
            }
        }
        return packages
    }
}
