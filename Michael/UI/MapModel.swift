import CoreLocation
import Foundation
import Observation

/// A FriendItem is a friend shown on the map and in the friends bar.
struct FriendItem: Identifiable, Equatable {
    var friend: FriendRecord
    var location: FriendLocation?
    var avatar: Data?

    var id: Int64 {
        return friend.id
    }
}

/// An UpdateStatus is the state of a request for a friend's fresh location.
enum UpdateStatus {
    case notRequested
    /// Sent less than 15 seconds ago, with no reply.
    case requested
    /// Sent 15 to 60 seconds ago, with no reply.
    case unresponsive
    /// The friend's app is getting a location.
    case acknowledged
    /// The friend's app answered too_soon. It sent a location recently.
    case denied
    case fulfilled
}

/// A CameraCommand moves the map camera. Each command has a new id, so the
/// map view can tell a new command from one it already carried out.
struct CameraCommand: Equatable {
    enum Kind: Equatable {
        /// Fly to a point, zooming in to at least level 15 and facing north
        /// with no tilt.
        case flyTo
        /// Move the center to a point over 0.1 s, keeping the zoom.
        case follow
    }

    var id: Int
    var kind: Kind
    var latitude: Double
    var longitude: Double
}

/// What the camera keeps centered.
enum FollowTarget: Equatable {
    case none
    case me
    case friend(Int64)
}

/// MapModel holds the state of the map screen and runs its connections. These
/// are the websocket for friends' locations and messages, and location
/// updates while the screen is visible.
@Observable
final class MapModel {
    private(set) var friends: [FriendItem] = []
    private(set) var selectedFriendID: Int64?
    private(set) var myLocation: CLLocation?
    private(set) var isConnected = true
    private(set) var authorizationStatus = CLAuthorizationStatus.notDetermined
    private(set) var cameraCommand: CameraCommand?
    private(set) var followTarget = FollowTarget.none

    private let database: Database
    private let accountStore: AccountStore
    private let avatarStore: AvatarStore
    private let taskSender: TaskSender
    private let messageProcessor: MessageProcessor
    private let friendshipManager: FriendshipManager
    private let locationUploader: LocationUploader
    private let defaults: UserDefaults
    private let socket = SocketClient()
    private let locationProvider = LocationProvider()

    /// OnSessionExpired is called when oscar rejects the access token.
    var onSessionExpired: (() -> Void)?

    private var isRunning = false
    /// ContinuousLocation is true during a timed share, so location keeps
    /// running (and uploading) when the map isn't visible or the app is in
    /// the background.
    private var continuousLocation = false
    private var reconnectTask: Task<Void, Never>?
    /// LastPushedMessage processes the last message pushed over the
    /// websocket. Each message waits for the one before it, so they're
    /// processed one at a time in the order they arrived. Side by side, two
    /// messages from a new sender (a sharing grant and an avatar) would both
    /// look the sender up.
    private var lastPushedMessage: Task<Void, Never>?
    private var nextCommandID = 1
    private var requestTimes: [Int64: Int64] = [:]
    private var replies: [Int64: (time: Int64, action: LocationUpdateRequestAction)] = [:]
    private var lastUploadedLocation: CLLocation?
    /// CentersOnFirstFix is true when there was no saved camera at start,
    /// so the map shows the user's surroundings once a fix arrives.
    private var centersOnFirstFix = false

    init(database: Database, accountStore: AccountStore, avatarStore: AvatarStore, taskSender: TaskSender,
         messageProcessor: MessageProcessor, friendshipManager: FriendshipManager, locationUploader: LocationUploader,
         defaults: UserDefaults) {
        self.database = database
        self.accountStore = accountStore
        self.avatarStore = avatarStore
        self.taskSender = taskSender
        self.messageProcessor = messageProcessor
        self.friendshipManager = friendshipManager
        self.locationUploader = locationUploader
        self.defaults = defaults

        messageProcessor.onEvent = { [weak self] event in
            self?.handle(event)
        }
        socket.onFrame = { [weak self] frame in
            self?.handle(frame)
        }
        socket.onDisconnect = { [weak self] reason in
            self?.socketDisconnected(reason)
        }
        locationProvider.onLocation = { [weak self] location in
            self?.locationUpdated(location)
        }
        locationProvider.onAuthorizationChange = { [weak self] status in
            self?.authorizationStatus = status
        }
    }

