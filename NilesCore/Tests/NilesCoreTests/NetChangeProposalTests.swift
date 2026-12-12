import Foundation
import Testing
@testable import NilesCore

/// OD-5: a proposal card must state the NET change, not replay the list.
///
/// The recorded Mac run staged a scene update whose real effect was one lamp
/// (Living Room Table Lamp, Brightness 30 → 40) and got a card reading
/// "5 added, 5 removed" with five remove rows and five add rows — four of them
/// the same action stated twice. Two independent defects produced that:
///
/// 1. `SceneActionKey` compared the characteristic as a raw string, so the
///    friendly name the read (and the card) shows never matched the type UUID
///    the graph row carries: every restated action diffed as a brand-new one.
/// 2. Even a genuine value edit was emitted as a removal plus an addition, so
///    the summary could only ever say "N added, N removed".
///
/// Follows the PR #15 validation-test pattern: pure fixtures over
/// `FakeHomeKitService`, planner output asserted directly.
@Suite struct NetChangeProposalTests {

    // MARK: - Fixtures

    /// Characteristic and service types as the live read renders them: the
    /// identity is a UUID, and "Brightness" is the friendly name beside it.
    private static let brightnessType = "00000008-0000-1000-8000-0026BB765291"
    private static let powerStateType = "00000025-0000-1000-8000-0026BB765291"
    private static let lightbulbType = "00000043-0000-1000-8000-0026BB765291"

    private static func brightnessService(
        id: String, name: String, serviceIndex: Int? = nil
    ) -> HomeGraph.AccessoryService {
        HomeGraph.AccessoryService(
            id: id,
            name: name,
            serviceType: lightbulbType,
            serviceIndex: serviceIndex,
            characteristics: [
                HomeGraph.CharacteristicRef(
                    id: "ch-\(id)-brightness", type: brightnessType, name: "Brightness"
                ),
                HomeGraph.CharacteristicRef(
                    id: "ch-\(id)-power", type: powerStateType, name: "Power State"
                ),
            ]
        )
    }

    private static func lamp(id: String, name: String) -> HomeGraph.Accessory {
        HomeGraph.Accessory(
            id: id,
            name: name,
            reachable: true,
            bridged: false,
            category: "com.apple.hap.lightbulb",
            services: [brightnessService(id: "svc-\(id)", name: name)]
        )
    }

    /// The recorded run's home: the "Chill" scene holds five lamps, all at 30,
    /// rendered the way the live read renders them — ids for identity, human
    /// names beside them, type UUIDs for the characteristic.
    private static func chillHome() -> HomeGraph.Home {
        let lamps = [
            lamp(id: "acc-table-lamp", name: "Living Room Table Lamp"),
            lamp(id: "acc-chandelier", name: "Dining Room Chandelier"),
            lamp(id: "acc-accent", name: "Living Room Accent Lights"),
            lamp(id: "acc-room-lights", name: "Living room Lights"),
            lamp(id: "acc-kitchen", name: "Kitchen"),
        ]
        let actions = lamps.map { accessory in
            HomeGraph.SceneAction(
                accessoryId: accessory.id,
                accessoryName: accessory.name,
                service: accessory.name,
                serviceId: "svc-\(accessory.id)",
                characteristic: brightnessType,
                characteristicName: "Brightness",
                valueDescription: "30"
            )
        }
        var home = HomeGraph.Home(
            id: "home-1",
            name: "Syracuse",
            rooms: [
                HomeGraph.Room(id: "room-living", name: "Living Room", accessories: lamps),
                HomeGraph.Room(
                    id: "room-outdoor", name: "Outdoor",
                    accessories: [lamp(id: "acc-porch", name: "Porch Light")]
                ),
                HomeGraph.Room(
                    id: "room-bedroom", name: "Bedroom",
                    accessories: [lamp(id: "acc-bedroom", name: "Bedroom Lamp")]
                ),
            ],
            zones: [HomeGraph.Zone(
                id: "zone-downstairs", name: "Downstairs",
                roomIds: ["room-living", "room-bedroom"]
            )],
            scenes: [HomeGraph.Scene(id: "scene-chill", name: "Chill", actions: actions)],
            serviceGroups: [HomeGraph.ServiceGroup(
                id: "group-lights", name: "Lights",
                services: [HomeGraph.ServiceRef(
                    id: "svc-acc-table-lamp", name: "Living Room Table Lamp",
                    serviceType: nil, accessoryId: "acc-table-lamp",
                    accessoryName: "Living Room Table Lamp"
                )]
            )]
        )
        home.triggers = [HomeGraph.Trigger(
            id: "trigger-evening", name: "Evening", isEnabled: true,
            linkedSceneIds: ["scene-chill"],
            detail: .event(.init(
                events: [
                    HomeGraph.EventRef(
                        type: "characteristic", characteristicType: brightnessType,
                        valueDescription: "30", accessoryId: "acc-table-lamp"
                    ),
                    HomeGraph.EventRef(
                        type: "characteristic", characteristicType: brightnessType,
                        valueDescription: "30", accessoryId: "acc-chandelier"
                    ),
                ],
                predicate: nil,
                readable: true
            ))
        )]
        return home
    }

