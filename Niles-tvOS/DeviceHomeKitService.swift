import Foundation
import NilesCore

/// A `HomeKitWriting` backed by the real home database — the iOS twin.
///
/// Reads and writes both run on `HomeManagerHomeKitService`: the actor owns
/// the `HMHomeManager` and executes approved operations against it through
/// the resolver + continuation executor. On tvOS the write executor supports
/// characteristic writes, scene execution, and identify; structural
/// mutations are refused at execution with recorded evidence.
struct DeviceHomeKitService: HomeKitWriting {
    private let reader = HomeManagerHomeKitService()

    func snapshot() async throws -> HomeGraph {
        try await reader.snapshot()
    }

    func perform(_ operation: HomeKitOperation) async throws -> String? {
        try await reader.perform(operation)
    }
}
