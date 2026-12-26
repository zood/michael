import BackgroundTasks
import Foundation
import Observation
import UIKit
import UserNotifications

/// AppModel creates the app's services and holds the state that decides
/// which screen is shown.
@Observable
final class AppModel {
    /// The signed-in account, or nil.
    private(set) var account: Account?
    private(set) var hasShownOnboarding: Bool
    /// SessionExpired is true after oscar rejected the access token and the
    /// app signed out. The welcome screen explains what happened.
    private(set) var sessionExpired = false
    /// AccountDeleted is true after the user deleted their account, until
    /// the next sign-in. The welcome screen confirms the deletion.
    private(set) var accountDeleted = false
    /// The appearance chosen in Settings. It stays when signing out.
    private(set) var theme = Theme.Choice.system

    let database: Database
    let preferences: Preferences
    let accountStore: AccountStore
    let avatarStore: AvatarStore
    let taskSender: TaskSender
    let backupScheduler: BackupScheduler
    let messageProcessor: MessageProcessor
    let avatarManager: AvatarManager
    let friendshipManager: FriendshipManager
    let locationUploader: LocationUploader
    let authenticationManager: AuthenticationManager
    /// Map holds the state of the map screen.
    let map: MapModel
    let timedShare: TimedShareModel
    let locationResponder: LocationResponder
    let backgroundLocation: BackgroundLocation
    let locationRefresher = LocationRefresher()

    /// LocationRefreshID names the background refresh that uploads the
    /// location; Info.plist permits it.
    static let locationRefreshID = "xyz.zood.michael.location-refresh"

    private static let shownOnboardingKey = "shown_onboarding"
    private static let sessionExpiredKey = "session_expired"
    private static let sessionExpiredNotificationID = "session-expired"
    private static let themeKey = "theme"

    init() throws {
        preferences = Preferences(defaults: UserDefaults.standard)
        database = try Database(path: try Storage.databaseURL().path)
        accountStore = try AccountStore.app()
        avatarStore = AvatarStore(directory: try Storage.avatarsDirectory())
        taskSender = TaskSender(database: database, accountStore: accountStore)
        backupScheduler = BackupScheduler(database: database, accountStore: accountStore, avatarStore: avatarStore, preferences: preferences)
        messageProcessor = MessageProcessor(database: database, accountStore: accountStore, taskSender: taskSender,
                                            avatarStore: avatarStore, backupScheduler: backupScheduler, preferences: preferences)
        avatarManager = AvatarManager(database: database, accountStore: accountStore, taskSender: taskSender,
                                      avatarStore: avatarStore, backupScheduler: backupScheduler)
        friendshipManager = FriendshipManager(database: database, accountStore: accountStore, taskSender: taskSender,
                                              avatarManager: avatarManager, backupScheduler: backupScheduler)
        locationUploader = LocationUploader(database: database, accountStore: accountStore, preferences: preferences)
        authenticationManager = AuthenticationManager(database: database, accountStore: accountStore)
        map = MapModel(database: database, accountStore: accountStore, avatarStore: avatarStore, taskSender: taskSender,
                       messageProcessor: messageProcessor, friendshipManager: friendshipManager,
                       locationUploader: locationUploader, defaults: preferences.defaults)
        timedShare = TimedShareModel(store: try TimedShareStore.app(), database: database, preferences: preferences, map: map)
        locationResponder = LocationResponder(accountStore: accountStore, taskSender: taskSender, uploader: locationUploader, preferences: preferences)
        backgroundLocation = BackgroundLocation(uploader: locationUploader)

        account = try accountStore.load()
        hasShownOnboarding = preferences.defaults.bool(forKey: AppModel.shownOnboardingKey)
        sessionExpired = preferences.defaults.bool(forKey: AppModel.sessionExpiredKey)
        if let choice = Theme.Choice(rawValue: preferences.defaults.integer(forKey: AppModel.themeKey)) {
            theme = choice
        }

        taskSender.onInvalidAccessToken = { [weak self] in
            self?.signOutAfterExpiredSession()
        }
        backgroundLocation.onLocationPushToken = { [weak self] token in
            self?.receivedLocationPushToken(token)
        }
        locationUploader.onInvalidAccessToken = { [weak self] in
            self?.signOutAfterExpiredSession()
        }
        map.onSessionExpired = { [weak self] in
            self?.signOutAfterExpiredSession()
        }
        messageProcessor.onLocationUpdateRequest = { [weak self] user in
            self?.locationResponder.respond(to: user)
        }

        #if DEBUG
        // UI tests start signed out, before onboarding.
        if ProcessInfo.processInfo.arguments.contains("-ui-test-reset") {
            signOut()
            setSessionExpired(false)
            hasShownOnboarding = false
            preferences.defaults.set(false, forKey: AppModel.shownOnboardingKey)
            setTheme(.system)
        }
        // The App Store screenshots open the map on a fixed view, given as
        // -ui-test-camera latitude,longitude,zoom.
        if let camera = uiTestCamera(ProcessInfo.processInfo.arguments) {
            map.saveCamera(camera)
        }
        #endif

        if account != nil {
            Task {
                await taskSender.sendPendingTasks()
            }
        }
    }

