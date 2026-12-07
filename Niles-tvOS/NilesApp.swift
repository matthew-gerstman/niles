import SwiftUI
import NilesCore

@main
struct NilesApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var store: LiveNilesStore

    init() {
        // Arrivals only ever happen while the app is foregrounded (serving is
        // foreground-only on tvOS), so the foreground-banner notifier is the
        // right presentation here too. No permission prompt mid-test-run.
        ProposalNotifier.registerForegroundPresentation()
        if !LaunchArguments.isTestHost {
            ProposalNotifier.shared.requestPermissionIfNeeded()
        }
        _store = State(initialValue: AppEnvironment.shared)
    }

    var body: some Scene {
        WindowGroup {
            NilesTVRoot(store: store)
                // Neutral chrome, matching the iOS app: no brand accent —
                // tinted controls resolve to white.
                .tint(.white)
                // First launch: scenePhase is already .active, so start here…
                .task {
                    await store.handleScene(isActive: true)
                    // Screenshot/QA hook: stage a named queue fixture through
                    // the real pipeline. Runs after serving starts — the
                    // fixture needs the coordinator's proposal store.
                    await store.seedQueueFixtureIfRequested()
                }
                // …and follow transitions afterwards (another app taking
                // over stops serving — tvOS suspends the app either way).
                .onChange(of: scenePhase) { _, phase in
                    Task { await store.handleScene(isActive: phase == .active) }
                }
        }
    }
}
