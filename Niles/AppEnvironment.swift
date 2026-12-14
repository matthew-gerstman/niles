import Foundation
import NilesCore

/// The process-wide store. A background App Intent launches the app process
/// without foregrounding the UI, so the Siri entry point and the app's screens
/// must observe the same store — one instance, built here and handed to
/// `NilesApp` as its state.
@MainActor
enum AppEnvironment {
    static let shared = makeStore()

    private static func makeStore() -> LiveNilesStore {
        let homeKit = makeHomeKitService()
        let coordinator = ServerCoordinator(
            homeKitService: homeKit,
            eventStore: events,
            webhookTokens: webhookTokens
        )

        // W4: webhook delivery, with the breaker persisted in the same
        // webhook configuration file the executor writes. The trip state is
        // restored once the file is readable — a tripped breaker survives a
        // relaunch; an unattended app must not silently re-arm.
        let breaker = CircuitBreaker(onStateChange: persistBreaker)
        Task {
            await breaker.restore(await webhookConfigStore.breakerState())
        }
        let dispatcher = WebhookDispatcher(
            configurationSource: { await homeKit.webhookConfigurations() },
            tokens: webhookTokens,
            breaker: breaker
        )
        // Delegate-based HomeKit push capture where the service supports it
        // (the device adapter); the poll diff covers the rest.
        if let homeManager = homeKit as? HomeManagerHomeKitService {
            Task { await homeManager.startEventCapture(into: events) }
        }
        return LiveNilesStore(
            coordinator: coordinator,
            notifier: .shared,
            events: events,
            webhooks: dispatcher
        )
    }

    private static let events = HomeEventStore()
    /// Delivery-token storage: the Keychain on device; memory in the
    /// simulator, whose Keychain needs an entitlement the fixture host lacks.
    private static let webhookTokens: any WebhookTokenStoring = {
        #if targetEnvironment(simulator)
        InMemoryWebhookTokenStore()
        #else
        KeychainWebhookTokenStore()
        #endif
    }()
    /// The store the device executor writes approved configurations to —
    /// the same instance the breaker persists into. The simulator's fake
    /// executor keeps its own in-memory list, so this store is only wired
    /// into the device path.
    private static let webhookConfigStore = WebhookConfigStore()

    private nonisolated static func persistBreaker(_ state: CircuitBreaker.PersistedState) {
        Task { await webhookConfigStore.saveBreaker(state) }
    }

    /// The service the pipeline stages and executes against. The simulator has
    /// no HomeKit database, so it runs the fake executor over the demo fixture;
    /// a real device reads the shared home database.
    static func makeHomeKitService() -> any HomeKitWriting {
        #if targetEnvironment(simulator)
        FakeHomeKitService(graph: .demoFixture)
        #else
        DeviceHomeKitService(webhookStore: webhookConfigStore)
        #endif
    }
}
