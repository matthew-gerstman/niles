import Foundation
import Testing
@testable import NilesCore

/// The W5 device map and staged alias writes (spec art_nM0AhJg8, W5):
/// `get_device_map` answers the whole home in ONE call — rooms with zone
/// membership, accessories with per-service channels and displayAs
/// categories, and the user's aliases — and alias management is a staged
/// write like any other: proposal shows alias + target, undo removes it.
@Suite struct DeviceMapTests {

    // MARK: - Fixture (Syracuse-shaped)

    /// Two rooms in one zone; a light with two channels; a multi-gang
    /// accessory with two services; one alias on the light. The shape and
    /// scale mirror the Syracuse capture (rooms grouped by zones, several
    /// services per accessory, channel values).
    private static var syracuseShaped: HomeGraph {
        let lamp = HomeGraph.Accessory(
            id: "acc-lamp",
            name: "Desk Lamp",
            supportsIdentify: true,
            reachable: true,
            category: "com.apple.hap.lightbulb",
            services: [
                HomeGraph.AccessoryService(
                    id: "svc-light",
                    name: "Lightbulb",
                    serviceType: "00000043-0000-1000-8000-0026BB765291",
                    characteristics: [
                        HomeGraph.CharacteristicRef(id: "ch-on", type: "On", name: "On", valueDescription: "1"),
                        HomeGraph.CharacteristicRef(id: "ch-bri", type: "Brightness", name: "Brightness", valueDescription: "30"),
                    ]
                )
            ]
        )
        let gang = HomeGraph.Accessory(
            id: "acc-gang",
            name: "Porch",
            reachable: true,
            category: "0FBA259B-05AC-46F2-875F-204ABB6D9FE7",
            services: [
                HomeGraph.AccessoryService(
                    id: "svc-left",
                    name: "Left",
                    serviceType: "00000049-0000-1000-8000-0026BB765291",
                    characteristics: [
                        HomeGraph.CharacteristicRef(id: "ch-left", type: "On", name: "On", valueDescription: "0")
                    ]
                ),
                HomeGraph.AccessoryService(
                    id: "svc-right",
                    name: "Right",
                    serviceType: "00000049-0000-1000-8000-0026BB765291",
                    characteristics: [
                        HomeGraph.CharacteristicRef(id: "ch-right", type: "On", name: "On", valueDescription: "0")
                    ]
                ),
            ]
        )
        return HomeGraph(
            homes: [
                HomeGraph.Home(
                    id: "home-1",
                    name: "Townhouse",
                    homeHubState: "connected",
                    rooms: [
                        HomeGraph.Room(id: "room-office", name: "Office", accessories: [lamp]),
                        HomeGraph.Room(id: "room-porch", name: "Porch", accessories: [gang]),
                    ],
                    zones: [HomeGraph.Zone(id: "zone-1", name: "Upstairs", roomIds: ["room-office"])]
                )
            ],
            aliases: [
                DeviceAlias(
                    id: "alias-1", alias: "Reading Lamp", accessoryId: "acc-lamp",
                    serviceId: nil, createdAt: Date(timeIntervalSince1970: 1_800_000_000)
                )
            ]
        )
    }

    private func makeCore() -> (fake: FakeHomeKitService, store: ProposalStore, core: CRUDCore) {
        let fake = FakeHomeKitService(graph: Self.syracuseShaped)
        let store = ProposalStore(homeKit: fake)
        return (fake, store, CRUDCore(store: store))
    }

    // MARK: - One-call map shape

    @Test func mapAnswersTheWholeHomeInOneCall() throws {
        let homes = DeviceMapBuilder.homes(Self.syracuseShaped)
        #expect(homes.count == 1)
        let home = homes[0]
        #expect(home.id == "home-1")
        #expect(home.name == "Townhouse")
        #expect(home.homeHubState == "connected")
        #expect(home.rooms.count == 2)

        // Room + zone membership.
        let office = home.rooms.first { $0.id == "room-office" }
        #expect(office?.name == "Office")
        #expect(office?.zone == "Upstairs")
        let porch = home.rooms.first { $0.id == "room-porch" }
        #expect(porch?.zone == nil)

        // Accessory: displayAs from the self-describing category form; the
        // opaque category UUID carries no displayAs (never a guess).
        let lamp = office?.accessories.first { $0.id == "acc-lamp" }
        #expect(lamp?.displayAs == "lightbulb")
        #expect(lamp?.category == "com.apple.hap.lightbulb")
        let gang = porch?.accessories.first { $0.id == "acc-gang" }
        #expect(gang?.displayAs == nil)
        #expect(gang?.category == "0FBA259B-05AC-46F2-875F-204ABB6D9FE7")

        // Per-service channels with values; corroborated displayAs on the
        // light service, and the multi-gang's two services stay distinct.
        let lightService = lamp?.services.first { $0.id == "svc-light" }
        #expect(lightService?.displayAs == "light")
        #expect(lightService?.channels.map(\.type) == ["On", "Brightness"])
        #expect(lightService?.channels.first { $0.type == "Brightness" }?.value == "30")
        let gangServices = gang?.services.map(\.id)
        #expect(gangServices == ["svc-left", "svc-right"])
        #expect(gang?.services.first?.displayAs == "switch")

        // Aliases render per accessory.
        #expect(lamp?.aliases == ["Reading Lamp"])
        #expect(gang?.aliases.isEmpty == true)
    }

