import SwiftUI

/// RootView shows the welcome screen when no one is signed in, onboarding
/// after the first sign-in, and the map otherwise.
struct RootView: View {
    var model: AppModel

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if model.account == nil {
                WelcomeView(model: model)
            } else if !model.hasShownOnboarding {
                OnboardingView(model: model)
            } else {
                MainView(model: model)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: model.account == nil)
        .animation(.easeInOut(duration: 0.4), value: model.hasShownOnboarding)
        .onAppear {
            model.applyTheme()
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active {
                model.sceneBecameActive()
            } else if scenePhase == .background {
                model.sceneEnteredBackground()
            }
        }
    }
}
