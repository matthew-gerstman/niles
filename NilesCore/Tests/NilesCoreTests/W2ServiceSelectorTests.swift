import Foundation
import Testing
@testable import NilesCore

/// The W2 selector convention and `rename_service` tool (spec art_nM0AhJg8):
/// an ambiguous selector fails listing every candidate, a selector resolves
/// to exactly that service, scene actions round-trip without collapsing
/// gangs, and a staged rename shows old → new with a swap-undo. All over
/// `FakeHomeKitService` — no HomeKit.
@Suite struct W2ServiceSelectorTests {

    // MARK: - Fixtures

    /// A 3-gang accessory: three identically-named switch services with
    /// Label Index 1, 2, 3 — the shape the Syracuse Hue dimmer shows in
    /// live data (twelve services, one name). The acceptance fixture.
    private static func gangSwitch(id: String = "acc-gang", name: String = "Hallway Switch") -> HomeGraph.Accessory {
        func gang(_ index: Int) -> HomeGraph.AccessoryService {
            HomeGraph.AccessoryService(
                id: "svc-gang-\(index)",
                name: name,
                serviceType: "00000089-0000-1000-8000-0026BB765291",
                serviceIndex: index,
                characteristics: [
                    HomeGraph.CharacteristicRef(id: "ch-\(index)-on", type: "On", name: "On"),
                ]
            )
        }
        return HomeGraph.Accessory(
            id: id, name: name, services: [gang(1), gang(2), gang(3)]
        )
    }

    private static var graph: HomeGraph {
        var home = HomeGraph.Home(id: "home-1", name: "Townhouse")
        home.rooms.append(HomeGraph.Room(id: "room-1", name: "Hallway", accessories: [gangSwitch()]))
        return HomeGraph(homes: [home])
    }

    private func makeCore() -> (fake: FakeHomeKitService, store: ProposalStore, core: CRUDCore) {
        let fake = FakeHomeKitService(graph: Self.graph)
        let store = ProposalStore(homeKit: fake)
        return (fake, store, CRUDCore(store: store))
    }

    private func sceneRow(_ core: CRUDCore, _ id: String) async throws -> HomeGraph.Scene {
        let row = try await core.get(.scene, id: id)
        guard case .scene(let scene) = row else {
            fatalError("expected a scene row")
        }
        return scene
    }

    /// A create returns the staged proposal, not the resource; the real
    /// id exists after approval and is resolved by name, exactly how the
    /// contract tests do it.
    private func sceneNamed(_ core: CRUDCore, _ name: String) async throws -> HomeGraph.Scene {
        let rows = try await core.list(.scene, filter: nil)
        guard let row = rows.first(where: { $0.name == name }) else {
            fatalError("expected a scene named \(name)")
        }
        return try await sceneRow(core, row.id)
    }

    /// Stage through the store — the exact path the CLI tool takes
    /// (parse → plan → stage), so refusals and cards are the real ones.
    private func stage(
        _ fake: FakeHomeKitService, tool: String, arguments: [String: ToolArgument]
    ) async throws -> Proposal {
        let store = ProposalStore(homeKit: fake)
        return try await store.stage(tool: tool, arguments: arguments)
    }

