import Foundation
import NilesCore

/// The Mac has no paired agents, phone dashboard, webhook dispatcher or periodic home scan.
@MainActor
struct MenubarEnvironment {
    let coordinator: ServerCoordinator
    let events: HomeEventStore
    let service: HomeManagerHomeKitService?
    let store: ProposalStore
    let isFixture: Bool

    init() {
        #if DEBUG
        if CommandLine.arguments.contains("--fixture") {
            isFixture = true
            service = nil
            events = HomeEventStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            let lamps = (1...40).map { index in
                HomeGraph.Accessory(id: "lamp-\(index)", name: "Desk Lamp \(index)", services: [
                    .init(id: "service-\(index)", name: "Light", characteristics: [
                        .init(id: "on-\(index)", type: "On", name: "On", valueDescription: "0")
                    ])
                ])
            }
            let graph = HomeGraph(homes: [.init(id: "house", name: "Sample Home", rooms: [
                .init(id: "study", name: "Study", accessories: lamps),
                .init(id: "office", name: "Office")
            ])])
            coordinator = ServerCoordinator(port: LocalEndpoint.fixturePort, scope: .thisDeviceOnly,
                homeKitService: FakeHomeKitService(graph: graph), proposalStoreFile: nil, eventStore: events)
            store = coordinator.proposalStore!
            return
        }
        #endif
        isFixture = false
        let manager = HomeManagerHomeKitService()
        service = manager
        events = HomeEventStore()
        coordinator = ServerCoordinator(port: LocalEndpoint.port, scope: .thisDeviceOnly,
                                         homeKitService: manager, eventStore: events)
        store = coordinator.proposalStore!
    }
}