    // MARK: - Running

    /// Start connects to oscar and starts location updates. Call it when the
    /// map screen becomes visible in the foreground.
    func start() {
        if isRunning {
            return
        }
        isRunning = true
        if savedCamera() == nil {
            centersOnFirstFix = true
        }
        reloadFriends()
        connect()
        locationProvider.start()
        Task {
            await messageProcessor.retrieveAndProcessMessages()
            await taskSender.sendPendingTasks()
        }
    }

    /// Stop disconnects and stops location updates. Call it when the map
    /// screen goes away or the app leaves the foreground.
    func stop() {
        if !isRunning {
            return
        }
        isRunning = false
        if let reconnectTask = reconnectTask {
            reconnectTask.cancel()
        }
        socket.disconnect()
        if !continuousLocation {
            locationProvider.stop()
        }
    }

    /// SetContinuousLocation keeps location running in the background while
    /// on, for a timed share.
    func setContinuousLocation(_ continuous: Bool) {
        continuousLocation = continuous
        locationProvider.setContinuous(continuous)
        if !continuous && !isRunning {
            locationProvider.stop()
        }
    }

    /// LoadAccount returns the signed-in account. An account file that can't
    /// be read is treated as signed out.
    private func loadAccount() -> Account? {
        do {
            return try accountStore.load()
        } catch {
            return nil
        }
    }

    private func connect() {
        guard let account = loadAccount() else {
            return
        }
        var boxIDs: [Data] = []
        for item in friends {
            if let boxID = item.friend.receivingBoxID {
                boxIDs.append(boxID)
            }
        }
        socket.connect(accessToken: account.accessToken, boxIDs: boxIDs)
        DebugLog.write("socket: connecting, watching \(boxIDs.count) boxes")
        isConnected = true
    }

