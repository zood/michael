import Foundation

/// A CommType is the type of a UserComm. The raw values are the strings
/// george's CommType enum puts in the "type" field.
nonisolated enum CommType: String, Codable {
    case avatarRequest = "avatar_request"
    case avatarUpdate = "avatar_update"
    case browseDevices = "browse_devices"
    case debug = "debug"
    case deviceInfo = "device_info"
    case locationInfo = "location_info"
    case locationSharingGrant = "location_sharing_grant"
    case locationUpdateRequest = "location_update_request"
    case locationUpdateRequestReceived = "location_update_request_received"
    case locationSharingRevocation = "location_sharing_revocation"
    case scream = "scream"
    case screamBegan = "scream_began"
}

/// A LocationUpdateRequestAction is a reply to a location_update_request.
nonisolated enum LocationUpdateRequestAction: String {
    case tooSoon = "too_soon"
    case starting = "starting"
    case finished = "finished"
}

/// A MovementType describes how a user is moving. george always sends
/// "unknown"; the other values are the ones george can display.
nonisolated enum MovementType: String {
    case vehicle = "vehicle"
    case bicycle = "bicycle"
    case onFoot = "on_foot"
    case running = "running"
    case stationary = "stationary"
    case tilting = "tilting"
    case walking = "walking"
    case unknown = "unknown"
}

/// A DeviceInfo describes a device signed in to an account. It is sent to
/// your own account in reply to browse_devices.
nonisolated struct DeviceInfo: Codable, Equatable {
    var id: Data            // 8 random bytes, created once per installation
    var manufacturer: String
    var model: String
    var os: String
    var osVersion: String

    enum CodingKeys: String, CodingKey {
        case id = "id"
        case manufacturer = "manufacturer"
        case model = "model"
        case os = "os"
        case osVersion = "os_version"
    }
}

/// A UserComm is the plaintext of every message one Zood user sends another,
/// and of every location package dropped in a drop box. It is encrypted with
/// crypto_box before it leaves the device.
///
/// The JSON form matches george's io.pijun.george.api.UserComm. Which fields
/// are set depends on the type; isValid reports whether the fields required
/// by the type are present.
nonisolated struct UserComm: Codable, Equatable {
    var type: CommType

    var dropBox: Data? = nil        // location_sharing_grant: 16-byte box id
    var avatar: Data? = nil         // avatar_update: JPEG bytes

    // location_info
    var latitude: Double? = nil
    var longitude: Double? = nil
    var time: Int64? = nil          // milliseconds since 1970
    var accuracy: Double? = nil     // meters
    var speed: Double? = nil        // meters per second
    var bearing: Double? = nil      // degrees
    var movement: String? = nil     // a MovementType raw value
    var batteryLevel: Int? = nil    // -1...100
    var batteryCharging: Bool? = nil

    var locationUpdateRequestAction: String? = nil  // a LocationUpdateRequestAction raw value
    var debugData: String? = nil
    var deviceInfo: DeviceInfo? = nil

    enum CodingKeys: String, CodingKey {
        case type = "type"
        case dropBox = "drop_box"
        case avatar = "avatar"
        case latitude = "latitude"
        case longitude = "longitude"
        case time = "time"
        case accuracy = "accuracy"
        case speed = "speed"
        case bearing = "bearing"
        case movement = "movement"
        case batteryLevel = "battery_level"
        case batteryCharging = "battery_charging"
        case locationUpdateRequestAction = "location_update_request_action"
        case debugData = "debug_data"
        case deviceInfo = "device_info"
    }

    static func avatarRequest() -> UserComm {
        return UserComm(type: .avatarRequest)
    }

    static func avatarUpdate(jpeg: Data) -> UserComm {
        return UserComm(type: .avatarUpdate, avatar: jpeg)
    }

    static func deviceInfo(_ info: DeviceInfo) -> UserComm {
        return UserComm(type: .deviceInfo, deviceInfo: info)
    }

    static func locationSharingGrant(boxID: Data) -> UserComm {
        return UserComm(type: .locationSharingGrant, dropBox: boxID)
    }

    static func locationSharingRevocation() -> UserComm {
        return UserComm(type: .locationSharingRevocation)
    }

    static func locationUpdateRequest() -> UserComm {
        return UserComm(type: .locationUpdateRequest)
    }

    static func locationUpdateRequestReceived(_ action: LocationUpdateRequestAction) -> UserComm {
        return UserComm(type: .locationUpdateRequestReceived, locationUpdateRequestAction: action.rawValue)
    }

    static func screamBegan() -> UserComm {
        return UserComm(type: .screamBegan)
    }

    /// LocationInfo returns a location_info UserComm. timeMillis is the time
    /// of the fix, not the time of sending.
    static func locationInfo(latitude: Double, longitude: Double, timeMillis: Int64, accuracy: Double?, speed: Double?, bearing: Double?, batteryLevel: Int, batteryCharging: Bool) -> UserComm {
        var comm = UserComm(type: .locationInfo)
        comm.latitude = latitude
        comm.longitude = longitude
        comm.time = timeMillis
        comm.accuracy = accuracy
        comm.speed = speed
        if let bearing = bearing, bearing != 0 {
            comm.bearing = bearing
        }
        comm.movement = MovementType.unknown.rawValue
        comm.batteryLevel = batteryLevel
        comm.batteryCharging = batteryCharging
        return comm
    }

    /// IsValid reports whether the fields required by the type are present
    /// and in range. The rules are george's UserComm.isValid, except that a
    /// location_info must include latitude and longitude (george would read
    /// missing values as 0).
    func isValid() -> Bool {
        switch type {
        case .avatarRequest, .browseDevices, .locationSharingRevocation, .locationUpdateRequest, .scream, .screamBegan:
            return true
        case .avatarUpdate:
            return avatar != nil
        case .debug:
            return debugData != nil
        case .deviceInfo:
            return deviceInfo != nil
        case .locationSharingGrant:
            guard let dropBox = dropBox else {
                return false
            }
            return dropBox.count == Constants.dropBoxIDLength
        case .locationInfo:
            guard let latitude = latitude, let longitude = longitude, let time = time else {
                return false
            }
            if latitude < -90 || latitude > 90 {
                return false
            }
            if longitude < -180 || longitude > 180 {
                return false
            }
            if time <= 0 {
                return false
            }
            if let batteryLevel = batteryLevel {
                if batteryLevel < -1 || batteryLevel > 100 {
                    return false
                }
            }
            return true
        case .locationUpdateRequestReceived:
            guard let action = locationUpdateRequestAction else {
                return false
            }
            return LocationUpdateRequestAction(rawValue: action) != nil
        }
    }

    /// Encoded returns the JSON form of the UserComm, ready to be encrypted.
    func encoded() throws -> Data {
        return try WireJSON.encoder().encode(self)
    }

    /// Decode parses a decrypted UserComm. It throws a DecodingError for JSON
    /// that doesn't match the format, including an unknown type. Callers
    /// still need to check isValid.
    static func decode(_ data: Data) throws -> UserComm {
        return try WireJSON.decoder().decode(UserComm.self, from: data)
    }
}
