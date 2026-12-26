import CoreLocation
import Foundation

/// LocationPushService handles _location_ push messages. Location push
/// messages are designed for location update requests and are more reliable
/// than silent push messages. This class is registered with iOS via the
/// extension's `Info.plist` file under the `NSExtensionPrincipalClass` key.
/// The extension is started by calling
/// `CLLocationManager.startMonitoringLocationPushes`.
final class LocationPushService: NSObject, CLLocationPushServiceExtension {
    private var work: Task<Void, Never>?
    private var completion: (() -> Void)?

    /// Init is nonisolated because iOS creates the service on a background
    /// queue.
    nonisolated override init() {
        super.init()
    }

    nonisolated func didReceiveLocationPushPayload(_ payload: [String: Any], completion: @escaping () -> Void) {
        guard let message = PushPayload.parse(payload) else {
            completion()
            return
        }
        nonisolated(unsafe) let completion = completion
        Task { @MainActor in
            self.start(message, completion: completion)
        }
    }

    nonisolated func serviceExtensionWillTerminate() {
        Task { @MainActor in
            DebugLog.write("location push: out of time")
            self.finish()
        }
    }

    private func start(_ message: PushPayload, completion: @escaping () -> Void) {
        self.completion = completion
        work = Task {
            await answer(message)
            finish()
        }
    }

    private func finish() {
        if let work = work {
            work.cancel()
        }
        guard let completion = completion else {
            return
        }
        self.completion = nil
        completion()
    }

    private func answer(_ message: PushPayload) async {
        // extract the message body out of the message.
        guard case .message(let pushMsg) = message else {
            // this should never happen - location request updates don't require syncing
            return
        }
        let accountStore: AccountStore
        let database: Database
        let account: Account?
        do {
            accountStore = try AccountStore.app()
            database = try Database(path: try Storage.databaseURL().path)
            account = try accountStore.load()
        } catch {
            DebugLog.write("location push: can't open the app's data: \(error)")
            return
        }
        guard let account = account, let requester = locationRequester(pushMsg, account: account, database: database) else {
            return
        }
        DebugLog.write("location push: request from \(requester.username)")

        let taskSender = TaskSender(database: database, accountStore: accountStore)
        await reply(.starting, to: requester, account: account, taskSender: taskSender)
        let uploader = LocationUploader(database: database, accountStore: accountStore,
                                        preferences: Preferences(defaults: UserDefaults.standard))
        await uploadFixes(with: uploader)
        await reply(.finished, to: requester, account: account, taskSender: taskSender)
    }

    /// UploadFixes uploads location fixes as they come in, until one is
    /// within 10 meters and less than 30 seconds old. It stops after 15
    /// seconds, so the request is answered within the extension's time.
    private func uploadFixes(with uploader: LocationUploader) async {
        let updates = LocationUpdates()
        let fixes = updates.start()
        let deadline = Task {
            do {
                try await Task.sleep(for: .seconds(15))
            } catch {
                return
            }
            DebugLog.write("location push: no accurate fix in 15 s")
            updates.stop()
        }

        for await location in fixes {
            let age = -location.timestamp.timeIntervalSinceNow
            let accurate = location.horizontalAccuracy >= 0 && location.horizontalAccuracy <= 10 && age < 30
            if accurate {
                // Updates stop before the upload, so no fix is sent after it.
                updates.stop()
            }
            if await uploader.upload(makeFix(location), battery: currentBatteryState()) {
                DebugLog.write("location push: fix uploaded, accurate to \(Int(location.horizontalAccuracy)) m")
            }
        }
        deadline.cancel()
        updates.stop()
    }

    /// returns the sender of the pushed message if the message contains a
    /// request from a friend we share with, and `nil` otherwise.
    private func locationRequester(_ pushed: PushedMessage, account: Account, database: Database) -> UserRecord? {
        do {
            guard let user = try database.user(userID: pushed.senderID),
                  let friend = try database.friend(user: user), friend.sendingBoxID != nil else {
                return nil
            }
            let plaintext = try Sodium.publicKeyDecrypt(cipherText: pushed.cipherText, nonce: pushed.nonce,
                                                        senderPublicKey: user.publicKey, receiverSecretKey: account.secretKey)
            let comm = try UserComm.decode(plaintext)
            if comm.type != .locationUpdateRequest {
                return nil
            }
            return user
        } catch {
            DebugLog.write("location push: couldn't read the message: \(error)")
            return nil
        }
    }

    private func reply(_ action: LocationUpdateRequestAction, to user: UserRecord, account: Account, taskSender: TaskSender) async {
        do {
            try taskSender.encryptAndEnqueue(UserComm.locationUpdateRequestReceived(action), to: user, account: account,
                                             urgent: true, isTransient: true)
        } catch {
            DebugLog.write("location push: reply failed: \(error)")
            return
        }
        await taskSender.sendPendingTasks()
    }
}

/// LocationUpdates delivers location fixes as Core Location produces them,
/// from start until stop.
final class LocationUpdates: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: AsyncStream<CLLocation>.Continuation?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    /// Start begins location updates and returns them as a stream. A fix
    /// that arrives while the previous one is still being handled replaces
    /// any fix already waiting, so the stream always yields the newest. The
    /// stream ends when stop is called or location access is denied.
    func start() -> AsyncStream<CLLocation> {
        let (stream, continuation) = AsyncStream.makeStream(of: CLLocation.self, bufferingPolicy: .bufferingNewest(1))
        self.continuation = continuation
        manager.startUpdatingLocation()
        return stream
    }

    /// Stop ends location updates and the stream. Calls after the first do
    /// nothing.
    func stop() {
        manager.stopUpdatingLocation()
        guard let continuation = continuation else {
            return
        }
        self.continuation = nil
        continuation.finish()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let continuation = continuation else {
            return
        }
        for location in locations {
            continuation.yield(location)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Core Location keeps trying after other errors.
        if let locationError = error as? CLError, locationError.code == .denied {
            stop()
        }
    }
}
