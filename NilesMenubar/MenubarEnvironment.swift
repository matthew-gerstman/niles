import Foundation
import NilesCore

@MainActor
struct MenubarEnvironment {
    let listener: LocalListener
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
            store = ProposalStore(homeKit: FakeHomeKitService(graph: graph), eventStore: events, configurationOnly: true)
            listener = LocalListener(port: LocalEndpoint.fixturePort, store: store)
            return
        }
        #endif
        isFixture = false
        let manager = HomeManagerHomeKitService()
        service = manager
        events = HomeEventStore()
        store = ProposalStore(homeKit: manager, persistence: ProposalStoreFile(), eventStore: events, configurationOnly: true)
        listener = LocalListener(port: LocalEndpoint.port, store: store)
    }
}