    @Test func identicalUnindexedChannelsStayDistinctAcrossReview() throws {
        var graph = Self.graph
        var device = Self.gangSwitch()
        for index in device.services.indices {
            device.services[index].serviceIndex = nil
            device.services[index].characteristics[0].type = "00000025-0000-1000-8000-0026BB765291"
            device.services[index].characteristics[0].name = "Power State"
        }
        graph.homes[0].rooms[0].accessories = [device]
        let home = graph.homes[0]
        var labels = Set<String>()
        for service in device.services {
            let label = device.reviewLabel(serviceID: service.id)
            labels.insert(label)
            let direct = try ProposalPlanner.writeCharacteristic(
                accessoryId: device.id, service: service.id, serviceIndex: nil,
                characteristic: "On", value: .bool(true), graph: graph)
            let scene = try ProposalPlanner.createScene(
                homeId: home.id, name: "Reading", actions: [
                    .init(accessoryId: device.id, service: service.id, characteristic: "On", value: .bool(true))
                ], graph: graph)
            let trigger = try ProposalPlanner.createEventTrigger(
                homeId: home.id, name: "Arrive", events: [
                    .characteristic(accessoryId: device.id, characteristic: "On",
                                    value: .bool(true), op: nil, service: service.id)
                ], endEvents: [], executeOnce: false, sceneId: nil, graph: graph)
            for plan in [direct, scene, trigger] {
                #expect(plan.card.contains { $0.text.contains(label) })
            }
        }
        #expect(labels.count == 3)
        #expect(throws: ProposalPlanner.PlannerError.self) {
            try ProposalPlanner.validatedEvents([
                .characteristic(accessoryId: "acc-gang", characteristic: "On", value: nil, op: nil)
            ], home: home)
        }
    }

    @Test func indexBindsToServiceIDAndReadOnlySourcesRemainObservable() throws {
        var home = Self.graph.homes[0]
        home.rooms[0].accessories[0].services[1].characteristics[0].writable = false
        let events = try ProposalPlanner.validatedEvents([
            .characteristic(accessoryId: "acc-gang", characteristic: "On", value: nil, op: nil, serviceIndex: 2)
        ], home: home)
        #expect(events == [.characteristic(accessoryId: "acc-gang", characteristic: "On",
                                           value: nil, op: nil, service: "svc-gang-2")])
        let action = SceneActionSpec(accessoryId: "acc-gang", service: nil, serviceIndex: 2,
                                     characteristic: "On", value: .bool(true))
        #expect(throws: ProposalPlanner.PlannerError.self) {
            try ProposalPlanner.validatedActions([action], home: home)
        }
    }

    // MARK: - Selector resolution (the pure rule)

    @Test func selectorResolvesExactGangByIndex() {
        let candidates = ServiceSelectorRule.candidates(from: Self.gangSwitch())
        let selection = ServiceSelectorRule.select(
            service: nil, serviceIndex: 2, characteristic: "On", in: candidates
        )
        guard case .resolved(let resolved, let ambiguity) = selection else {
            Issue.record("expected a clean resolution, got \(selection)")
            return
        }
        #expect(resolved.id == "svc-gang-2")
        #expect(resolved.serviceIndex == 2)
        #expect(ambiguity == nil)
    }

    @Test func ambiguousSelectorFailsListingEveryCandidate() {
        // The acceptance refusal: three services share a name; selecting
        // by that name lists every candidate, never picks one.
        let candidates = ServiceSelectorRule.candidates(from: Self.gangSwitch())
        let selection = ServiceSelectorRule.select(
            service: "Hallway Switch", serviceIndex: nil, characteristic: "On", in: candidates
        )
        guard case .ambiguous(let listed) = selection else {
            Issue.record("expected an ambiguity refusal, got \(selection)")
            return
        }
        #expect(listed.map(\.id) == ["svc-gang-1", "svc-gang-2", "svc-gang-3"])
    }

    @Test func selectorlessAmbiguityRejectsAndNamesEveryCandidate() {
        let candidates = ServiceSelectorRule.candidates(from: Self.gangSwitch())
        let selection = ServiceSelectorRule.select(
            service: nil, serviceIndex: nil, characteristic: "On", in: candidates
        )
        guard case .ambiguous(let choices) = selection else {
            Issue.record("expected an ambiguity refusal, got \(selection)")
            return
        }
        #expect(choices.count == 3)
    }

    @Test func unknownIndexRefusesNamingAvailableIndices() {
        let candidates = ServiceSelectorRule.candidates(from: Self.gangSwitch())
        let selection = ServiceSelectorRule.select(
            service: nil, serviceIndex: 9, characteristic: "On", in: candidates
        )
        guard case .missing(let message) = selection else {
            Issue.record("expected a miss, got \(selection)")
            return
        }
        #expect(message.contains("1, 2, 3"))
    }

    // MARK: - rename_service staging, execution, and swap-undo

    @Test func renameServiceByIndexStagesExecutesAndUndoes() async throws {
        let fake = FakeHomeKitService(graph: Self.graph)
        let store = ProposalStore(homeKit: fake)
        let core = CRUDCore(store: store)
        let before = try await fake.snapshot()

        // Stage: rename_service targets gang 2 by index.
        let staged = try await store.stage(
            tool: "rename_service",
            arguments: [
                "accessoryId": .string("acc-gang"),
                "serviceIndex": .int(2),
                "name": .string("Entry Button"),
            ]
        )
        #expect(staged.state == .staged)
        // Nothing applied.
        #expect(try await fake.snapshot() == before)
        // The card shows old → new for the right gang.
        #expect(staged.summary.contains("service_index 2"))
        #expect(staged.summary.contains("Entry Button"))

        // Approve: gang 2's name changes; gangs 1 and 3 untouched.
        #expect(try await store.approve(id: staged.id).state == .executed)
        var graph = try await fake.snapshot()
        let accessory = graph.homes[0].rooms[0].accessories[0]
        #expect(accessory.services.first { $0.id == "svc-gang-2" }?.name == "Entry Button")
        #expect(accessory.services.first { $0.id == "svc-gang-1" }?.name == "Hallway Switch")
        #expect(accessory.services.first { $0.id == "svc-gang-3" }?.name == "Hallway Switch")

        // Swap-undo: the revert renames the same service back.
        let revert = try await core.create(.undo, .undo(proposalId: staged.id))
        #expect(revert.state == .staged)
        #expect(try await store.approve(id: revert.id).state == .executed)
        graph = try await fake.snapshot()
        #expect(
            graph.homes[0].rooms[0].accessories[0].services
                .first { $0.id == "svc-gang-2" }?.name == "Hallway Switch"
        )
    }

    @Test func renameServiceEvidenceNamesTheGang() async throws {
        let fake = FakeHomeKitService(graph: Self.graph)
        let store = ProposalStore(homeKit: fake)

        let staged = try await store.stage(
            tool: "rename_service",
            arguments: [
                "accessoryId": .string("acc-gang"),
                "serviceIndex": .int(3),
                "name": .string("Porch Button"),
            ]
        )
        #expect(try await store.approve(id: staged.id).state == .executed)

        let proposal = try await store.proposal(id: staged.id)
        #expect(proposal.evidence.count == 1)
        #expect(proposal.evidence.first?.confirmed == true)
        #expect(proposal.evidence.first?.observed.contains("service_index 3") == true)
    }

    @Test func renameServiceByAmbiguousNameRefusesListingCandidates() async throws {
        let fake = FakeHomeKitService(graph: Self.graph)
        do {
            _ = try await stage(
                fake,
                tool: "rename_service",
                arguments: [
                    "accessoryId": .string("acc-gang"),
                    "service": .string("Hallway Switch"),
                    "name": .string("Entry Button"),
                ]
            )
            Issue.record("expected an ambiguity refusal")
        } catch let error as ProposalPlanner.PlannerError {
            #expect(error.message.contains("3 services"))
            #expect(error.message.contains("service_index"))
        }
    }

    @Test func renameServiceWithBothSelectorsIsRefusedAtParse() async throws {
        let fake = FakeHomeKitService(graph: Self.graph)
        do {
            _ = try await stage(
                fake,
                tool: "rename_service",
                arguments: [
                    "accessoryId": .string("acc-gang"),
                    "service": .string("svc-gang-1"),
                    "serviceIndex": .int(1),
                    "name": .string("Entry Button"),
                ]
            )
            Issue.record("expected a parse refusal")
        } catch let error as ProposalStoreError {
            guard case .invalidArguments(let detail) = error else {
                Issue.record("expected invalidArguments, got \(error)")
                return
            }
            #expect(detail.contains("never both"))
        }
    }

    @Test func renameServiceWithUnknownIndexRefusesNamingIndices() async throws {
        let fake = FakeHomeKitService(graph: Self.graph)
        do {
            _ = try await stage(
                fake,
                tool: "rename_service",
                arguments: [
                    "accessoryId": .string("acc-gang"),
                    "serviceIndex": .int(9),
                    "name": .string("Entry Button"),
                ]
            )
            Issue.record("expected a miss refusal")
        } catch let error as ProposalPlanner.PlannerError {
            #expect(error.message.contains("service_index 9"))
        }
    }

    // MARK: - Scene round-trips preserve gangs

    @Test func sceneActionRoundTripPreservesGangsOnThreeGangAccessory() async throws {
        let fake = FakeHomeKitService(graph: Self.graph)
        let store = ProposalStore(homeKit: fake)
        let core = CRUDCore(store: store)

        // A scene with actions on gang 1 and gang 3, staged by index.
        let created = try await core.create(
            .scene,
            .newScene(
                homeId: "home-1", name: "Hallway Night",
                actions: [
                    SceneActionSpec(
                        accessoryId: "acc-gang", service: nil, serviceIndex: 1,
                        characteristic: "On", value: .bool(true)
                    ),
                    SceneActionSpec(
                        accessoryId: "acc-gang", service: nil, serviceIndex: 3,
                        characteristic: "On", value: .bool(false)
                    ),
                ]
            )
        )
        #expect(try await store.approve(id: created.id).state == .executed)

        // Read back: every action row carries its selector — the gangs do
        // not collapse (the acceptance criterion).
        let scene = try await sceneNamed(core, "Hallway Night")
        #expect(scene.actions.count == 2)
        let byIndex = Dictionary(uniqueKeysWithValues: scene.actions.compactMap { action in
            action.serviceIndex.map { ($0, action) }
        })
        #expect(byIndex[1]?.serviceId == "svc-gang-1")
        #expect(byIndex[1]?.valueDescription == "1")
        #expect(byIndex[3]?.serviceId == "svc-gang-3")
        #expect(byIndex[3]?.valueDescription == "0")

        // Declarative restate of exactly what read back: a no-op diff
        // (canonical identity matches by resolved service id), not a
        // remove-plus-add that would move the write between gangs.
        do {
            _ = try await core.update(
                .scene, id: scene.id,
                .sceneActions([
                    SceneActionSpec(
                        accessoryId: "acc-gang", service: nil, serviceIndex: 1,
                        characteristic: "On", value: .bool(true)
                    ),
                    SceneActionSpec(
                        accessoryId: "acc-gang", service: nil, serviceIndex: 3,
                        characteristic: "On", value: .bool(false)
                    ),
                ])
            )
            Issue.record("expected a noChange refusal — the restate is a no-op")
        } catch let error as ProposalPlanner.PlannerError {
            guard case .noChange = error else {
                Issue.record("expected noChange, got \(error)")
                return
            }
        }
    }

    @Test func ambiguousSceneActionRefusesListingCandidates() async throws {
        let fake = FakeHomeKitService(graph: Self.graph)
        // A named selector matching all three gangs refuses with the list.
        do {
            _ = try await stage(
                fake,
                tool: "create_scene",
                arguments: [
                    "homeId": .string("home-1"),
                    "name": .string("Ambiguous"),
                    "actions": .array([.object([
                        "accessoryId": .string("acc-gang"),
                        "service": .string("Hallway Switch"),
                        "characteristic": .string("On"),
                        "value": .bool(true),
                    ])]),
                ]
            )
            Issue.record("expected an ambiguity refusal")
        } catch let error as ProposalPlanner.PlannerError {
            guard case .validationFailed(let messages) = error else {
                Issue.record("expected validationFailed, got \(error)")
                return
            }
            let joined = messages.joined(separator: " ")
            #expect(joined.contains("Hallway Switch"))  // every candidate named
            #expect(joined.contains("service_index"))
            #expect(joined.contains("Candidates"))
        }
    }

    @Test func selectorlessAmbiguousSceneActionIsNotStaged() async throws {
        let fake = FakeHomeKitService(graph: Self.graph)
        let store = ProposalStore(homeKit: fake)
        let core = CRUDCore(store: store)
        do {
            _ = try await core.create(.scene, .newScene(homeId: "home-1", name: "Ambiguous", actions: [
                SceneActionSpec(accessoryId: "acc-gang", service: nil, characteristic: "On", value: .bool(true))
            ]))
            Issue.record("An ambiguous scene must not stage")
        } catch ProposalPlanner.PlannerError.validationFailed(let messages) {
            #expect(messages.contains { $0.contains("matches 3 services") })
        }
        #expect(await store.allProposals().isEmpty)
    }

    @Test func ambiguousIndexOnSceneActionRefusesListingCandidates() async throws {
        let fake = FakeHomeKitService(graph: Self.graph)
        // Duplicate indices on the fixture would be a broken accessory, so
        // this checks the unknown-index refusal path instead: an index no
        // service carries names what IS available.
        do {
            _ = try await stage(
                fake,
                tool: "create_scene",
                arguments: [
                    "homeId": .string("home-1"),
                    "name": .string("Wrong Gang"),
                    "actions": .array([.object([
                        "accessoryId": .string("acc-gang"),
                        "serviceIndex": .int(9),
                        "characteristic": .string("On"),
                        "value": .bool(true),
                    ])]),
                ]
            )
            Issue.record("expected an unknown-index refusal")
        } catch let error as ProposalPlanner.PlannerError {
            guard case .validationFailed(let messages) = error else {
                Issue.record("expected validationFailed, got \(error)")
                return
            }
            let joined = messages.joined(separator: " ")
            #expect(joined.contains("service_index 9"))
            #expect(joined.contains("1, 2, 3"))
        }
    }
}