    // MARK: - Launch and push

    /// ApplicationDidLaunch runs at every launch, including when iOS starts
    /// the app in the background for a location event or a push.
    func applicationDidLaunch() {
        if account == nil {
            // Monitoring left running by an earlier launch would keep
            // relaunching the app.
            backgroundLocation.stop()
            return
        }
        UIApplication.shared.registerForRemoteNotifications()
        allowQuietNotifications()
        backgroundLocation.start()
        backupScheduler.resumeIfNeeded()
        scheduleLocationRefresh()
    }

    /// AllowQuietNotifications gets provisional permission, which iOS gives
    /// without asking. Notifications go quietly to Notification Center
    /// until the user chooses otherwise.
    private func allowQuietNotifications() {
        Task {
            do {
                _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .provisional])
            } catch {
                DebugLog.write("notifications: no permission: \(error)")
            }
        }
    }

    /// ScheduleLocationRefresh asks iOS to run refreshLocation in about 15
    /// minutes. iOS decides when it runs. It runs often for an app in regular
    /// use, rarely for one that isn't, and never after the user force-quits
    /// it.
    func scheduleLocationRefresh() {
        if account == nil {
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: AppModel.locationRefreshID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            DebugLog.write("refresh: couldn't schedule: \(error)")
        }
    }

    /// RefreshLocation runs when iOS gives the app background refresh time.
    /// It uploads a fresh location, so friends see a recent location even
    /// while the phone doesn't move, and schedules the next refresh.
    func refreshLocation() async {
        scheduleLocationRefresh()
        if account == nil {
            return
        }
        let sinceUpload = currentTimeMillis() - preferences.lastLocationUploadMillis
        if sinceUpload < 2 * 60_000 {
            return
        }
        guard let location = await locationRefresher.fix() else {
            DebugLog.write("refresh: no location")
            return
        }
        if await locationUploader.upload(makeFix(location), battery: currentBatteryState()) {
            DebugLog.write("refresh: location uploaded")
        }
    }

    /// SceneBecameActive runs when the app comes to the foreground. Queued
    /// tasks are tried at once, even one still waiting to be retried, and a
    /// backup that failed or didn't get to run while the app was away is
    /// tried again.
    func sceneBecameActive() {
        if account == nil {
            return
        }
        let sender = taskSender
        Task {
            await sender.sendPendingTasksNow()
        }
        backupScheduler.resumeIfNeeded()
    }

    /// SceneEnteredBackground runs when the user leaves the app. The next
    /// location refresh is scheduled. A pending backup is uploaded at once,
    /// rather than after its delay, inside a background task. A change made
    /// just before leaving would otherwise wait for an app iOS is about to
    /// suspend.
    func sceneEnteredBackground() {
        if account == nil {
            return
        }
        scheduleLocationRefresh()
        if !preferences.backupNeeded {
            return
        }
        let scheduler = backupScheduler
        BackgroundTask.run(named: "backup") {
            await scheduler.uploadIfNeeded()
        }
    }

    /// ReceivedPushToken registers the device's push token with oscar when
    /// it is new. oscar ties the token to the signed-in account.
    func receivedPushToken(_ deviceToken: Data) {
        let token = Hex.encode(deviceToken)
        if token == preferences.apnsToken {
            return
        }
        do {
            try taskSender.enqueue(QueuedTask.addAPNSToken(token))
            preferences.apnsToken = token
            // The token is the address of this app on this device. It is
            // logged so a test push can be sent to it (oscar's apnscheck).
            DebugLog.write("push: registered a new device token: \(token)")
        } catch {
            DebugLog.write("push: couldn't queue the device token: \(error)")
        }
    }

    /// ReceivedLocationPushToken registers the location-push token with
    /// oscar when it is new.
    private func receivedLocationPushToken(_ deviceToken: Data) {
        let token = Hex.encode(deviceToken)
        if token == preferences.locationPushToken {
            return
        }
        do {
            try taskSender.enqueue(QueuedTask.addLocationPushToken(token))
            preferences.locationPushToken = token
            DebugLog.write("location push: registered a new token")
        } catch {
            DebugLog.write("location push: couldn't queue the token: \(error)")
        }
    }

    /// handle push messages received from the API server.
    func handlePush(_ userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        DebugLog.write("push: received")
        guard let payload = PushPayload.parse(userInfo), let account = account else {
            return .noData
        }
        switch payload {
        case .message(let message):
            let result = await messageProcessor.processPushedMessage(message)
            DebugLog.write("push: message processed: \(result)")
        case .syncNeeded(let messageID):
            do {
                let message = try await OscarClient(accessToken: account.accessToken).message(id: messageID)
                let result = await messageProcessor.decryptAndProcess(senderID: message.senderID, cipherText: message.cipherText, nonce: message.nonce)
                DebugLog.write("push: synced message processed: \(result)")
                if !result.isTemporary {
                    try taskSender.enqueue(QueuedTask.deleteMessage(id: messageID))
                }
            } catch {
                DebugLog.write("push: message sync failed: \(error)")
                return .failed
            }
        }
        // The push got through, so the network works. Queued tasks are
        // tried now, even one still waiting to be retried, so that replies
        // go out before iOS suspends the app.
        await taskSender.sendPendingTasksNow()
        return .newData
    }

    // MARK: - Signing in and out

    func logIn(username: String, password: String) async throws {
        let result = try await authenticationManager.logIn(username: username, password: password)
        finishLogin(result)
    }

    func register(username: String, password: String, email: String?) async throws {
        let result = try await authenticationManager.register(username: username, password: password, email: email)
        finishLogin(result)
    }

    private func finishLogin(_ result: LoginResult) {
        if let avatar = result.avatar {
            // A backup avatar that isn't an image is skipped.
            _ = try? avatarStore.saveMine(avatar)
        }
        setSessionExpired(false)
        accountDeleted = false
        account = result.account
        DebugLog.write("account: signed in as \(result.account.username)")
        // Tokens registered for an earlier account must be registered again
        // for this one.
        preferences.apnsToken = nil
        preferences.locationPushToken = nil
        UIApplication.shared.registerForRemoteNotifications()
        allowQuietNotifications()
        backgroundLocation.start()
        scheduleLocationRefresh()

        // Ask every friend for their avatar.
        do {
            for friend in try database.friends() {
                try taskSender.encryptAndEnqueue(UserComm.avatarRequest(), to: friend.user, account: result.account, urgent: true, isTransient: false)
            }
        } catch {
            // Avatars arrive later anyway, when friends change theirs.
        }
    }

    /// LogOut signs out and deletes the account's data from this device.
    func logOut() {
        // A backup still needed is taken now, while the data is here, and
        // uploaded after signing out; otherwise the next sign-in would
        // restore an older one. The user isn't kept waiting for it.
        if let finalBackup = backupScheduler.takeFinalBackup() {
            let scheduler = backupScheduler
            BackgroundTask.run(named: "backup before signing out") {
                await scheduler.upload(finalBackup)
            }
        }
        signOut()
        setSessionExpired(false)
    }

    func setTheme(_ choice: Theme.Choice) {
        theme = choice
        preferences.defaults.set(choice.rawValue, forKey: AppModel.themeKey)
        applyTheme()
    }

    /// ApplyTheme gives the app's windows the chosen appearance. It runs
    /// when the theme changes and when the first screen appears.
    ///
    /// SwiftUI's preferredColorScheme isn't used for this. A sheet presented
    /// while it is set keeps that appearance when the theme changes. A
    /// window's style reaches every view and sheet in it.
    func applyTheme() {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else {
                continue
            }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = theme.interfaceStyle
            }
        }
    }

    /// DeleteAccount tells every friend we share with that sharing has
    /// stopped, deletes the account on oscar, and signs out (AccountDeleter).
    /// It retries each request until it succeeds, so without a connection it
    /// waits until there is one, calling onStep to say what it's doing.
    func deleteAccount(onStep: (AccountDeletionStep) -> Void) async throws {
        if account == nil {
            return
        }
        map.stop()
        let deleter = AccountDeleter(database: database, accountStore: accountStore)
        do {
            try await deleter.run(onStep: onStep)
        } catch AccountDeletionError.sessionExpired {
            signOutAfterExpiredSession()
            throw AccountDeletionError.sessionExpired
        } catch {
            // The account still exists. Friends told so far no longer get the
            // location, so the backup is updated, and the map runs again.
            backupScheduler.schedule()
            map.start()
            throw error
        }
        DebugLog.write("account: deleted")
        // oscar deleted the account's push tokens and backup with it.
        preferences.apnsToken = nil
        preferences.locationPushToken = nil
        backupScheduler.discardPending()
        logOut()
        accountDeleted = true
    }

    func markOnboardingShown() {
        hasShownOnboarding = true
        preferences.defaults.set(true, forKey: AppModel.shownOnboardingKey)
    }

    private func signOutAfterExpiredSession() {
        if account == nil {
            return
        }
        DebugLog.write("account: signed out because the session expired")
        signOut()
        setSessionExpired(true)
        notifySessionExpired()
    }

    private func notifySessionExpired() {
        let content = UNMutableNotificationContent()
        content.body = String(localized: "Your session expired. Sign in again to keep sharing your location.")
        let request = UNNotificationRequest(identifier: AppModel.sessionExpiredNotificationID, content: content, trigger: nil)
        Task {
            do {
                try await UNUserNotificationCenter.current().add(request)
            } catch {
                DebugLog.write("notifications: couldn't post the expired session: \(error)")
            }
        }
    }

    private func signOut() {
        // Stop pushes to this device for the old account. These are the last
        // requests made with its token, so they aren't queued.
        if let account = account {
            let client = OscarClient(accessToken: account.accessToken)
            let apnsToken = preferences.apnsToken
            let locationPushToken = preferences.locationPushToken
            Task {
                if let apnsToken = apnsToken {
                    do {
                        try await client.deleteAPNSToken(apnsToken)
                    } catch {
                        DebugLog.write("push: couldn't remove the device token: \(error)")
                    }
                }
                if let locationPushToken = locationPushToken {
                    do {
                        try await client.deleteLocationPushToken(locationPushToken)
                    } catch {
                        DebugLog.write("location push: couldn't remove the token: \(error)")
                    }
                }
            }
        }
        preferences.apnsToken = nil
        preferences.locationPushToken = nil
        backgroundLocation.stop()
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: AppModel.locationRefreshID)
        backupScheduler.discardPending()

        // Each step runs even if an earlier one fails, so as little account
        // data as possible stays on the device.
        try? authenticationManager.logOut()
        try? database.deleteAllTasks()
        try? avatarStore.deleteAll()
        timedShare.stop()
        preferences.lastLocationUploadMillis = 0
        map.forgetAccount()
        account = nil
    }

    private func setSessionExpired(_ expired: Bool) {
        sessionExpired = expired
        preferences.defaults.set(expired, forKey: AppModel.sessionExpiredKey)
        if !expired {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [AppModel.sessionExpiredNotificationID])
        }
    }
}

#if DEBUG
/// UITestCamera returns the camera given in arguments as
/// "-ui-test-camera latitude,longitude,zoom", or nil if there is none or it
/// doesn't parse.
private func uiTestCamera(_ arguments: [String]) -> MapModel.SavedCamera? {
    guard let index = arguments.firstIndex(of: "-ui-test-camera"), index + 1 < arguments.count else {
        return nil
    }
    let parts = arguments[index + 1].split(separator: ",")
    if parts.count != 3 {
        return nil
    }
    guard let latitude = Double(parts[0]), let longitude = Double(parts[1]), let zoom = Double(parts[2]) else {
        return nil
    }
    return MapModel.SavedCamera(latitude: latitude, longitude: longitude, zoom: zoom, bearing: 0)
}
#endif
