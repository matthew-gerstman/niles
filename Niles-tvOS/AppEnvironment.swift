import Foundation
import NilesCore

/// The tvOS process-wide store — the iOS `AppEnvironment` twin. One instance,
/// built here and handed to `NilesApp` as its state; every screen observes it.
@MainActor
enum AppEnvironment {
    static let shared: LiveNilesStore = {
        let coordinator = ServerCoordinator(homeKitService: makeHomeKitService())
        return LiveNilesStore(
            coordinator: coordinator,
            notifier: .shared
        )
    }()

    /// The service the pipeline stages and executes against. The simulator has
    /// no HomeKit database, so it runs the fake executor over the demo fixture;
    /// a real Apple TV reads the shared home database.
    ///
    /// tvOS execution limits (verified against the tvOS 27 SDK, PR #128):
    /// characteristic writes, scene execution, and identify are supported;
    /// structural mutations are refused at execution with recorded evidence.
    /// The review UI surfaces that refusal in plain language — it never
    /// pretends a structural write can execute.
    static func makeHomeKitService() -> any HomeKitWriting {
        #if targetEnvironment(simulator)
        FakeHomeKitService(graph: .demoFixture)
        #else
        DeviceHomeKitService()
        #endif
    }
}
