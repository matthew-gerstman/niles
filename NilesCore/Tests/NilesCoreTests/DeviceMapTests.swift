import Foundation
import Testing
@testable import NilesCore

@Suite struct DeviceMapTests {

    // MARK: - Fixture (Syracuse-shaped)

    /// Two rooms in one zone; a light with two channels; a multi-gang
    /// accessory with two services. The shape and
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
}
