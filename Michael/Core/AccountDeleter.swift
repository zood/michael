import Foundation

/// An AccountDeletionStep is what deleting the account is doing, for the
/// progress shown to the user.
nonisolated enum AccountDeletionStep: Equatable {
    /// Telling friends that sharing has stopped.
    case revokingSharing
    /// Deleting the account on the server.
    case deleting
    /// Waiting to try again after a request didn't reach the server.
    case waitingForConnection
    /// Waiting to try again after the server failed.
    case waitingForServer
}

/// An AccountDeletionError is why the account couldn't be deleted.
nonisolated enum AccountDeletionError: Error {
    /// The access token was rejected because the session had expired. The
    /// user must sign in again to delete the account.
    case sessionExpired
    /// The server refused to delete the account, with its message.
    case refused(String)
}

/// AccountDeleter deletes the signed-in account. It tells every friend we
/// share with that sharing has stopped, then deletes the account on oscar.
///
/// It sends the revocations itself rather than queuing them, and only
/// deletes the account once all of them have gone out, because the account's
/// access token stops working with it. A friend who never got one would
/// keep seeing the deleted account's last location.
///
/// Each request is retried until it succeeds, so without a connection this
/// waits until there is one. The user started the deletion and waits for it
/// on screen, so nothing is saved to resume it after the app quits.
final class AccountDeleter {
    private let database: Database
    private let accountStore: AccountStore
    private let server: ServerConfig

    /// The wait before the first retry. It doubles for each retry after
    /// that, up to longestRetryDelay. Tests shorten both.
    var firstRetryDelay = Duration.milliseconds(500)
    var longestRetryDelay = Duration.seconds(60)

    init(database: Database, accountStore: AccountStore, server: ServerConfig = ServerConfig.production) {
        self.database = database
        self.accountStore = accountStore
        self.server = server
    }

    /// Run deletes the account, calling onStep as it moves between steps.
    /// It returns once oscar has deleted the account; the caller then signs
    /// out. It does nothing when no one is signed in.
    func run(onStep: (AccountDeletionStep) -> Void) async throws {
        guard let account = try accountStore.load() else {
            return
        }
        let client = OscarClient(accessToken: account.accessToken, server: server)

        for friend in try database.friendsToShareWith() {
            onStep(.revokingSharing)
            let comm = UserComm.locationSharingRevocation()
            let encrypted = try Sodium.publicKeyEncrypt(message: try comm.encoded(), receiverPublicKey: friend.user.publicKey,
                                                        senderSecretKey: account.secretKey)
            let message = OutboundMessage(cipherText: encrypted.cipherText, nonce: encrypted.nonce, urgent: false, isTransient: false)
            var delay = firstRetryDelay
            var sent = false
            while !sent {
                do {
                    try await client.sendMessage(toUserID: friend.user.userID, message)
                    sent = true
                } catch let error as OscarError {
                    switch classify(error) {
                    case .retry(let waitingStep):
                        onStep(waitingStep)
                        try await Task.sleep(for: delay)
                        delay = nextDelay(after: delay)
                        onStep(.revokingSharing)
                    case .invalidAccessToken:
                        throw AccountDeletionError.sessionExpired
                    case .refused:
                        // The friend's account is gone, or the server won't
                        // take the message; either way there's no one left
                        // to tell.
                        sent = true
                    }
                }
            }
            try database.stopSharing(with: friend.user)
        }

        onStep(.deleting)
        // A request that failed may still have reached oscar and deleted the
        // account, with only the response lost. oscar deletes the account's
        // sessions with it, so the retry is then refused for an invalid
        // access token.
        var mayHaveDeleted = false
        var delay = firstRetryDelay
        while true {
            do {
                try await client.deleteAccount()
                return
            } catch let error as OscarError {
                switch classify(error) {
                case .retry(let waitingStep):
                    mayHaveDeleted = true
                    onStep(waitingStep)
                    try await Task.sleep(for: delay)
                    delay = nextDelay(after: delay)
                    onStep(.deleting)
                case .invalidAccessToken:
                    if mayHaveDeleted {
                        return
                    }
                    throw AccountDeletionError.sessionExpired
                case .refused(let message):
                    throw AccountDeletionError.refused(message)
                }
            }
        }
    }

    /// An Outcome is what to do after a request failed.
    private enum Outcome {
        case retry(AccountDeletionStep)
        case invalidAccessToken
        case refused(String)
    }

    private func classify(_ error: OscarError) -> Outcome {
        switch error {
        case .network:
            return .retry(.waitingForConnection)
        case .server(let status, let response):
            if let response = response, response.code == OscarErrorCode.invalidAccessToken {
                return .invalidAccessToken
            }
            if status >= 500 {
                return .retry(.waitingForServer)
            }
            if let response = response {
                return .refused(response.message)
            }
            return .refused("HTTP \(status)")
        case .invalidResponse:
            return .retry(.waitingForServer)
        }
    }

    private func nextDelay(after delay: Duration) -> Duration {
        let doubled = delay * 2
        if doubled > longestRetryDelay {
            return longestRetryDelay
        }
        return doubled
    }
}
