import Foundation

/// A MessageResult is the outcome of processing one incoming message.
nonisolated enum MessageResult: Equatable {
    case success
    case invalidSenderID
    case notLoggedIn
    case accountUnreadable
    case unknownSender
    case decryptionFailed
    case invalidCommunication
    case notAFriend
    case networkError
    case serverError
    case databaseError

    /// IsTemporary reports whether processing the message again later might
    /// succeed. Messages with any other result are deleted from oscar.
    var isTemporary: Bool {
        switch self {
        case .networkError, .serverError, .accountUnreadable, .databaseError:
            return true
        default:
            return false
        }
    }
}

/// A MessageEvent describes a change caused by an incoming message, for the
/// UI and the location code.
nonisolated enum MessageEvent: Equatable {
    case friendLocationUpdated(friendID: Int64)
    case friendsChanged
    case avatarUpdated(username: String)
    case locationUpdateRequestAnswered(friendID: Int64, action: LocationUpdateRequestAction)
}

/// MessageProcessor decrypts and acts on messages from other users and from
/// the account's other devices, and on location packages from drop boxes.
final class MessageProcessor {
    private let database: Database
    private let accountStore: AccountStore
    private let taskSender: TaskSender
    private let avatarStore: AvatarStore
    private let backupScheduler: BackupScheduler
    private let preferences: Preferences
    private let server: ServerConfig

    /// OnEvent is called after a message changes data shown in the UI.
    var onEvent: ((MessageEvent) -> Void)?

    /// OnLocationUpdateRequest is called when a friend we share with asks
    /// for a fresh location. The handler replies to the friend. When there
    /// is no handler, the request is answered with "finished" right away.
    var onLocationUpdateRequest: ((UserRecord) -> Void)?

    init(database: Database, accountStore: AccountStore, taskSender: TaskSender, avatarStore: AvatarStore,
         backupScheduler: BackupScheduler, preferences: Preferences, server: ServerConfig = ServerConfig.production) {
        self.database = database
        self.accountStore = accountStore
        self.taskSender = taskSender
        self.avatarStore = avatarStore
        self.backupScheduler = backupScheduler
        self.preferences = preferences
        self.server = server
    }

    // MARK: - Entry points

    /// retrieves and processes messages directly from the API server
    func retrieveAndProcessMessages() async {
        let account: Account?
        do {
            account = try accountStore.load()
        } catch {
            return
        }
        guard let account = account else {
            return
        }

        let messages: [Message]
        do {
            messages = try await OscarClient(accessToken: account.accessToken, server: server).messages()
        } catch {
            // Messages stay on the server until the next try.
            return
        }

        for message in messages {
            let result = await decryptAndProcess(senderID: message.senderID, cipherText: message.cipherText, nonce: message.nonce)
            if result.isTemporary {
                return
            }
            queueDelete(messageID: message.id)
        }
    }

    /// processes a message received via the websocket or a push notification.
    func processPushedMessage(_ pushed: PushedMessage) async -> MessageResult {
        let result = await decryptAndProcess(senderID: pushed.senderID, cipherText: pushed.cipherText, nonce: pushed.nonce)
        if !result.isTemporary, let idString = pushed.id, let id = Int64(idString), id != 0 {
            queueDelete(messageID: id)
        }
        return result
    }

    /// handles a package from a drop box that we're watching
    func processPackage(boxID: Data, package: Data) -> MessageResult {
        let account: Account?
        do {
            account = try accountStore.load()
        } catch {
            return .accountUnreadable
        }
        guard let account = account else {
            return .notLoggedIn
        }
        let friend: FriendRecord?
        do {
            friend = try database.friend(receivingBoxID: boxID)
        } catch {
            return .databaseError
        }
        guard let friend = friend else {
            return .notAFriend
        }

        let encrypted: EncryptedData
        let comm: UserComm
        do {
            encrypted = try WireJSON.decoder().decode(EncryptedData.self, from: package)
        } catch {
            return .invalidCommunication
        }
        do {
            let plaintext = try Sodium.publicKeyDecrypt(cipherText: encrypted.cipherText, nonce: encrypted.nonce, senderPublicKey: friend.user.publicKey, receiverSecretKey: account.secretKey)
            comm = try UserComm.decode(plaintext)
        } catch is SodiumError {
            return .decryptionFailed
        } catch {
            return .invalidCommunication
        }
        if comm.type != .locationInfo || !comm.isValid() {
            return .invalidCommunication
        }
        return storeLocation(comm, friend: friend)
    }

