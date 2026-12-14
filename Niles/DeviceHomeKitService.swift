import Foundation
import NilesCore

/// A `HomeKitWriting` backed by the real home database.
///
/// Reads and writes both run on `HomeManagerHomeKitService`: the actor owns
/// the `HMHomeManager` and executes approved operations against it through
/// the resolver + continuation executor (spec: write execution).
struct DeviceHomeKitService: HomeKitWriting {
    // `var` rather than `let`: the webhookStore initializer replaces the
    // default-constructed reader, and Swift forbids initializing a `let`
    // property twice.
    private var reader = HomeManagerHomeKitService()

    init() {}

    init(webhookStore: WebhookConfigStore) {
        reader = HomeManagerHomeKitService(webhookStore: webhookStore)
    }

    func snapshot() async throws -> HomeGraph {
        try await reader.snapshot()
    }

    func perform(_ operation: HomeKitOperation) async throws -> String? {
        try await reader.perform(operation)
    }

    func webhookConfigurations() async -> [WebhookConfiguration] {
        await reader.webhookConfigurations()
    }
}