    private static func chillGraph() -> HomeGraph {
        HomeGraph(homes: [chillHome()])
    }

    /// The spec an agent builds by restating a row it just read: the identity
    /// the payload gave it, and the spelling the card shows for the
    /// characteristic ("Brightness", not the type UUID). This is what the
    /// recorded run actually sent.
    private static func restated(
        _ action: HomeGraph.SceneAction, value: Int? = nil
    ) -> SceneActionSpec {
        SceneActionSpec(
            accessoryId: action.accessoryId ?? "",
            service: action.service,
            serviceIndex: action.serviceIndex,
            characteristic: action.characteristicName ?? action.characteristic,
            value: .int(value ?? Int(action.valueDescription) ?? 0)
        )
    }

    private func chillScene(_ graph: HomeGraph) throws -> HomeGraph.Scene {
        let home = try #require(graph.homes.first)
        return try #require(home.scenes.first { $0.id == "scene-chill" })
    }

    // MARK: - The round trip: read, restate, move one value

    /// The failing-before test. Read the scene, rebuild every spec from that
    /// read, move one lamp's brightness, plan the update. Before the fix this
    /// produced five removals and five additions and no change at all; now it
    /// is one change and four untouched actions.
    @Test func restatedSceneWithOneMovedValueIsOneChange() async throws {
        let fake = FakeHomeKitService(graph: Self.chillGraph())
        let read = try await fake.snapshot()
        let scene = try chillScene(read)

        var specs = scene.actions.map { Self.restated($0) }
        let lampIndex = try #require(specs.firstIndex { $0.accessoryId == "acc-table-lamp" })
        specs[lampIndex] = Self.restated(scene.actions[lampIndex], value: 40)

        let plan = try ProposalPlanner.plan(
            .setSceneActions(sceneId: scene.id, actions: specs), graph: read
        )

        // One entry, one row, one change — nothing for the four restated lamps.
        #expect(plan.entries.count == 1)
        #expect(plan.entries.first?.op == .update)
        #expect(plan.entries.first?.before == "Living Room Table Lamp: Brightness 30")
        #expect(plan.entries.first?.after == "Living Room Table Lamp: Brightness 40")
        #expect(!plan.card.contains { $0.kind == .remove })
        #expect(!plan.card.contains { $0.kind == .add })
        #expect(plan.card.contains {
            $0.kind == .plain && $0.text == "“Chill” · Living Room Table Lamp: Brightness 30 → 40"
        })
        #expect(plan.card.contains { $0.text == "4 existing actions unchanged." })

        // The summary states the net effect and never "N added, N removed".
        #expect(plan.summary == "Update scene “Chill”: 1 action changed, 4 actions unchanged")
        #expect(!plan.summary.contains("added"))
        #expect(!plan.summary.contains("removed"))

        // HomeKit still gets a remove plus an add — only the report changed.
        let operation = try #require(plan.operations.first)
        guard case .setSceneActions(_, _, let add, let remove) = operation else {
            Issue.record("expected a setSceneActions operation, got \(operation)")
            return
        }
        #expect(add.count == 1)
        #expect(remove.count == 1)
        #expect(add.first?.value == .int(40))
    }

    // MARK: - One test per spelling the identity must tolerate

    @Test func keysMatchCharacteristicSpellingCase() {
        let shown = SceneActionKey(
            accessoryId: "acc-1", service: "Lightbulb",
            characteristic: "Brightness", valueDescription: "30"
        )
        let written = SceneActionKey(
            accessoryId: "acc-1", service: "Lightbulb",
            characteristic: "brightness", valueDescription: "30"
        )
        #expect(shown == written)
        #expect(Set([shown, written]).count == 1)
    }

    @Test func keysMatchAccessoryNameAgainstId() throws {
        let home = try #require(Self.chillGraph().homes.first)
        // A row captured before ids were read carries the name and no id.
        let readRow = HomeGraph.SceneAction(
            accessoryId: nil,
            accessoryName: "Living Room Table Lamp",
            service: nil,
            characteristic: Self.brightnessType,
            characteristicName: "Brightness",
            valueDescription: "30"
        )
        let spec = SceneActionSpec(
            accessoryId: "acc-table-lamp", service: nil,
            characteristic: "Brightness", value: .int(30)
        )
        #expect(
            SceneActionKey(action: readRow, resolvingIn: home)
                == SceneActionKey(spec: spec, resolvingIn: home)
        )
    }

    @Test func keysMatchNumericRendering() {
        let read = SceneActionKey(
            accessoryId: "acc-1", service: "Lightbulb",
            characteristic: Self.brightnessType, valueDescription: "30"
        )
        let restated = SceneActionKey(
            accessoryId: "acc-1", service: "Lightbulb",
            characteristic: Self.brightnessType, valueDescription: "30.0"
        )
        let moved = SceneActionKey(
            accessoryId: "acc-1", service: "Lightbulb",
            characteristic: Self.brightnessType, valueDescription: "40"
        )
        #expect(read == restated)
        #expect(read != moved)
    }

    /// The tolerance above is between two spellings of one target, never
    /// between two targets: a different accessory, characteristic, gang or
    /// value still diffs as a change.
    @Test func keysStillSeparateDifferentTargets() throws {
        var home = try #require(Self.chillGraph().homes.first)
        // A two-gang accessory: identical service names, distinct Label Index.
        let twoGang = HomeGraph.Accessory(
            id: "acc-hue", name: "Hue dimmer",
            reachable: true, bridged: false, category: "com.apple.hap.lightbulb",
            services: [
                Self.brightnessService(id: "svc-hue-1", name: "Hue dimmer", serviceIndex: 1),
                Self.brightnessService(id: "svc-hue-2", name: "Hue dimmer", serviceIndex: 2),
            ]
        )
        home.rooms.append(HomeGraph.Room(
            id: "room-hall", name: "Hall", accessories: [twoGang]
        ))

        func key(
            accessory: String, service: String? = nil, index: Int? = nil,
            characteristic: String
        ) -> SceneActionKey {
            SceneActionKey(
                spec: SceneActionSpec(
                    accessoryId: accessory, service: service, serviceIndex: index,
                    characteristic: characteristic, value: .int(30)
                ),
                resolvingIn: home
            )
        }

        let gangOne = key(accessory: "acc-hue", index: 1, characteristic: Self.brightnessType)
        let gangTwo = key(accessory: "acc-hue", index: 2, characteristic: Self.brightnessType)
        #expect(gangOne != gangTwo)

        let tableLamp = key(accessory: "acc-table-lamp", characteristic: Self.brightnessType)
        let chandelier = key(accessory: "acc-chandelier", characteristic: Self.brightnessType)
        #expect(tableLamp != chandelier)

        let brightness = key(accessory: "acc-table-lamp", characteristic: Self.brightnessType)
        let power = key(accessory: "acc-table-lamp", characteristic: Self.powerStateType)
        #expect(brightness != power)
    }

    // MARK: - Real additions and removals still read as themselves

    @Test func realRemovalAndAdditionStillRenderAsSuch() throws {
        let graph = Self.chillGraph()
        let scene = try chillScene(graph)
        // Drop the Kitchen action, add one on the Porch Light: nothing about
        // either is a value edit.
        var specs = scene.actions
            .filter { $0.accessoryId != "acc-kitchen" }
            .map { Self.restated($0) }
        specs.append(SceneActionSpec(
            accessoryId: "acc-porch", service: "Porch Light",
            characteristic: "Brightness", value: .int(100)
        ))

        let plan = try ProposalPlanner.plan(
            .setSceneActions(sceneId: scene.id, actions: specs), graph: graph
        )

        #expect(plan.card.contains { $0.kind == .remove && $0.text.contains("remove action Kitchen") })
        #expect(plan.card.contains { $0.kind == .add && $0.text.contains("add action Porch Light") })
        #expect(plan.card.contains { $0.text == "4 existing actions unchanged." })
        #expect(plan.summary == "Update scene “Chill”: 1 action added, 1 action removed, 4 actions unchanged")
        #expect(plan.entries.map(\.op) == [.removeMembers, .addMembers])
    }

    @Test func unchangedSceneActionsThrowNoChange() throws {
        let graph = Self.chillGraph()
        let scene = try chillScene(graph)
        let specs = scene.actions.map { Self.restated($0) }
        do {
            _ = try ProposalPlanner.plan(
                .setSceneActions(sceneId: scene.id, actions: specs), graph: graph
            )
            Issue.record("expected a noChange refusal for an exact restatement")
        } catch let error as ProposalPlanner.PlannerError {
            guard case .noChange = error else {
                Issue.record("expected noChange, got \(error)")
                return
            }
        }
    }

    // MARK: - The membership planners state the net effect too

    @Test func zoneMembershipStatesTheNetEffect() throws {
        let graph = Self.chillGraph()
        let plan = try ProposalPlanner.plan(
            .setZoneRooms(zoneId: "zone-downstairs", roomIds: ["room-living", "room-outdoor"]),
            graph: graph
        )
        #expect(plan.summary == "Update zone “Downstairs”: 1 room added, 1 room removed, 1 room unchanged")
        #expect(plan.card.contains { $0.kind == .add && $0.text.contains("add room “Outdoor”") })
        #expect(plan.card.contains { $0.kind == .remove && $0.text.contains("remove room “Bedroom”") })
        #expect(plan.card.contains { $0.text == "1 existing room unchanged." })
    }

    @Test func zoneAdditionNamesTheStayingRooms() throws {
        let graph = Self.chillGraph()
        let plan = try ProposalPlanner.plan(
            .setZoneRooms(
                zoneId: "zone-downstairs",
                roomIds: ["room-living", "room-bedroom", "room-outdoor"]
            ),
            graph: graph
        )
        #expect(plan.summary == "Add room “Outdoor” to zone “Downstairs”")
        #expect(plan.card.contains { $0.text == "2 existing rooms unchanged." })
    }

    @Test func serviceGroupMembershipStatesTheNetEffect() throws {
        let graph = Self.chillGraph()
        let plan = try ProposalPlanner.plan(
            .setServiceGroupMembers(
                groupId: "group-lights",
                serviceIds: ["svc-acc-table-lamp", "svc-acc-chandelier"]
            ),
            graph: graph
        )
        #expect(plan.summary == "Update service group “Lights”: 1 member added, 1 member unchanged")
        #expect(plan.card.contains { $0.kind == .add && $0.text.contains("add service “Dining Room Chandelier”") })
        #expect(plan.card.contains { $0.text == "1 existing member unchanged." })
        #expect(!plan.card.contains { $0.kind == .remove })
    }

    @Test func triggerThresholdEditIsOneChange() throws {
        let plan = try ProposalPlanner.plan(
            .updateEventTrigger(
                triggerId: "trigger-evening",
                events: [
                    .characteristic(
                        accessoryId: "acc-table-lamp", characteristic: Self.brightnessType,
                        value: .int(40), op: nil
                    ),
                    .characteristic(
                        accessoryId: "acc-chandelier", characteristic: Self.brightnessType,
                        value: .int(30), op: nil
                    ),
                ],
                endEvents: nil, recurrences: nil, executeOnce: nil, sceneId: nil
            ),
            graph: Self.chillGraph()
        )
        #expect(plan.summary == "Update event trigger “Evening”: 1 event changed, 1 event unchanged")
        #expect(plan.card.contains {
            $0.kind == .plain && $0.text == "“Evening” · Living Room Table Lamp: Brightness 30 → 40"
        })
        #expect(plan.card.contains { $0.text == "1 existing event unchanged." })
        #expect(!plan.card.contains { $0.kind == .remove })
        #expect(!plan.card.contains { $0.kind == .add })
    }

    // MARK: - The approval, the read-back, and the undo still hold

    /// The plan, the read-back evidence and the undo all key scene actions
    /// through one rule. This walks the whole loop: stage the net change,
    /// approve it, confirm the read-back verified, undo it, and find the home
    /// as it was.
    @Test func netChangeEditVerifiesAndUndoes() async throws {
        let fake = FakeHomeKitService(graph: Self.chillGraph())
        let store = ProposalStore(homeKit: fake)
        let read = try await fake.snapshot()
        let scene = try chillScene(read)

        var specs = scene.actions.map { Self.restated($0) }
        let lampIndex = try #require(specs.firstIndex { $0.accessoryId == "acc-table-lamp" })
        specs[lampIndex] = Self.restated(scene.actions[lampIndex], value: 40)

        let plan = try ProposalPlanner.plan(
            .setSceneActions(sceneId: scene.id, actions: specs), graph: read
        )
        let staged = await store.stage(plan: plan)
        #expect(staged.state == .staged)

        let executed = try await store.approve(id: staged.id)
        #expect(executed.state == .executed)
        // Hoisted out of `#expect`: the macro's rewrite of a rethrows call
        // with a closure argument does not compile under Swift 6.
        let everyRowConfirmed = executed.evidence.allSatisfy { $0.confirmed }
        #expect(everyRowConfirmed)
        #expect(executed.isCleanlyApplied)

        // The home moved one value and kept the other four rows.
        let after = try await fake.snapshot()
        let afterScene = try chillScene(after)
        #expect(afterScene.actions.count == 5)
        let moved = try #require(afterScene.actions.first { $0.accessoryId == "acc-table-lamp" })
        #expect(moved.valueDescription == "40")
        #expect(afterScene.actions.filter { $0.valueDescription == "30" }.count == 4)

        let revert = try await store.undo(proposalId: executed.id)
        #expect(revert.state == .executed)
        #expect(revert.revertsProposalId == executed.id)

        let restored = try await fake.snapshot()
        let restoredScene = try chillScene(restored)
        #expect(restoredScene.actions.count == 5)
        let everyRowBackTo30 = restoredScene.actions.allSatisfy { $0.valueDescription == "30" }
        #expect(everyRowBackTo30)
    }
}
