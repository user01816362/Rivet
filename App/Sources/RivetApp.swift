import AppIntents
import RivetDesignSystem
import SwiftUI

/// Universal iPhone & iPad entry point for Rivet (iOS/iPadOS 27.0+, pure Swift 6).
@main
struct RivetApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var appState: RivetAppState

    init() {
        let state = RivetAppState()
        self.appState = state
        AppDependencyManager.shared.add(dependency: state)
    }

    var body: some Scene {
        WindowGroup {
            RivetRootView(appState: appState)
                .rivetAppearance(appState.appearanceMode)
                .onOpenURL { url in
                    Task {
                        await appState.handleIncomingURL(url)
                    }
                }
                .task {
                    await appState.bootstrapOnLaunch()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    Task {
                        await appState.handleScenePhaseChange(newPhase)
                    }
                }
        }
    }
}