    /// DecryptAndProcess decrypts a message from senderID and acts on it.
    ///
    /// A sender this device hasn't seen before is looked up on oscar and
    /// stored (trust on first use).
    func decryptAndProcess(senderID: Data, cipherText: Data, nonce: Data) async -> MessageResult {
        if senderID.count != Constants.userIDLength {
            return .invalidSenderID
        }
        if cipherText.isEmpty || nonce.isEmpty {
            return .invalidCommunication
        }
        let account: Account?
        do {
            account = try accountStore.load()
        } catch {
            return .accountUnreadable
        }
        guard let account = account else {
            return .notLoggedIn
        }

        if senderID == account.userID {
            return processMessageFromSelf(cipherText: cipherText, nonce: nonce, account: account)
        }

        let user: UserRecord
        switch await findOrFetchUser(userID: senderID, account: account) {
        case .found(let found):
            user = found
        case .failed(let result):
            return result
        }

        let comm: UserComm
        do {
            let plaintext = try Sodium.publicKeyDecrypt(cipherText: cipherText, nonce: nonce, senderPublicKey: user.publicKey, receiverSecretKey: account.secretKey)
            comm = try UserComm.decode(plaintext)
        } catch is SodiumError {
            return .decryptionFailed
        } catch {
            return .invalidCommunication
        }
        if !comm.isValid() {
            return .invalidCommunication
        }

        switch comm.type {
        case .avatarRequest:
            return handleAvatarRequest(from: user, account: account)
        case .avatarUpdate:
            return handleAvatarUpdate(comm, from: user)
        case .locationSharingGrant:
            return handleLocationSharingGrant(comm, from: user)
        case .locationSharingRevocation:
            return handleLocationSharingRevocation(from: user)
        case .locationInfo:
            return handleLocationInfo(comm, from: user)
        case .locationUpdateRequest:
            return handleLocationUpdateRequest(from: user, account: account)
        case .locationUpdateRequestReceived:
            return handleLocationUpdateRequestReceived(comm, from: user)
        case .debug:
            return .success
        case .browseDevices, .deviceInfo, .scream, .screamBegan:
            // Only valid between devices of the same account.
            return .invalidCommunication
        }
    }

    // MARK: - Users

    private enum UserLookup {
        case found(UserRecord)
        case failed(MessageResult)
    }

    private func findOrFetchUser(userID: Data, account: Account) async -> UserLookup {
        do {
            if let user = try database.user(userID: userID) {
                return .found(user)
            }
        } catch {
            return .failed(.databaseError)
        }

        let info: UserInfo
        do {
            info = try await OscarClient(accessToken: account.accessToken, server: server).userInfo(userID: userID)
        } catch let error as OscarError {
            switch error {
            case .network:
                return .failed(.networkError)
            case .server(let status, let response):
                if let response = response {
                    if response.code == OscarErrorCode.invalidAccessToken {
                        return .failed(.notLoggedIn)
                    }
                    if response.code == OscarErrorCode.userNotFound {
                        return .failed(.unknownSender)
                    }
                }
                if status >= 500 {
                    return .failed(.serverError)
                }
                return .failed(.unknownSender)
            case .invalidResponse:
                return .failed(.unknownSender)
            }
        } catch {
            return .failed(.serverError)
        }

        do {
            // Another copy of this message, or another message from the same
            // sender, may have stored them while this lookup waited.
            let user = try database.findOrAddUser(userID: userID, username: info.username, publicKey: info.publicKey)
            backupScheduler.schedule()
            return .found(user)
        } catch {
            return .failed(.databaseError)
        }
    }

    // MARK: - Handlers

    private func handleAvatarRequest(from user: UserRecord, account: Account) -> MessageResult {
        // Only friends we share with get our avatar.
        let friend: FriendRecord?
        do {
            friend = try database.friend(user: user)
        } catch {
            return .databaseError
        }
        guard let friend = friend, friend.sendingBoxID != nil else {
            return .success
        }
        guard let avatar = avatarStore.loadMine() else {
            return .success
        }
        do {
            try taskSender.encryptAndEnqueue(UserComm.avatarUpdate(jpeg: avatar), to: user, account: account, urgent: false, isTransient: false)
        } catch {
            return .databaseError
        }
        return .success
    }

    private func handleAvatarUpdate(_ comm: UserComm, from user: UserRecord) -> MessageResult {
        guard let avatar = comm.avatar else {
            return .invalidCommunication
        }
        let friend: FriendRecord?
        do {
            friend = try database.friend(user: user)
        } catch {
            return .databaseError
        }
        if friend == nil {
            // Avatars are kept only for friends.
            return .success
        }
        do {
            if try avatarStore.save(avatar, username: user.username) {
                emit(.avatarUpdated(username: user.username))
            }
        } catch {
            return .databaseError
        }
        return .success
    }

