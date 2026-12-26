import Foundation

/// A QueuedTask is a request to oscar that is stored until it succeeds.
///
/// The access token is not stored with the task; it is read from the
/// AccountStore when the task is sent, so tasks queued before a new login
/// use the new token.
nonisolated struct QueuedTask: Codable, Equatable {
    nonisolated enum Kind: String, Codable {
        case sendMessage = "send_message"
        case deleteMessage = "delete_message"
        case addAPNSToken = "add_apns_token"
        case deleteAPNSToken = "delete_apns_token"
        case addLocationPushToken = "add_location_push_token"
    }

    var kind: Kind
    var userID: Data? = nil             // sendMessage: recipient
    var message: OutboundMessage? = nil // sendMessage: already encrypted
    var messageID: Int64? = nil         // deleteMessage
    var token: String? = nil            // addAPNSToken, deleteAPNSToken, addLocationPushToken

    enum CodingKeys: String, CodingKey {
        case kind = "kind"
        case userID = "user_id"
        case message = "message"
        case messageID = "message_id"
        case token = "token"
    }

    static func sendMessage(to userID: Data, _ message: OutboundMessage) -> QueuedTask {
        return QueuedTask(kind: .sendMessage, userID: userID, message: message)
    }

    static func deleteMessage(id: Int64) -> QueuedTask {
        return QueuedTask(kind: .deleteMessage, messageID: id)
    }

    static func addAPNSToken(_ token: String) -> QueuedTask {
        return QueuedTask(kind: .addAPNSToken, token: token)
    }

    static func deleteAPNSToken(_ token: String) -> QueuedTask {
        return QueuedTask(kind: .deleteAPNSToken, token: token)
    }

    static func addLocationPushToken(_ token: String) -> QueuedTask {
        return QueuedTask(kind: .addLocationPushToken, token: token)
    }
}

/// TaskSender stores QueuedTasks in the database and sends them to oscar in
/// the order they were added.
///
/// A task that fails because of the network or a server error (5xx) waits
/// and is tried again, with the wait doubling from half a second up to a minute;
/// the tasks behind it wait too. A task the server rejects for any other
/// reason is dropped. When the server rejects the signed-in account's
/// access token, every task is dropped and onInvalidAccessToken is called.
final class TaskSender {
    private let database: Database
    private let accountStore: AccountStore
    private let server: ServerConfig
    private var sending: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?

    /// OnInvalidAccessToken is called when oscar rejects the access token,
    /// which happens when the session has expired.
    var onInvalidAccessToken: (() -> Void)?

    /// SendsAutomatically controls whether enqueue starts sending. Tests turn
    /// it off and call sendPendingTasks themselves.
    var sendsAutomatically = true

    init(database: Database, accountStore: AccountStore, server: ServerConfig = ServerConfig.production) {
        self.database = database
        self.accountStore = accountStore
        self.server = server
    }

    /// Enqueue stores task and starts sending.
    func enqueue(_ task: QueuedTask) throws {
        let payload = try JSONEncoder().encode(task)
        try database.addTask(payload: payload)
        if sendsAutomatically {
            Task {
                await sendPendingTasks()
            }
        }
    }

    /// EncryptAndEnqueue encrypts comm for user with the account's keys and
    /// queues it for sending.
    func encryptAndEnqueue(_ comm: UserComm, to user: UserRecord, account: Account, urgent: Bool, isTransient: Bool) throws {
        let encrypted = try Sodium.publicKeyEncrypt(message: try comm.encoded(), receiverPublicKey: user.publicKey, senderSecretKey: account.secretKey)
        let message = OutboundMessage(cipherText: encrypted.cipherText, nonce: encrypted.nonce, urgent: urgent, isTransient: isTransient)
        try enqueue(QueuedTask.sendMessage(to: user.userID, message))
    }

    /// SendPendingTasksNow is sendPendingTasks without waiting for a failed
    /// task's retry delay. The first task is tried at once. Call it when
    /// something shows the network works, such as a push arriving or the
    /// app coming to the foreground. The order is kept, so nothing goes out
    /// before the tasks queued ahead of it.
    func sendPendingTasksNow() async {
        do {
            try database.clearTaskDelays()
        } catch {
            DebugLog.write("queue: couldn't clear the retry delays: \(error)")
        }
        await sendPendingTasks()
    }

    /// SendPendingTasks sends tasks until the queue is empty or a task has to
    /// wait, and returns when it is done.
    ///
    /// Only one send runs at a time. A call made while another send runs
    /// waits for it, then sends any tasks added in the meantime. So when this
    /// returns, a caller's queued task has been tried, unless a task ahead of
    /// it is waiting to be retried; sendPendingTasksNow doesn't wait. (A push
    /// handler depends on this, because iOS may suspend the app as soon as
    /// the handler returns.)
    func sendPendingTasks() async {
        while let current = sending {
            await current.value
        }
        // The send clears sending itself when it ends, before any caller
        // waiting on it resumes, so those callers don't find it again.
        let task = Task {
            await sendQueuedTasks()
            sending = nil
        }
        sending = task
        await task.value
    }

