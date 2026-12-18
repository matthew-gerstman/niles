import Foundation
import HomeKit
import Testing

@testable import NilesCore

@Suite struct CommandContractTests {
    static var seededGraph: HomeGraph {
        let lamp = HomeGraph.Accessory(
            id: "acc-1",
            name: "Desk Lamp",
            supportsIdentify: true,
            services: [
                HomeGraph.AccessoryService(
                    id: "svc-1",
                    name: "Lightbulb",
                    serviceType: "00000049-0000-1000-8000-0026BB765291",
                    characteristics: [
                        HomeGraph.CharacteristicRef(id: "ch-1", type: "On", name: "On", valueDescription: "0"),
                        HomeGraph.CharacteristicRef(
                            id: "ch-2", type: "Brightness", name: "Brightness"
                        ),
                    ]
                )
            ]
        )
        let scene = HomeGraph.Scene(
            id: "scene-1",
            name: "Goodnight",
            actions: [
                HomeGraph.SceneAction(
                    accessoryId: "acc-1", accessoryName: "Desk Lamp", service: nil,
                    characteristic: "On", characteristicName: "On", valueDescription: "false"
                )
            ]
        )
        var replacement = lamp
        replacement.id = "acc-2"
        replacement.name = "New Lamp"
        replacement.services[0].id = "svc-2"
        replacement.services[0].characteristics = [
            .init(id: "ch-3", type: "On", name: "On", valueDescription: "0")
        ]
        return HomeGraph(
            homes: [
                HomeGraph.Home(
                    id: "home-1",
                    name: "Townhouse",
                    rooms: [
                        HomeGraph.Room(id: "room-1", name: "Office", accessories: [lamp]),
                        .init(id: "room-2", name: "Study", accessories: [replacement]),
                        .init(id: "default", name: "Default Room"),
                    ],
                    zones: [HomeGraph.Zone(id: "zone-1", name: "Upstairs", roomIds: ["room-1"])],
                    scenes: [scene],
                    serviceGroups: [.init(id: "group-1", name: "Lights")],
                    triggers: [
                        .init(
                            id: "trigger-1", name: "Old", isEnabled: false, linkedSceneIds: ["scene-1"],
                            detail: .event(.reading(events: [
                                .init(type: "presence", characteristicType: nil, valueDescription: "away")
                            ], predicate: nil)))
                    ]
                )
            ])
    }

    // Each CLI command gets an isolated graph. A valid request may stage
    // a proposal, but only a separate decision can modify that graph.
    private static let inputs = #"""
        {
            "assign_accessory_to_room": {"accessoryId": "acc-1", "roomId": "room-2"},
            "cancel_proposal": {"proposalId": "stub"},
            "create": {"kind": "room", "homeId": "home-1", "name": "Studio"},
            "delete": {"entityId": "room-1"},
            "export_configuration": {},
            "get_details": {},
            "get_device_map": {},
            "get_events": {},
            "get_lock_state": {"homeId": "home-1", "accessoryId": "acc-1", "serviceId": "svc-1"},
            "get_proposal": {"proposalId": "stub"},
            "migrate_actions": {"accessoryId": "acc-1", "apply": true, "replacementId": "acc-2"},
            "preview": {"tool": "rename", "arguments": {"entityId": "room-1", "newName": "Den"}},
            "rename": {"entityId": "room-1", "newName": "Den"},
            "rename_service": {"accessoryId": "acc-1", "name": "Studio", "service": "svc-1"},
            "search": {"query": "Desk Lamp"},
            "set_display_as": {"accessoryId": "acc-1", "serviceId": "svc-1", "displayAs": "light"},
            "set_trigger_state": {"triggerId": "trigger-1", "enabled": true},
            "stage_batch": {"operations": [{"tool": "rename", "arguments": {"entityId": "room-1", "newName": "Den"}}]},
            "status": {},
            "update": {"entityId": "zone-1", "rooms": ["room-2"]}
        }
        """#

    @Test func advertisedTools() async throws {
        let cases = try #require(JSONSerialization.jsonObject(with: Data(Self.inputs.utf8)) as? [String: [String: Any]])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let seed = ProposalStore(homeKit: FakeHomeKitService(), configurationOnly: true)
        let catalog = await LocalCommands(store: seed).handle(Data(#"{"name":"tools","arguments":{}}"#.utf8))
        let listed = try #require(JSONSerialization.jsonObject(with: catalog) as? [String: [[String: Any]]])
        let tools = try #require(listed["tools"])
        #expect(Set(cases.keys) == Set(tools.compactMap { $0["name"] as? String }))
        for tool in tools {
            let schema = try #require(tool["inputSchema"] as? [String: Any])
            #expect(schema["type"] as? String == "object")
        }
        for (name, input) in cases {
            var graph = Self.seededGraph
            if name == "get_lock_state" {
                graph.homes[0].rooms[0].accessories[0].services[0].characteristics = [
                    .init(id: "lock", type: HMCharacteristicTypeCurrentLockMechanismState, valueDescription: "1")
                ]
            }
            let fake = FakeHomeKitService(graph: graph)
            let store = ProposalStore(homeKit: fake, eventStore: HomeEventStore(directory: directory), configurationOnly: true)
            var args = input
            if name == "get_proposal" || name == "cancel_proposal" {
                let staged = try await store.stage(
                    tool: "rename", arguments: ["entityId": .string("room-1"), "newName": .string("Den")])
                args["proposalId"] = staged.id
            }
            let data = try JSONSerialization.data(withJSONObject: ["name": name, "arguments": args])
            let reply = await LocalCommands(store: store).handle(data)
            let result = try #require(JSONSerialization.jsonObject(with: reply) as? [String: Any])
            #expect(result["commandError"] == nil, "Failed tool: \(name)")
            #expect(try await fake.snapshot() == graph)
            let proposals = await store.allProposals()
            if WriteToolRegistry(store: store).toolNames.contains(name) && name != "get_proposal" {
                let proposal = try #require(proposals.first, "Missing proposal for \(name)")
                #expect(proposals.count == 1 && proposal.state == .staged)
                let done = try await store.approve(id: proposal.id)
                #expect(done.state == .executed, "Execution failed for \(name)")
                #expect(WriteVerification.of(done) == .verified, "Unverified tool: \(name)")
            } else if name == "cancel_proposal" {
                #expect(proposals.first?.state == .denied)
            } else if name != "get_proposal" {
                #expect(proposals.isEmpty)
            }
        }
    }
    @Test func serviceTarget() async throws {
        for first in ["0", "1"] {
            var graph = Self.seededGraph
            let services = [1, 2].map { index in
                HomeGraph.AccessoryService(
                    id: "gang-\(index)", name: "Relay", serviceIndex: index,
                    characteristics: [
                        .init(
                            id: "on-\(index)", type: "On", name: "On", valueDescription: index == 1 ? first : "0")
                    ])
            }
            graph.homes[0].rooms[0].accessories[0].services = services
            let fake = FakeHomeKitService(graph: graph)
            let store = ProposalStore(homeKit: fake)

            let p = try await store.stage(
                tool: "write_characteristic",
                arguments: [
                    "accessoryId": .string("acc-1"), "serviceIndex": .int(2), "characteristic": .string("On"),
                    "value": .bool(true),
                ])
            let done = try await store.approve(id: p.id)
            let after = try await fake.snapshot()

            let values = after.homes[0].rooms[0].accessories[0].services.map {
                $0.characteristics[0].valueDescription
            }
            #expect(values.first == first)
            #expect(values.last != "0")
            #expect(WriteVerification.of(done) == .verified)
        }
    }
}
