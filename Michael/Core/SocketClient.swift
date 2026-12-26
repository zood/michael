import Foundation

/// A SocketFrame is a parsed binary frame from oscar's websocket.
nonisolated enum SocketFrame: Equatable {
    /// The current package in a drop box we watch.
    case package(boxID: Data, package: Data)
    /// A message, in the same form as a push notification.
    case pushedMessage(PushedMessage)

    /// Parse returns the frame in data, or nil for a frame the app doesn't
    /// use or can't read.
    ///
    /// Frames from oscar start with a type byte, which is 1 for a package
    /// (followed by the 16-byte box id and the package JSON) and 2 for a
    /// pushed message (followed by its JSON).
    static func parse(_ data: Data) -> SocketFrame? {
        let bytes = [UInt8](data)
        if bytes.count < 3 {
            return nil
        }
        switch bytes[0] {
        case 1:
            if bytes.count < 1 + Constants.dropBoxIDLength + 2 {
                return nil
            }
            let boxID = Data(bytes[1...Constants.dropBoxIDLength])
            let package = Data(bytes[(1 + Constants.dropBoxIDLength)...])
            return .package(boxID: boxID, package: package)
        case 2:
            guard let message = try? WireJSON.decoder().decode(PushedMessage.self, from: Data(bytes[1...])) else {
                // Not a message this app can read.
                return nil
            }
            return .pushedMessage(message)
        default:
            return nil
        }
    }
}



/// A SocketDisconnection says why the websocket closed.
nonisolated enum SocketDisconnection: Equatable {
    /// oscar rejected the access token because the session has expired.
    case invalidAccessToken
    /// The connection failed or was lost.
    case network
    /// Disconnect was called.
    case closedByClient
}

/// SocketClient keeps oscar's websocket open while the app is in the
/// foreground. Through it, oscar delivers the latest package of every drop
/// box the app watches, and every message sent to the account.
///
/// The client doesn't reconnect on its own; the owner decides when to
/// connect again after onDisconnect.
final class SocketClient {
    private let server: ServerConfig
    private var task: URLSessionWebSocketTask?
    private var receiveLoop: Task<Void, Never>?
    private var pingLoop: Task<Void, Never>?
    private var awaitingPong = false
    private var watchedBoxIDs: [Data] = []

    var onFrame: ((SocketFrame) -> Void)?
    var onDisconnect: ((SocketDisconnection) -> Void)?

    var isConnected: Bool {
        return task != nil
    }

    init(server: ServerConfig = ServerConfig.production) {
        self.server = server
    }

    /// Connect opens the websocket with accessToken and watches every box in
    /// boxIDs. oscar sends each box's current package right away.
    func connect(accessToken: String, boxIDs: [Data]) {
        disconnect()

        var request = URLRequest(url: server.socketURL)
        // oscar reads the token from this header and doesn't echo a
        // subprotocol back; URLSession accepts that.
        request.setValue(accessToken, forHTTPHeaderField: "Sec-WebSocket-Protocol")
        let newTask = server.session.webSocketTask(with: request)
        // Increase the max size, because messages can contain avatars larger than URLSession's default limit.
        newTask.maximumMessageSize = 16 * 1024 * 1024
        task = newTask
        newTask.resume()

        watchedBoxIDs = []
        for boxID in boxIDs {
            watch(boxID: boxID)
        }

        receiveLoop = Task {
            await receive(on: newTask)
        }
        awaitingPong = false
        pingLoop = Task {
            await ping(on: newTask)
        }
    }

    /// Watch asks oscar for the packages dropped in boxID.
    func watch(boxID: Data) {
        guard let task = task else {
            return
        }
        if watchedBoxIDs.contains(boxID) {
            return
        }
        watchedBoxIDs.append(boxID)
        var frame = Data([0x01])
        frame.append(boxID)
        send(frame, on: task)
    }

    /// Disconnect closes the websocket. onDisconnect is called with
    /// SocketDisconnection.closedByClient.
    func disconnect() {
        guard let task = task else {
            return
        }
        self.task = nil
        if let receiveLoop = receiveLoop {
            receiveLoop.cancel()
        }
        if let pingLoop = pingLoop {
            pingLoop.cancel()
        }
        task.cancel(with: .normalClosure, reason: nil)
        notifyDisconnect(.closedByClient)
    }

    private func send(_ data: Data, on task: URLSessionWebSocketTask) {
        Task {
            do {
                try await task.send(.data(data))
            } catch {
                // A failed send means the connection failed. The receive
                // loop reports it.
            }
        }
    }

    private func receive(on task: URLSessionWebSocketTask) async {
        while true {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await task.receive()
            } catch {
                connectionFailed(task)
                return
            }
            if self.task !== task {
                return
            }
            if case .data(let data) = message {
                if let frame = SocketFrame.parse(data), let onFrame = onFrame {
                    onFrame(frame)
                }
            }
        }
    }

    /// Ping sends a ping every 10 seconds, so a dead connection is detected.
    /// A ping still unanswered at the next one means the connection is dead.
    private func ping(on task: URLSessionWebSocketTask) async {
        while self.task === task {
            do {
                try await Task.sleep(for: .seconds(10))
            } catch {
                return
            }
            if self.task !== task {
                return
            }
            if awaitingPong {
                DebugLog.write("socket: no answer to the last ping")
                task.cancel(with: .goingAway, reason: nil)
                connectionFailed(task)
                return
            }
            awaitingPong = true
            task.sendPing { error in
                // A failed ping fails the connection, which the receive loop
                // reports.
                if error == nil {
                    Task { @MainActor in
                        self.pongReceived(on: task)
                    }
                }
            }
        }
    }

    private func pongReceived(on pingedTask: URLSessionWebSocketTask) {
        if task === pingedTask {
            awaitingPong = false
        }
    }

    private func connectionFailed(_ failedTask: URLSessionWebSocketTask) {
        if task !== failedTask {
            // Disconnect already ran, or a newer connection replaced this one.
            return
        }
        task = nil
        if let pingLoop = pingLoop {
            pingLoop.cancel()
        }

        var reason = SocketDisconnection.network
        if let response = failedTask.response as? HTTPURLResponse, response.statusCode == 401 {
            reason = .invalidAccessToken
        }
        notifyDisconnect(reason)
    }

    private func notifyDisconnect(_ reason: SocketDisconnection) {
        if let onDisconnect = onDisconnect {
            onDisconnect(reason)
        }
    }
}
