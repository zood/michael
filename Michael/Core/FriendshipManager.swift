import Foundation

/// FriendshipError reports why a friendship change failed.
nonisolated enum FriendshipError: Error, Equatable {
    case notSignedIn
    case userNotFound
}

/// FriendshipManager adds and removes friends and turns location sharing
/// on and off.
///
/// There is no friend request. Adding a friend starts sharing our location
/// with them by sending a location_sharing_grant with a new drop box id. The
/// friend sees our location once their app processes the grant, and shares
/// theirs back by doing the same.
final class FriendshipManager {
    private let database: Database
    private let accountStore: AccountStore
    private let taskSender: TaskSender
    private let avatarManager: AvatarManager
    private let backupScheduler: BackupScheduler
    private let server: ServerConfig

    init(database: Database, accountStore: AccountStore, taskSender: TaskSender, avatarManager: AvatarManager,
         backupScheduler: BackupScheduler, server: ServerConfig = ServerConfig.production) {
        self.database = database
        self.accountStore = accountStore
        self.taskSender = taskSender
        self.avatarManager = avatarManager
        self.backupScheduler = backupScheduler
        self.server = server
    }

    /// FindUser returns the user with username, looking it up on oscar and
    /// storing it if it isn't stored yet. It returns nil when there is no
    /// such user.
    func findUser(username rawUsername: String) async throws -> UserRecord? {
        let username = AuthenticationManager.normalizedUsername(rawUsername)
        if let user = try database.user(username: username) {
            return user
        }
        let account = try signedInAccount()

        let result: SearchUserResult
        do {
            result = try await OscarClient(accessToken: account.accessToken, server: server).searchUser(username: username)
        } catch let error as OscarError {
            if error.code == OscarErrorCode.userNotFound {
                return nil
            }
            throw error
        }
        // Check that the server answered for the name it was asked.
        if result.username.lowercased() != username {
            return nil
        }
        // Another lookup may have stored the user while this one waited.
        return try database.findOrAddUser(userID: result.id, username: result.username, publicKey: result.publicKey)
    }

    /// AddFriend starts sharing our location with user. If we already share
    /// with them, the existing grant is sent again in case the first one was
    /// lost.
    func addFriend(_ user: UserRecord) throws {
        let account = try signedInAccount()
        if let friend = try database.friend(user: user), let boxID = friend.sendingBoxID {
            try taskSender.encryptAndEnqueue(UserComm.locationSharingGrant(boxID: boxID), to: user, account: account, urgent: false, isTransient: false)
            return
        }
        try startSharing(with: user, account: account)
    }

    /// StartSharing shares our location with user using a new drop box.
    func startSharing(with user: UserRecord) throws {
        try startSharing(with: user, account: try signedInAccount())
    }

    private func startSharing(with user: UserRecord, account: Account) throws {
        let boxID = Sodium.randomBytes(count: Constants.dropBoxIDLength)
        try database.startSharing(with: user, boxID: boxID)
        try taskSender.encryptAndEnqueue(UserComm.locationSharingGrant(boxID: boxID), to: user, account: account, urgent: false, isTransient: false)
        try avatarManager.sendMyAvatar(to: user, account: account)
        backupScheduler.schedule()
    }

    /// StopSharing stops sending our location to user and tells them so.
    func stopSharing(with user: UserRecord) throws {
        let account = try signedInAccount()
        try database.stopSharing(with: user)
        backupScheduler.schedule()
        try taskSender.encryptAndEnqueue(UserComm.locationSharingRevocation(), to: user, account: account, urgent: false, isTransient: false)
    }

    /// RemoveFriend stops sharing with the friend (if we share) and deletes
    /// the friend. The friend's own sharing doesn't change, but their
    /// location is no longer received, because their drop box id is deleted
    /// with the friend.
    func removeFriend(_ friend: FriendRecord) throws {
        if friend.sendingBoxID != nil {
            try stopSharing(with: friend.user)
        }
        try database.removeFriend(friend)
        // The backup is scheduled after the removal so that it doesn't
        // contain the friend. A backup taken earlier would bring the friend
        // back at the next login.
        backupScheduler.schedule()
    }

    private func signedInAccount() throws -> Account {
        guard let account = try accountStore.load() else {
            throw FriendshipError.notSignedIn
        }
        return account
    }
}

/// AvatarManager sets the account's own avatar and sends it to friends.
final class AvatarManager {
    private let database: Database
    private let accountStore: AccountStore
    private let taskSender: TaskSender
    private let avatarStore: AvatarStore
    private let backupScheduler: BackupScheduler

    init(database: Database, accountStore: AccountStore, taskSender: TaskSender, avatarStore: AvatarStore, backupScheduler: BackupScheduler) {
        self.database = database
        self.accountStore = accountStore
        self.taskSender = taskSender
        self.avatarStore = avatarStore
        self.backupScheduler = backupScheduler
    }

    /// SetMyAvatar stores jpeg as the account's avatar, sends it to every
    /// friend we share with, and updates the backup. It returns false when
    /// jpeg isn't an image.
    func setMyAvatar(_ jpeg: Data) throws -> Bool {
        let saved = try avatarStore.saveMine(jpeg)
        if !saved {
            return false
        }
        if let account = try accountStore.load() {
            for friend in try database.friendsToShareWith() {
                try sendMyAvatar(to: friend.user, account: account)
            }
        }
        backupScheduler.schedule()
        return true
    }

    /// SendMyAvatar queues the account's avatar for user. It does nothing
    /// when the account has no avatar.
    func sendMyAvatar(to user: UserRecord, account: Account) throws {
        guard let avatar = avatarStore.loadMine() else {
            return
        }
        try taskSender.encryptAndEnqueue(UserComm.avatarUpdate(jpeg: avatar), to: user, account: account, urgent: false, isTransient: false)
    }
}