    private func socketDisconnected(_ reason: SocketDisconnection) {
        switch reason {
        case .closedByClient:
            return
        case .invalidAccessToken:
            DebugLog.write("socket: access token rejected")
            if let onSessionExpired = onSessionExpired {
                onSessionExpired()
            }
        case .network:
            if !isRunning {
                return
            }
            isConnected = false
            DebugLog.write("socket: connection lost; retrying in 5 s")
            // Try again after 5 seconds while the app is visible.
            reconnectTask = Task {
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    return
                }
                if isRunning {
                    connect()
                }
            }
        }
    }

    // MARK: - Location permission

    var locationDenied: Bool {
        return authorizationStatus == .denied || authorizationStatus == .restricted
    }

    /// NeedsAlwaysPermission reports whether sharing with friends needs the
    /// user to allow location access Always. The question is asked only once
    /// the user has a friend.
    var needsAlwaysPermission: Bool {
        return !friends.isEmpty && authorizationStatus == .authorizedWhenInUse
    }

    /// HasAskedForAlways reports whether the app already showed iOS's Always
    /// prompt, which iOS shows only once.
    var hasAskedForAlways: Bool {
        return defaults.bool(forKey: "asked_always_location")
    }

    func requestAlwaysPermission() {
        defaults.set(true, forKey: "asked_always_location")
        locationProvider.requestAlways()
    }

    // MARK: - Data

    /// ReloadFriends reads the friends, their locations and avatars from the
    /// database, and watches any drop box the socket isn't watching yet.
    func reloadFriends() {
        var items: [FriendItem] = []
        do {
            for friend in try database.friends() {
                let location = try database.friendLocation(friendID: friend.id)
                items.append(FriendItem(friend: friend, location: location, avatar: avatarStore.load(username: friend.user.username)))
            }
        } catch {
            return
        }
        friends = items

        for item in items {
            if let boxID = item.friend.receivingBoxID {
                socket.watch(boxID: boxID)
            }
        }
        if let selected = selectedFriendID, friend(id: selected) == nil {
            deselectFriend()
        }
    }

    func friend(id: Int64) -> FriendItem? {
        for item in friends {
            if item.id == id {
                return item
            }
        }
        return nil
    }

    private func handle(_ frame: SocketFrame) {
        switch frame {
        case .package(let boxID, let package):
            _ = messageProcessor.processPackage(boxID: boxID, package: package)
        case .pushedMessage(let message):
            let previous = lastPushedMessage
            lastPushedMessage = Task {
                if let previous = previous {
                    await previous.value
                }
                _ = await messageProcessor.processPushedMessage(message)
            }
        }
    }

    private func handle(_ event: MessageEvent) {
        switch event {
        case .friendLocationUpdated(let friendID):
            reloadFriends()
            if followTarget == .friend(friendID), let item = friend(id: friendID), let location = item.location {
                moveCamera(.follow, latitude: location.latitude, longitude: location.longitude)
            }
        case .friendsChanged, .avatarUpdated:
            reloadFriends()
        case .locationUpdateRequestAnswered(let friendID, let action):
            replies[friendID] = (currentTimeMillis(), action)
            DebugLog.write("request: friend \(friendID) answered \(action.rawValue)")
        }
    }

    // MARK: - Selection and camera

    func selectFriend(id: Int64) {
        guard let item = friend(id: id) else {
            return
        }
        let wasSelected = selectedFriendID == id
        selectedFriendID = id
        followTarget = .friend(id)

        if let location = item.location {
            if wasSelected {
                moveCamera(.follow, latitude: location.latitude, longitude: location.longitude)
            } else {
                moveCamera(.flyTo, latitude: location.latitude, longitude: location.longitude)
            }
            // A location older than 20 minutes is refreshed right away.
            if !wasSelected && currentTimeMillis() - location.time > 20 * 60 * 1000 {
                requestLocation(friendID: id)
            }
        }
    }

    func deselectFriend() {
        selectedFriendID = nil
        if case .friend = followTarget {
            followTarget = .none
        }
    }

    /// MapTapped handles a tap on the map away from any friend.
    func mapTapped() {
        deselectFriend()
        followTarget = .none
    }

    /// UserMovedMap stops following when the user pans, zooms or rotates.
    func userMovedMap() {
        followTarget = .none
    }

    /// CenterOnMe flies to the user's location and keeps it centered.
    func centerOnMe() {
        deselectFriend()
        followTarget = .me
        if let location = myLocation {
            moveCamera(.flyTo, latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
        }
    }

    private func moveCamera(_ kind: CameraCommand.Kind, latitude: Double, longitude: Double) {
        cameraCommand = CameraCommand(id: nextCommandID, kind: kind, latitude: latitude, longitude: longitude)
        nextCommandID += 1
    }

    // MARK: - Saved camera

    /// A SavedCamera is the camera position kept between launches.
    struct SavedCamera {
        var latitude: Double
        var longitude: Double
        var zoom: Double
        var bearing: Double
    }

    func savedCamera() -> SavedCamera? {
        if !defaults.bool(forKey: "camera_saved") {
            return nil
        }
        return SavedCamera(latitude: defaults.double(forKey: "camera_latitude"),
                           longitude: defaults.double(forKey: "camera_longitude"),
                           zoom: defaults.double(forKey: "camera_zoom"),
                           bearing: defaults.double(forKey: "camera_bearing"))
    }

    /// ForgetAccount clears what the map holds for an account that signed
    /// out, so the next sign-in starts fresh, at the user's location.
    func forgetAccount() {
        friends = []
        selectedFriendID = nil
        followTarget = .none
        cameraCommand = nil
        requestTimes = [:]
        replies = [:]
        lastUploadedLocation = nil
        defaults.set(false, forKey: "camera_saved")
    }

    func saveCamera(_ camera: SavedCamera) {
        defaults.set(true, forKey: "camera_saved")
        defaults.set(camera.latitude, forKey: "camera_latitude")
        defaults.set(camera.longitude, forKey: "camera_longitude")
        defaults.set(camera.zoom, forKey: "camera_zoom")
        defaults.set(camera.bearing, forKey: "camera_bearing")
    }

    // MARK: - My location

    private func locationUpdated(_ location: CLLocation) {
        myLocation = location
        if followTarget == .me {
            moveCamera(.follow, latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
        }
        // After signing in there is no saved camera; show the user's
        // surroundings instead of the whole world.
        if centersOnFirstFix {
            centersOnFirstFix = false
            moveCamera(.flyTo, latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
        }
        uploadIfNeeded(location)
    }

    /// UploadIfNeeded shares location with friends when it is at least 5
    /// seconds newer or 10 meters away from the last upload. This keeps the
    /// map live while using less battery and data than uploading every fix.
    private func uploadIfNeeded(_ location: CLLocation) {
        if let last = lastUploadedLocation {
            let age = location.timestamp.timeIntervalSince(last.timestamp)
            if age < 5 && location.distance(from: last) < 10 {
                return
            }
        }
        lastUploadedLocation = location

        var speed: Double? = nil
        if location.speed >= 0 {
            speed = location.speed
        }
        var bearing: Double? = nil
        if location.course >= 0 {
            bearing = location.course
        }
        var accuracy: Double? = nil
        if location.horizontalAccuracy >= 0 {
            accuracy = location.horizontalAccuracy
        }
        let fix = LocationFix(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                              timeMillis: Int64(location.timestamp.timeIntervalSince1970 * 1000),
                              accuracy: accuracy, speed: speed, bearing: bearing)
        let battery = currentBatteryState()
        Task {
            // The uploader logs why a fix wasn't sent.
            _ = await locationUploader.upload(fix, battery: battery)
        }
    }

    // MARK: - Friend actions

    /// RequestLocation asks a friend's app for a fresh location.
    func requestLocation(friendID: Int64) {
        guard let item = friend(id: friendID), let account = loadAccount() else {
            return
        }
        do {
            try taskSender.encryptAndEnqueue(UserComm.locationUpdateRequest(), to: item.friend.user, account: account, urgent: true, isTransient: true)
        } catch {
            return
        }
        requestTimes[friendID] = currentTimeMillis()
        replies[friendID] = nil
        DebugLog.write("request: asked \(item.friend.user.username) for a location")
    }

    /// UpdateStatus returns the state of the last location request to a
    /// friend.
    func updateStatus(friendID: Int64, now: Int64) -> UpdateStatus {
        guard let requested = requestTimes[friendID], now - requested < 120_000 else {
            return .notRequested
        }
        if let reply = replies[friendID], reply.time >= requested {
            switch reply.action {
            case .starting:
                return .acknowledged
            case .finished:
                return .fulfilled
            case .tooSoon:
                return .denied
            }
        }
        let elapsed = now - requested
        if elapsed < 15_000 {
            return .requested
        }
        if elapsed < 60_000 {
            return .unresponsive
        }
        return .notRequested
    }

    func setSharing(_ isSharing: Bool, with item: FriendItem) throws {
        if isSharing {
            try friendshipManager.startSharing(with: item.friend.user)
        } else {
            try friendshipManager.stopSharing(with: item.friend.user)
        }
        reloadFriends()
    }

    func removeFriend(_ item: FriendItem) throws {
        try friendshipManager.removeFriend(item.friend)
        reloadFriends()
    }
}
