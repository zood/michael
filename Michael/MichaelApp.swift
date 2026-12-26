import SwiftUI

/// MichaelApp is the entry point of Zood Location for iOS.
@main
struct MichaelApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            if let model = appDelegate.model {
                RootView(model: model)
            } else {
                Text("Zood Location can't open its data.\n\n\(appDelegate.startupError ?? "")")
                    .multilineTextAlignment(.center)
                    .padding()
                    // The data may only have been locked when the app
                    // started, so opening it is tried again.
                    .onChange(of: scenePhase) {
                        if scenePhase == .active {
                            appDelegate.retryStartup()
                        }
                    }
            }
        }
        // iOS runs this in the background when it grants refresh time for a
        // request AppModel.scheduleLocationRefresh submitted.
        .backgroundTask(.appRefresh(AppModel.locationRefreshID)) {
            await refreshLocation()
        }
    }

    private func refreshLocation() async {
        if let model = appDelegate.model {
            await model.refreshLocation()
        }
    }
}
