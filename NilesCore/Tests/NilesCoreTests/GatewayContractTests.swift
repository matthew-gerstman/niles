import Foundation
import MCP
import Testing

@testable import NilesCore

@Suite struct GatewayContractTests {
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

    // Every advertised tool gets a valid call through a real MCP session.
    // An independent graph per case prevents order dependencies.
    private static let inputs = #"""
        {
            "assign_accessory_to_room": {"accessoryId": "acc-1", "roomId": "room-2"},
            "create": {"kind": "room", "homeId": "home-1", "name": "Studio"},
            "create_event_trigger": {"homeId": "home-1", "name": "Studio", "events": [{"presence": "atHome"}]},
            "create_room": {"homeId": "home-1", "name": "Studio"},
            "create_scene": {"homeId": "home-1", "name": "Studio", "actions": [{"accessoryId": "acc-1", "characteristic": "On", "value": true}]},
            "create_service_group": {"homeId": "home-1", "name": "Studio"},
            "create_timer_trigger": {"homeId": "home-1", "name": "Studio", "fireDate": "2031-12-13T07:30:00Z"},
            "create_webhook": {"url": "https://example.invalid/deliver", "events": ["reachability"]},
            "create_zone": {"homeId": "home-1", "name": "Studio"},
            "delete": {"entityId": "room-1"},
            "delete_room": {"roomId": "room-2"},
            "delete_scene": {"sceneId": "scene-1"},
            "delete_service_group": {"groupId": "group-1"},
            "delete_trigger": {"triggerId": "trigger-1"},
            "delete_webhook": {"webhookId": "hook-1"},
            "delete_zone": {"zoneId": "zone-1"},
            "execute_scene": {"sceneId": "scene-1"},
            "get_details": {},
            "get_device_map": {},
            "get_events": {},
            "get_homes": {},
            "get_proposal": {"proposalId": "stub"},
            "get_rooms": {},
            "get_scenes": {},
            "get_service_groups": {},
            "get_triggers": {},
            "get_zones": {},
            "identify_accessory": {"accessoryId": "acc-1"},
            "migrate_actions": {"accessoryId": "acc-1", "apply": true, "replacementId": "acc-2"},
            "remove_accessory": {"accessoryId": "acc-1"},
            "rename": {"entityId": "room-1", "newName": "Den"},
            "rename_accessory": {"accessoryId": "acc-1", "name": "Studio"},
            "rename_room": {"roomId": "room-2", "name": "Studio"},
            "rename_scene": {"sceneId": "scene-1", "name": "Studio"},
            "rename_service": {"accessoryId": "acc-1", "name": "Studio", "service": "svc-1"},
            "rename_service_group": {"groupId": "group-1", "name": "Studio"},
            "rename_zone": {"zoneId": "zone-1", "name": "Studio"},
            "search": {"query": "Desk Lamp"},
            "set_display_as": {"accessoryId":"acc-1","serviceId":"svc-1","displayAs":"light"},
            "set_scene_actions": {"sceneId": "scene-1", "actions": [{"accessoryId": "acc-1", "characteristic": "On", "value": true}]},
            "set_service_group_members": {"groupId": "group-1", "serviceIds": ["svc-1"]},
            "set_trigger_state": {"triggerId": "trigger-1", "enabled": true},
            "set_zone_rooms": {"zoneId": "zone-1", "roomIds": ["room-2"]},
            "stage_batch": {"operations": [{"tool": "rename", "arguments": {"entityId": "room-1", "newName": "Den"}}]},
            "unblock_accessory": {"accessoryId": "acc-1"},
            "update": {"entityId": "zone-1", "rooms": ["room-2"]},
            "update_event_trigger": {"triggerId": "trigger-1", "events": [{"presence": "atHome"}]},
            "update_webhook": {"webhookId": "hook-1", "events": ["reachability"]},
            "write_characteristic": {"accessoryId": "acc-1", "characteristic": "On", "value": true}
        }
        """#

    @Test func advertisedTools() async throws {
        let cases = try JSONDecoder().decode(
            [String: [String: Value]].self, from: Data(Self.inputs.utf8))
        let service = FakeHomeKitService()
        let seed = ProposalStore(homeKit: service)
        let expected = ReadToolRegistry(service: service).toolNames.union(
            WriteToolRegistry(store: seed).toolNames)
        #expect(Set(cases.keys) == expected)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        for (name, input) in cases {
            let graph = Self.seededGraph
            let fake = FakeHomeKitService(graph: graph)
            _ = try await fake.perform(
                .configureWebhook(
                    .init(
                        id: "hook-1", url: #require(URL(string: "https://example.invalid/a")),
                        eventTypes: [.sceneExecution], createdAt: Date())))
            let store = ProposalStore(homeKit: fake, eventStore: HomeEventStore(directory: directory))
            let gateway = MCPGateway(serverFactory: NilesServerFactory.makeFactory(store: store))
            let h = [
                "Accept": "application/json, text/event-stream", "Content-Type": "application/json",
                "Host": "127.0.0.1:8902",
            ]
            let start = await gateway.handle(
                .init(
                    method: "POST", headers: h,
                    body: Data(
                        #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"audit","version":"1"}}}"#
                            .utf8), path: "/mcp"))
            let sid = try #require(start.headers[MCP.HTTPHeaderName.sessionID])
            if case .stream(let stream, _) = start { for try await _ in stream {} }
            let headers = h.merging([MCP.HTTPHeaderName.sessionID: sid]) { a, _ in a }
            _ = await gateway.handle(
                .init(
                    method: "POST", headers: headers,
                    body: Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8), path: "/mcp")
            )
            var args = input
            if name == "get_proposal" {
                let staged = try await store.stage(
                    tool: "rename", arguments: ["entityId": .string("room-1"), "newName": .string("Den")])
                args["proposalId"] = .string(staged.id)
            }
            let params = try JSONEncoder().encode(
                Value.object(["name": .string(name), "arguments": .object(args)]))
            let payload =
                #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":"#
                + String(decoding: params, as: UTF8.self) + "}"
            let reply = await gateway.handle(
                .init(method: "POST", headers: headers, body: Data(payload.utf8), path: "/mcp"))
            var bytes = reply.bodyData ?? Data()
            if case .stream(let stream, _) = reply {
                for try await chunk in stream { bytes.append(chunk) }
            }
            let body = String(decoding: bytes, as: UTF8.self)
            let line = body.split(separator: "\n").first(where: {
                $0.hasPrefix("data: {") || $0.hasPrefix("data:{")
            })

            let obj = try #require(
                try JSONSerialization.jsonObject(with: line.map { Data($0.dropFirst(5).utf8) } ?? bytes)
                    as? [String: Any])
            let result = try #require(obj["result"] as? [String: Any], "No result for \(name)")
            #expect(result["isError"] as? Bool != true, "Failed tool: \(name)")
            #expect(try await fake.snapshot() == graph)
            let proposals = await store.allProposals()
            if WriteToolRegistry(store: store).toolNames.contains(name) && name != "get_proposal" {
                let proposal = try #require(proposals.first, "Missing proposal for \(name)")
                #expect(proposals.count == 1 && proposal.state == .staged)
                let done = try await store.approve(id: proposal.id)
                #expect(done.state == .executed, "Execution failed for \(name)")
                #expect(WriteVerification.of(done) == .verified, "Unverified tool: \(name)")
            } else if name != "get_proposal" {
                #expect(proposals.isEmpty)
            }
            await gateway.stop()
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
