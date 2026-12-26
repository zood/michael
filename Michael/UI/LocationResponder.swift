import CoreLocation
import UIKit

/// LocationResponder answers a friend's request for a fresh location.
///
/// It replies "too_soon" when the app is in the background and a location
/// went out less than 2 minutes ago, "finished" right away when it can't
/// get a location, and otherwise "starting". Then it gets fixes for up to
/// 30 seconds, uploading each one as it comes in, until one is within 10
/// meters and less than 30 seconds old, and replies "finished".
///
/// The work runs inside a background task, so it completes when a push
/// wakes the app in the background.
final class LocationResponder: NSObject, CLLocationManagerDelegate {
    private let accountStore: AccountStore
    private let taskSender: TaskSender
    private let uploader: LocationUploader
    private let preferences: Preferences
    private let manager = CLLocationManager()

    /// The friends waiting for the request in progress.
    private var requesters: [UserRecord] = []
    /// BackgroundTask belongs to the request in progress. When the request
    /// ends, it moves to the reply that finishes the request, which ends it
    /// once the reply is sent, so a new request gets its own.
    private var backgroundTask: BackgroundTask?
    private var timeout: Task<Void, Never>?

    init(accountStore: AccountStore, taskSender: TaskSender, uploader: LocationUploader, preferences: Preferences) {
        self.accountStore = accountStore
        self.taskSender = taskSender
        self.uploader = uploader
        self.preferences = preferences
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    /// Respond answers a location request from user, a friend we share
    /// with.
    func respond(to user: UserRecord) {
        let inForeground = UIApplication.shared.applicationState == .active
        let status = manager.authorizationStatus
        let canLocate = status == .authorizedAlways || (status == .authorizedWhenInUse && inForeground)
        if !canLocate {
            DebugLog.write("request from \(user.username): no location permission; finished")
            reply(.finished, to: user)
            return
        }

        let sinceUpload = currentTimeMillis() - preferences.lastLocationUploadMillis
        if !inForeground && sinceUpload < 2 * 60_000 {
            DebugLog.write("request from \(user.username): uploaded \(sinceUpload / 1000) s ago; too soon")
            reply(.tooSoon, to: user)
            return
        }

        DebugLog.write("request from \(user.username): starting")
        reply(.starting, to: user)
        for requester in requesters {
            if requester.userID == user.userID {
                return
            }
        }
        requesters.append(user)
        if requesters.count == 1 {
            begin()
        }
    }

    private func begin() {
        // If iOS's time for the task runs out, the task just ends. The
        // location updates keep the app running in the background, and the
        // timeout below still replies "finished".
        backgroundTask = BackgroundTask.begin(named: "location request")
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
        timeout = Task {
            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                return
            }
            DebugLog.write("request: no accurate fix in 30 s")
            finish()
        }
    }

    /// Finish stops getting fixes and replies "finished" to every friend
    /// still waiting.
    private func finish() {
        let ended = stopUpdates()
        reply(.finished, toAll: ended.waiting, thenEnd: ended.backgroundTask)
    }

    /// StopUpdates ends the request in progress. It stops location updates
    /// and returns the friends that were waiting and the request's background
    /// task, leaving neither, so later fixes are ignored and a new request
    /// starts afresh.
    private func stopUpdates() -> (waiting: [UserRecord], backgroundTask: BackgroundTask?) {
        if let timeout = timeout {
            timeout.cancel()
        }
        timeout = nil
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        let waiting = requesters
        requesters = []
        let task = backgroundTask
        backgroundTask = nil
        return (waiting, task)
    }

    /// Reply sends action to every user, then ends backgroundTask, which
    /// gives the replies a chance to go out before the app may be suspended.
    private func reply(_ action: LocationUpdateRequestAction, toAll users: [UserRecord], thenEnd backgroundTask: BackgroundTask?) {
        for user in users {
            reply(action, to: user)
        }
        Task {
            await taskSender.sendPendingTasks()
            if let backgroundTask = backgroundTask {
                backgroundTask.end()
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last, !requesters.isEmpty else {
            return
        }
        let age = -location.timestamp.timeIntervalSinceNow
        let accurate = location.horizontalAccuracy >= 0 && location.horizontalAccuracy <= 10 && age < 30
        let fix = makeFix(location)
        let battery = currentBatteryState()

        if accurate {
            // The first accurate fix ends the request. Updates stop before
            // the upload, so fixes that arrive meanwhile aren't sent too.
            let ended = stopUpdates()
            Task {
                if await uploader.upload(fix, battery: battery) {
                    DebugLog.write("request: accurate fix uploaded")
                }
                reply(.finished, toAll: ended.waiting, thenEnd: ended.backgroundTask)
            }
            return
        }

        Task {
            _ = await uploader.upload(fix, battery: battery)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // The manager keeps trying until the timeout.
    }

    private func reply(_ action: LocationUpdateRequestAction, to user: UserRecord) {
        do {
            guard let account = try accountStore.load() else {
                return
            }
            try taskSender.encryptAndEnqueue(UserComm.locationUpdateRequestReceived(action), to: user, account: account, urgent: true, isTransient: true)
        } catch {
            DebugLog.write("request: reply failed: \(error)")
        }
    }
}