    private func sendQueuedTasks() async {
        while true {
            let next: (task: Database.StoredTask, notBefore: Int64)?
            do {
                next = try database.nextTask()
            } catch {
                return
            }
            guard let next = next else {
                return
            }

            let now = currentTimeMillis()
            if next.notBefore > now {
                scheduleRetry(afterMillis: next.notBefore - now)
                return
            }

            let task: QueuedTask
            do {
                task = try JSONDecoder().decode(QueuedTask.self, from: next.task.payload)
            } catch {
                // A task that can't be read can't be sent.
                deleteTask(id: next.task.id)
                continue
            }

            let account: Account?
            do {
                account = try accountStore.load()
            } catch {
                return
            }
            guard let account = account else {
                // Signed out. The tasks belong to the old session.
                deleteAllTasks()
                return
            }

            var sendError: Error? = nil
            do {
                try await send(task, accessToken: account.accessToken)
            } catch {
                sendError = error
            }
            // If the user signed out during the send, the queue may now hold
            // the next session's tasks, under the same IDs.
            if !accountStore.isSignedIn(accessToken: account.accessToken) {
                return
            }
            guard let error = sendError else {
                deleteTask(id: next.task.id)
                continue
            }
            if let error = error as? OscarError {
                switch outcome(of: error) {
                case .retry:
                    let attempts = next.task.attempts + 1
                    let wait = retryDelayMillis(attempts: attempts)
                    do {
                        try database.deferTask(id: next.task.id, attempts: attempts, notBefore: now + wait)
                    } catch {
                        return
                    }
                    scheduleRetry(afterMillis: wait)
                    DebugLog.write("queue: \(task.kind.rawValue) failed; retry \(attempts) in \(wait / 1000) s")
                    return
                case .drop:
                    DebugLog.write("queue: \(task.kind.rawValue) rejected by the server; dropped")
                    deleteTask(id: next.task.id)
                case .invalidAccessToken:
                    deleteAllTasks()
                    if let onInvalidAccessToken = onInvalidAccessToken {
                        onInvalidAccessToken()
                    }
                    return
                }
            } else {
                deleteTask(id: next.task.id)
            }
        }
    }

    private func send(_ task: QueuedTask, accessToken: String) async throws {
        let client = OscarClient(accessToken: accessToken, server: server)
        switch task.kind {
        case .sendMessage:
            guard let userID = task.userID, let message = task.message else {
                return
            }
            try await client.sendMessage(toUserID: userID, message)
        case .deleteMessage:
            guard let messageID = task.messageID else {
                return
            }
            try await client.deleteMessage(id: messageID)
        case .addAPNSToken:
            guard let token = task.token else {
                return
            }
            try await client.addAPNSToken(token)
        case .deleteAPNSToken:
            guard let token = task.token else {
                return
            }
            try await client.deleteAPNSToken(token)
        case .addLocationPushToken:
            guard let token = task.token else {
                return
            }
            try await client.addLocationPushToken(token)
        }
    }

    private enum Outcome {
        case retry
        case drop
        case invalidAccessToken
    }

    private func outcome(of error: OscarError) -> Outcome {
        switch error {
        case .network:
            return .retry
        case .server(let status, let response):
            if let response = response, response.code == OscarErrorCode.invalidAccessToken {
                return .invalidAccessToken
            }
            if status >= 500 {
                return .retry
            }
            return .drop
        case .invalidResponse:
            return .drop
        }
    }

    /// RetryDelayMillis returns half a second for the first retry, doubling
    /// for each attempt after that, up to a minute. Tasks are sent in order,
    /// so a longer wait would hold up every task behind the failed one, long
    /// after the network came back.
    private func retryDelayMillis(attempts: Int) -> Int64 {
        var delay: Int64 = 500
        var i = 1
        while i < attempts && delay < 60_000 {
            delay *= 2
            i += 1
        }
        return min(delay, 60_000)
    }

    private func scheduleRetry(afterMillis delay: Int64) {
        if let retryTask = retryTask {
            retryTask.cancel()
        }
        retryTask = Task {
            // Task.sleep throws only when the task is cancelled, which means
            // a newer retry replaced this one.
            do {
                try await Task.sleep(for: .milliseconds(delay))
            } catch {
                return
            }
            await sendPendingTasks()
        }
    }

    private func deleteTask(id: Int64) {
        // If the delete fails, the task is sent again later. Every task is
        // safe to repeat.
        try? database.deleteTask(id: id)
    }

    private func deleteAllTasks() {
        // Tasks that fail to delete are dropped on the next call, when the
        // server rejects their token again or no one is signed in.
        try? database.deleteAllTasks()
    }
}

/// CurrentTimeMillis returns the current time in milliseconds since 1970.
nonisolated func currentTimeMillis() -> Int64 {
    return Int64(Date().timeIntervalSince1970 * 1000)
}
