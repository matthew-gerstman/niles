import Foundation
import Testing
import MCP
@testable import NilesCore

/// W4 capture and the `get_events` read: the graph diff records
/// characteristic changes, reachability flips, and scene executions with
/// timestamps; `get_events` returns them filtered, with the foreground-only
/// honesty line and explicit gap markers; the event-query resource reads
/// the same log through the CRUD core.
@Suite struct HomeEventCaptureTests {

    private var t0: Date { Date(timeIntervalSince1970: 1_800_000_000) }

    /// A unique scratch directory per call — tests must never share an
    /// event store file (queries would read each other's events).
    private var tempDirectory: URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("niles-event-capture-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Fixtures

    /// One lamp (service svc-1, On + Brightness) in one room, one scene.
    private static func graph(
        lampOn: String? = "false", reachable: Bool = true, sceneRan: Date? = nil
    ) -> HomeGraph {
        var lamp = HomeGraph.Accessory(
            id: "acc-1", name: "Desk Lamp",
            reachable: reachable,
            services: [
                HomeGraph.AccessoryService(
                    id: "svc-1", name: "Lightbulb", serviceType: "lightbulb",
                    characteristics: [
                        HomeGraph.CharacteristicRef(
                            id: "ch-on", type: "On", name: "On",
                            valueDescription: lampOn
                        )
                    ]
                )
            ]
        )
        lamp.reachable = reachable
        let scene = HomeGraph.Scene(id: "scene-1", name: "Goodnight", lastExecutionDate: sceneRan)
        return HomeGraph(homes: [
            HomeGraph.Home(id: "home-1", name: "Townhouse", rooms: [
                HomeGraph.Room(id: "room-1", name: "Office", accessories: [lamp])
            ], scenes: [scene])
        ])
    }

    // MARK: - The pure diff

    @Test func diffRecordsChangesReachabilityAndSceneRuns() {
        let previous = Self.graph()
        let current = Self.graph(
            lampOn: "true", reachable: false, sceneRan: t0.addingTimeInterval(-5)
        )

        let events = HomeEventDiff.events(between: previous, and: current, at: t0)

        #expect(events.count == 3)
        #expect(events.contains { event in
            event.kind == .characteristicChange
                && event.accessoryId == "acc-1"
                && event.characteristic == "On"
                && event.valueDescription == "true"
        })
        #expect(events.contains { event in
            event.kind == .reachability && event.accessoryId == "acc-1" && event.detail == "unreachable"
        })
        #expect(events.contains { event in
            event.kind == .sceneExecution && event.detail == "Goodnight" && event.at == t0.addingTimeInterval(-5)
        })
        // Every observation carries the timestamp it was observed at (the
        // scene event carries HomeKit's own stamp).
        #expect(events.allSatisfy { $0.at == t0 || $0.at == t0.addingTimeInterval(-5) })
    }

    @Test func anUnchangedGraphProducesNoEvents() {
        let previous = Self.graph()
        let events = HomeEventDiff.events(between: previous, and: Self.graph(), at: t0)
        #expect(events.isEmpty)
    }

    @Test func aFirstSnapshotObservesNothingRetrospectively() {
        // A launch with no previous graph: everything is "as it was when we
        // arrived" — no event storm on startup.
        let events = HomeEventDiff.events(between: nil, and: Self.graph(), at: t0)
        #expect(events.isEmpty)
    }

    // MARK: - get_events and the event-query resource

    private func makeRegistry(
        _ store: HomeEventStore
    ) -> (ReadToolRegistry, ProposalStore, CRUDCore) {
        let fake = FakeHomeKitService()
        let proposalStore = ProposalStore(homeKit: fake, eventStore: store)
        return (ReadToolRegistry(service: fake, eventStore: store), proposalStore, CRUDCore(store: proposalStore))
    }

    @Test func getEventsReturnsRecordedEventsWithTimestampsAndTheHonestyLine() async throws {
        let eventStore = HomeEventStore(directory: tempDirectory)
        let (registry, _, _) = makeRegistry(eventStore)
        await eventStore.beginCapture()
        await eventStore.record(HomeEvent(at: t0, kind: .characteristicChange, accessoryId: "acc-1", accessoryName: "Desk Lamp", characteristic: "On", valueDescription: "true"))
        await eventStore.record(HomeEvent(at: t0.addingTimeInterval(1), kind: .reachability, accessoryId: "acc-1", accessoryName: "Desk Lamp", detail: "unreachable"))

        let result = await registry.call(name: "get_events", arguments: nil)
        #expect(result.isError == false)
        let text = try Self.text(of: result)
        #expect(text.contains("characteristic-change"))
        #expect(text.contains("reachability"))
        #expect(text.contains("Desk Lamp"))
        // ISO timestamps on the rows.
        #expect(text.contains(ISOTimestamps.render(t0).prefix(10)))
        // The foreground-only honesty line rides every result.
        #expect(text.contains("Foreground-only"))
    }

    @Test func getEventsFiltersByTypeAndAccessory() async throws {
        let eventStore = HomeEventStore(directory: tempDirectory)
        let (registry, _, _) = makeRegistry(eventStore)
        await eventStore.record(HomeEvent(at: t0, kind: .characteristicChange, accessoryId: "acc-1", characteristic: "On", valueDescription: "true"))
        await eventStore.record(HomeEvent(at: t0.addingTimeInterval(1), kind: .reachability, accessoryId: "acc-2", detail: "unreachable"))

        let reachability = await registry.call(name: "get_events", arguments: [
            "type": .string("reachability")
        ])
        let reachabilityText = try Self.text(of: reachability)
        #expect(reachabilityText.contains("unreachable"))
        #expect(!reachabilityText.contains("characteristic-change"))

        let lampOnly = await registry.call(name: "get_events", arguments: [
            "accessoryId": .string("acc-1")
        ])
        let lampText = try Self.text(of: lampOnly)
        #expect(lampText.contains("characteristic-change"))
        #expect(!lampText.contains("unreachable"))
    }

    @Test func getEventsRefusesAnUnknownTypeAndAnUnwiredStore() async throws {
        let eventStore = HomeEventStore(directory: tempDirectory)
        let (registry, _, _) = makeRegistry(eventStore)

        let badType = await registry.call(name: "get_events", arguments: ["type": .string("weather")])
        #expect(badType.isError == true)

        let unwired = ReadToolRegistry(service: FakeHomeKitService())
        let noStore = await unwired.call(name: "get_events", arguments: nil)
        #expect(noStore.isError == true)
    }

    @Test func theEventQueryResourceReadsTheSameLogThroughTheCore() async throws {
        let eventStore = HomeEventStore(directory: tempDirectory)
        let (_, _, core) = makeRegistry(eventStore)
        await eventStore.record(HomeEvent(at: t0, kind: .characteristicChange, accessoryId: "acc-1", accessoryName: "Desk Lamp", characteristic: "On", valueDescription: "true"))

        let rows = try await core.list(.eventQuery, filter: nil)
        #expect(rows.count == 1)
        #expect(rows.first?.id != nil)
        #expect(rows.first?.name == "Desk Lamp")

        let row = try await core.get(.eventQuery, id: rows.first!.id)
        #expect(row.id == rows.first!.id)
    }

    private static func text(of result: CallTool.Result) throws -> String {
        guard case .text(let text, _, _) = result.content.first! else {
            throw CocoaError(.fileReadUnknown)
        }
        return text
    }
}
