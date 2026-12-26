import UIKit

@Observable
final class AppDelegate: NSObject, UIApplicationDelegate {
    private(set) var model: AppModel?
    private(set) var startupError: String?

    override init() {
        do {
            try Sodium.initialize()
        } catch {
            // sodium_init fails only when the system can't provide random
            // numbers. No part of the app works without crypto.
            fatalError("libsodium failed to initialize: \(error)")
        }
        Theme.registerFonts()
        super.init()
        createModel()
    }

    /// creates the `AppModel`. Any error is written to `startupError`.
    private func createModel() {
        do {
            model = try AppModel()
            startupError = nil
        } catch {
            startupError = "\(error)"
        }
    }

    /// Creates the `AppModel` if it was not already created.
    func retryStartup() {
        if model != nil {
            return
        }
        createModel()
        if let model = model {
            model.applicationDidLaunch()
        }
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if let model = model {
            model.applicationDidLaunch()
        }
        return true
    }

    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        retryStartup()
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        if let model = model {
            model.receivedPushToken(deviceToken)
        }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        DebugLog.write("push: registration failed: \(error)")
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        guard let model = model else {
            return .noData
        }
        return await model.handlePush(userInfo)
    }
}