    private func handleLocationSharingGrant(_ comm: UserComm, from user: UserRecord) -> MessageResult {
        guard let boxID = comm.dropBox else {
            return .invalidCommunication
        }
        do {
            try database.sharingGranted(by: user, boxID: boxID)
        } catch {
            return .databaseError
        }
        backupScheduler.schedule()
        emit(.friendsChanged)
        return .success
    }

    private func handleLocationSharingRevocation(from user: UserRecord) -> MessageResult {
        do {
            try database.sharingRevoked(by: user)
        } catch {
            return .databaseError
        }
        backupScheduler.schedule()
        emit(.friendsChanged)
        return .success
    }

    private func handleLocationInfo(_ comm: UserComm, from user: UserRecord) -> MessageResult {
        let friend: FriendRecord?
        do {
            friend = try database.friend(user: user)
        } catch {
            return .databaseError
        }
        guard let friend = friend else {
            return .notAFriend
        }
        return storeLocation(comm, friend: friend)
    }

    private func handleLocationUpdateRequest(from user: UserRecord, account: Account) -> MessageResult {
        // Only friends we share with may ask for our location.
        let friend: FriendRecord?
        do {
            friend = try database.friend(user: user)
        } catch {
            return .databaseError
        }
        guard let friend = friend, friend.sendingBoxID != nil else {
            return .success
        }
        if let onLocationUpdateRequest = onLocationUpdateRequest {
            onLocationUpdateRequest(user)
            return .success
        }
        do {
            try taskSender.encryptAndEnqueue(UserComm.locationUpdateRequestReceived(.finished), to: user, account: account, urgent: true, isTransient: true)
        } catch {
            return .databaseError
        }
        return .success
    }

    private func handleLocationUpdateRequestReceived(_ comm: UserComm, from user: UserRecord) -> MessageResult {
        guard let actionName = comm.locationUpdateRequestAction, let action = LocationUpdateRequestAction(rawValue: actionName) else {
            return .invalidCommunication
        }
        let friend: FriendRecord?
        do {
            friend = try database.friend(user: user)
        } catch {
            return .databaseError
        }
        guard let friend = friend, friend.receivingBoxID != nil else {
            return .success
        }
        emit(.locationUpdateRequestAnswered(friendID: friend.id, action: action))
        return .success
    }

    private func processMessageFromSelf(cipherText: Data, nonce: Data, account: Account) -> MessageResult {
        let comm: UserComm
        do {
            let plaintext = try Sodium.publicKeyDecrypt(cipherText: cipherText, nonce: nonce, senderPublicKey: account.publicKey, receiverSecretKey: account.secretKey)
            comm = try UserComm.decode(plaintext)
        } catch is SodiumError {
            return .decryptionFailed
        } catch {
            return .invalidCommunication
        }
        if !comm.isValid() {
            return .invalidCommunication
        }

        switch comm.type {
        case .browseDevices:
            let ownUser = UserRecord(id: 0, userID: account.userID, username: account.username, publicKey: account.publicKey)
            let info = currentDeviceInfo(id: preferences.deviceID())
            do {
                try taskSender.encryptAndEnqueue(UserComm.deviceInfo(info), to: ownUser, account: account, urgent: true, isTransient: true)
            } catch {
                return .databaseError
            }
            return .success
        case .deviceInfo:
            // Replies from the account's other devices are for the web client.
            return .success
        case .scream:
            // "Find my phone" can't play a sound from the background on iOS.
            return .success
        default:
            return .invalidCommunication
        }
    }

    // MARK: - Helpers

    private func storeLocation(_ comm: UserComm, friend: FriendRecord) -> MessageResult {
        guard let latitude = comm.latitude, let longitude = comm.longitude, let time = comm.time else {
            return .invalidCommunication
        }
        let location = FriendLocation(friendID: friend.id, latitude: latitude, longitude: longitude, time: time,
                                      accuracy: comm.accuracy, speed: comm.speed, bearing: comm.bearing, movement: comm.movement,
                                      batteryLevel: comm.batteryLevel, batteryCharging: comm.batteryCharging)
        do {
            try database.setFriendLocation(location)
        } catch {
            return .databaseError
        }
        emit(.friendLocationUpdated(friendID: friend.id))
        return .success
    }

    private func queueDelete(messageID: Int64) {
        // A message that isn't deleted is downloaded and processed again
        // later. Every handler is safe to repeat.
        try? taskSender.enqueue(QueuedTask.deleteMessage(id: messageID))
    }

    private func emit(_ event: MessageEvent) {
        if let onEvent = onEvent {
            onEvent(event)
        }
    }
}