    @Test func deviceMapListsAndGetsThroughTheCore() async throws {
        let (_, _, core) = makeCore()

        let rows = try await core.list(.deviceMap, filter: nil)
        #expect(rows.count == 1)
        #expect(rows[0].id == "home-1")
        #expect(rows[0].name == "Townhouse")

        let row = try await core.get(.deviceMap, id: "home-1")
        guard case .deviceMap(let map) = row else {
            Issue.record("expected a device-map row")
            return
        }
        #expect(map.rooms.count == 2)

        // A filter narrows to the named home; an unknown home id is notFound.
        #expect(try await core.list(.deviceMap, filter: ResourceFilter(homeId: "home-1")).count == 1)
        #expect(try await core.list(.deviceMap, filter: ResourceFilter(homeId: "home-9")).isEmpty)
        await #expect(throws: CRUDError.self) { try await core.get(.deviceMap, id: "home-9") }
    }

    // MARK: - Alias staging

    @Test func aliasStagesAndUndoes() async throws {
        let (fake, store, core) = makeCore()
        // The fixture already carries alias-1; remove it for this test's
        // baseline so the stage is a create.
        var bare = Self.syracuseShaped
        bare.aliases = []
        await fake.setGraph(bare)
        let before = try await fake.snapshot()

        // create(.alias) STAGES — nothing applies.
        let staged = try await core.create(
            .alias, .newAlias(accessoryId: "acc-lamp", serviceId: nil, alias: "Reading Lamp")
        )
        #expect(staged.state == .staged)
        #expect(try await fake.snapshot() == before)
        // The card shows the alias and its target.
        #expect(staged.card.contains { $0.text.contains("Reading Lamp") && $0.text.contains("Desk Lamp") })

        // Approve — the alias lands, verified by read-back.
        let executed = try await store.approve(id: staged.id)
        #expect(executed.state == .executed)
        #expect(executed.evidence.first?.verification == .verified)
        let graph = try await fake.snapshot()
        #expect(graph.aliases.map(\.alias) == ["Reading Lamp"])
        #expect(graph.aliases.first?.accessoryId == "acc-lamp")

        // The alias renders in the device map.
        let map = try await core.list(.deviceMap, filter: nil)
        guard case .deviceMap(let mapHome) = map[0],
            let lamp = mapHome.rooms.flatMap(\.accessories).first(where: { $0.id == "acc-lamp" })
        else {
            Issue.record("expected the device map row")
            return
        }
        #expect(lamp.aliases == ["Reading Lamp"])

        // Undo is staged and approved like any write — and it removes the alias.
        let revert = try await core.create(.undo, .undo(proposalId: staged.id))
        #expect(revert.state == .staged)
        #expect(try await store.approve(id: revert.id).state == .executed)
        #expect(try await fake.snapshot().aliases.isEmpty)
    }

    @Test func aliasUpdateAndRemoveStage() async throws {
        let (fake, store, core) = makeCore()

        // update — re-point the fixture alias's text; the id survives.
        let renamed = try await core.update(.alias, id: "alias-1", .name("Lamp"))
        #expect(renamed.state == .staged)
        #expect(try await store.approve(id: renamed.id).state == .executed)
        let afterRename = try await fake.snapshot()
        #expect(afterRename.aliases.first?.alias == "Lamp")
        #expect(afterRename.aliases.first?.id == "alias-1")

        // delete — staged, and the accessory itself is untouched.
        let removed = try await core.delete(.alias, id: "alias-1")
        #expect(removed.state == .staged)
        #expect(try await store.approve(id: removed.id).state == .executed)
        let afterRemove = try await fake.snapshot()
        #expect(afterRemove.aliases.isEmpty)
        #expect(afterRemove.homes.flatMap(\.rooms).flatMap(\.accessories).contains { $0.id == "acc-lamp" })
    }

    @Test func aliasRefusals() async throws {
        let (_, store, core) = makeCore()

        // Unknown alias id.
        await #expect(throws: ProposalPlanner.PlannerError.self) {
            try await core.update(.alias, id: "alias-9", .name("X"))
        }
        await #expect(throws: ProposalPlanner.PlannerError.self) {
            try await core.delete(.alias, id: "alias-9")
        }
        // Unknown accessory target.
        await #expect(throws: ProposalPlanner.PlannerError.self) {
            try await core.create(.alias, .newAlias(accessoryId: "acc-9", serviceId: nil, alias: "Ghost"))
        }
        // A service id must resolve on the target accessory.
        await #expect(throws: ProposalPlanner.PlannerError.self) {
            try await core.create(.alias, .newAlias(accessoryId: "acc-lamp", serviceId: "svc-9", alias: "Ghost"))
        }
        // Setting the same text on the same target is a no-op, not a card.
        await #expect(throws: ProposalPlanner.PlannerError.self) {
            try await core.create(.alias, .newAlias(accessoryId: "acc-lamp", serviceId: nil, alias: "Reading Lamp"))
        }
        // Nothing staged by any of it.
        #expect(await store.allProposals().contains { $0.state == .staged } == false)
    }

    @Test func aliasRidesABatch() async throws {
        let (_, store, core) = makeCore()

        let batch = try await core.create(
            .batch,
            .batch([
                BatchOperation(
                    tool: "set_alias",
                    arguments: ["accessoryId": .string("acc-gang"), "alias": .string("Porch Lights")]
                ),
            ])
        )
        #expect(batch.state == .staged)
        #expect(try await store.approve(id: batch.id).state == .executed)
        let graph = try await fakeSnapshot(store)
        // The fixture already seeds "Reading Lamp" on acc-lamp; the batch's
        // alias lands beside it — assert on the entry, not on ordering.
        #expect(graph.aliases.contains { $0.alias == "Porch Lights" && $0.accessoryId == "acc-gang" })
    }

    private func fakeSnapshot(_ store: ProposalStore) async throws -> HomeGraph {
        try await store.homeKit.snapshot()
    }
}
