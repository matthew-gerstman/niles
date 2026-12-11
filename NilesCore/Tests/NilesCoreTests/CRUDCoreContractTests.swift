import Foundation
import Testing
@testable import NilesCore

/// The CRUD core contract (spec art_nM0AhJg8): every implemented resource
/// kind round-trips through `FakeHomeKitService` — create (where HomeKit
/// allows creation), read back through list/get, update, delete — and every
/// write verb is proven to STAGE, not apply: no HomeKit mutation occurs
/// until the proposal is approved. Refusals (unsupported verbs,
/// unimplemented kinds, patch mismatches) belong to the core, so they are
/// tested here too, not in the wrappers.
@Suite struct CRUDCoreContractTests {

    // MARK: - Fixtures

    /// One home, one room with one light (service svc-1, characteristic On),
    /// one zone, one scene with a single action. Every round-trip starts
    /// here; the fake mutates its own copy.
    private static var seededGraph: HomeGraph {
        let lamp = HomeGraph.Accessory(
            id: "acc-1",
            name: "Desk Lamp",
            supportsIdentify: true,
            services: [
                HomeGraph.AccessoryService(
                    id: "svc-1",
                    name: "Lightbulb",
                    serviceType: "00000043-0000-1000-8000-0026BB765291",
                    characteristics: [
                        HomeGraph.CharacteristicRef(id: "ch-1", type: "On", name: "On")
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
        return HomeGraph(homes: [
            HomeGraph.Home(
                id: "home-1",
                name: "Townhouse",
                rooms: [HomeGraph.Room(id: "room-1", name: "Office", accessories: [lamp])],
                zones: [HomeGraph.Zone(id: "zone-1", name: "Upstairs", roomIds: ["room-1"])],
                scenes: [scene],
                serviceGroups: [
                    HomeGraph.ServiceGroup(
                        id: "group-1",
                        name: "Desk",
                        services: [
                            HomeGraph.ServiceRef(
                                id: "svc-1", name: "Lightbulb", serviceType: nil,
                                accessoryId: "acc-1", accessoryName: "Desk Lamp"
                            )
                        ]
                    )
                ]
            )
        ])
    }

    private func makeCore() -> (fake: FakeHomeKitService, store: ProposalStore, core: CRUDCore) {
        let fake = FakeHomeKitService(graph: Self.seededGraph)
        let store = ProposalStore(homeKit: fake)
        return (fake, store, CRUDCore(store: store))
    }

    private func graphOf(_ fake: FakeHomeKitService) async throws -> HomeGraph {
        try await fake.snapshot()
    }

    /// The contract's central assertion: staging left the home untouched.
    /// The baseline refreshes after every approval — staging asserts against
    /// the graph as it stood just before the stage, never an older one.
    private func expectUnchanged(_ fake: FakeHomeKitService, from before: HomeGraph) async throws {
        #expect(try await graphOf(fake) == before)
    }

    private func approve(_ store: ProposalStore, _ proposal: Proposal) async throws -> Proposal {
        try await store.approve(id: proposal.id)
    }

    /// The id of the row a creation just made, read back through the core
    /// by name — creations are matched by returned id in evidence, but
    /// reads go through the same list/get any caller uses.
    private func rowNamed(
        _ core: CRUDCore, _ kind: ResourceKind, _ name: String
    ) async throws -> ResourceRow? {
        try await core.list(kind, filter: nil).first { $0.name == name }
    }

    // MARK: - Per-resource round-trips

    @Test func roomRoundTripsThroughEveryVerb() async throws {
        let (fake, store, core) = makeCore()
        let before = try await graphOf(fake)

        // create — stages, applies nothing.
        let created = try await core.create(.room, .newRoom(homeId: "home-1", name: "Studio"))
        #expect(created.state == .staged)
        try await expectUnchanged(fake, from: before)

        // approve — applied, readable back through the core's own reads.
        #expect(try await approve(store, created).state == .executed)
        let studio = try await rowNamed(core, .room, "Studio")
        #expect(studio != nil)

        // update (rename) — stages, applies nothing.
        var baseline = try await graphOf(fake)
        let renamed = try await core.update(.room, id: studio!.id, .name("Den"))
        #expect(renamed.state == .staged)
        try await expectUnchanged(fake, from: baseline)

        #expect(try await approve(store, renamed).state == .executed)
        let den = try await core.get(.room, id: studio!.id)
        #expect(den.name == "Den")

        // delete — stages, applies nothing.
        baseline = try await graphOf(fake)
        let deleted = try await core.delete(.room, id: studio!.id)
        #expect(deleted.state == .staged)
        try await expectUnchanged(fake, from: baseline)

        #expect(try await approve(store, deleted).state == .executed)
        #expect(try await core.list(.room, filter: nil).contains { $0.id == studio!.id } == false)
    }

    @Test func zoneRoundTripsIncludingMembership() async throws {
        let (fake, store, core) = makeCore()
        let before = try await graphOf(fake)

        let created = try await core.create(.zone, .newZone(homeId: "home-1", name: "Downstairs"))
        #expect(created.state == .staged)
        try await expectUnchanged(fake, from: before)
        #expect(try await approve(store, created).state == .executed)

        let zone = try await rowNamed(core, .zone, "Downstairs")
        #expect(zone != nil)

        let baseline = try await graphOf(fake)
        let membership = try await core.update(.zone, id: zone!.id, .zoneRooms(["room-1"]))
        #expect(membership.state == .staged)
        try await expectUnchanged(fake, from: baseline)
        #expect(try await approve(store, membership).state == .executed)

        let read = try await core.get(.zone, id: zone!.id)
        guard case .zone(let readZone) = read else {
            Issue.record("expected a zone row")
            return
        }
        #expect(readZone.roomIds == ["room-1"])

        let deleted = try await core.delete(.zone, id: zone!.id)
        #expect(try await approve(store, deleted).state == .executed)
        #expect(try await core.list(.zone, filter: nil).count == 1)  // only the seeded Upstairs
    }

    @Test func sceneRoundTripsWithActions() async throws {
        let (fake, store, core) = makeCore()
        let before = try await graphOf(fake)

        let created = try await core.create(
            .scene,
            .newScene(
                homeId: "home-1",
                name: "Wake Up",
                actions: [
                    SceneActionSpec(accessoryId: "acc-1", service: nil, characteristic: "On", value: .bool(true))
                ]
            )
        )
        #expect(created.state == .staged)
        try await expectUnchanged(fake, from: before)
        #expect(try await approve(store, created).state == .executed)

        let scene = try await rowNamed(core, .scene, "Wake Up")
        #expect(scene != nil)

        // Declarative replacement of the action list.
        let baseline = try await graphOf(fake)
        let actions = try await core.update(
            .scene, id: scene!.id,
            .sceneActions([
                SceneActionSpec(accessoryId: "acc-1", service: nil, characteristic: "Brightness", value: .int(30))
            ])
        )
        #expect(actions.state == .staged)
        try await expectUnchanged(fake, from: baseline)
        #expect(try await approve(store, actions).state == .executed)

        let read = try await core.get(.scene, id: scene!.id)
        guard case .scene(let readScene) = read else {
            Issue.record("expected a scene row")
            return
        }
        #expect(readScene.actions.count == 1)
        #expect(readScene.actions.first?.characteristic == "Brightness")

        let deleted = try await core.delete(.scene, id: scene!.id)
        #expect(try await approve(store, deleted).state == .executed)
    }

    @Test func serviceGroupRoundTrips() async throws {
        let (fake, store, core) = makeCore()
        let before = try await graphOf(fake)

        let created = try await core.create(
            .serviceGroup, .newServiceGroup(homeId: "home-1", name: "Lamps", serviceIds: ["svc-1"])
        )
        #expect(created.state == .staged)
        try await expectUnchanged(fake, from: before)
        #expect(try await approve(store, created).state == .executed)

        let group = try await rowNamed(core, .serviceGroup, "Lamps")
        #expect(group != nil)

        let baseline = try await graphOf(fake)
        let renamed = try await core.update(.serviceGroup, id: group!.id, .name("Lights"))
        #expect(renamed.state == .staged)
        try await expectUnchanged(fake, from: baseline)
        #expect(try await approve(store, renamed).state == .executed)

        let emptied = try await core.update(.serviceGroup, id: group!.id, .serviceGroupMembers([]))
        #expect(try await approve(store, emptied).state == .executed)

        let deleted = try await core.delete(.serviceGroup, id: group!.id)
        #expect(try await approve(store, deleted).state == .executed)
    }

    @Test func triggerIsBornDisabledAndArmsOnlyThroughItsOwnProposal() async throws {
        let (fake, store, core) = makeCore()
        let before = try await graphOf(fake)

        // create — the create/arm firewall: the trigger stages and, once
        // approved, exists DISABLED. Arming is never part of creation.
        let created = try await core.create(
            .trigger,
            .newTimerTrigger(
                homeId: "home-1", name: "Porch Lights",
                fireDate: Date(timeIntervalSince1970: 1_800_000_000),
                recurrence: nil, sceneId: "scene-1"
            )
        )
        #expect(created.state == .staged)
        try await expectUnchanged(fake, from: before)
        #expect(try await approve(store, created).state == .executed)

        let trigger = try await rowNamed(core, .trigger, "Porch Lights")
        #expect(trigger != nil)
        guard case .trigger(let readTrigger)? = trigger else {
            Issue.record("expected a trigger row")
            return
        }
        #expect(readTrigger.isEnabled == false)

        // arm — its own proposal, staged and approved separately.
        let baseline = try await graphOf(fake)
        let armed = try await core.update(
            .trigger, id: readTrigger.id, .triggerState(enabled: true, fireDate: nil, recurrence: nil)
        )
        #expect(armed.state == .staged)
        try await expectUnchanged(fake, from: baseline)
        #expect(try await approve(store, armed).state == .executed)

        let armedRead = try await core.get(.trigger, id: readTrigger.id)
        guard case .trigger(let armedTrigger) = armedRead else {
            Issue.record("expected a trigger row")
            return
        }
        #expect(armedTrigger.isEnabled == true)

        let deleted = try await core.delete(.trigger, id: readTrigger.id)
        #expect(try await approve(store, deleted).state == .executed)
    }

    @Test func accessoryUpdatesAndDeletesWithoutCreate() async throws {
        let (fake, store, core) = makeCore()
        let before = try await graphOf(fake)

        let listed = try await core.list(.accessory, filter: nil)
        #expect(listed.map(\.id) == ["acc-1"])

        let renamed = try await core.update(.accessory, id: "acc-1", .name("Reading Lamp"))
        #expect(renamed.state == .staged)
        try await expectUnchanged(fake, from: before)
        #expect(try await approve(store, renamed).state == .executed)

        let read = try await core.get(.accessory, id: "acc-1")
        #expect(read.name == "Reading Lamp")

        let baseline = try await graphOf(fake)
        let removed = try await core.delete(.accessory, id: "acc-1")
        #expect(removed.state == .staged)
        try await expectUnchanged(fake, from: baseline)
        #expect(try await approve(store, removed).state == .executed)
        #expect(try await core.list(.accessory, filter: nil).isEmpty)
    }

    @Test func homeFilterNarrowsReads() async throws {
        let (_, _, core) = makeCore()
        // The seeded graph has one home; a filter naming it returns rows,
        // a filter naming an unknown home returns none.
        #expect(try await core.list(.room, filter: ResourceFilter(homeId: "home-1")).count == 1)
        #expect(try await core.list(.room, filter: ResourceFilter(homeId: "home-9")).isEmpty)
    }

    // MARK: - Action resources

    @Test func sceneExecutionIsAResourceThatStages() async throws {
        let (fake, store, core) = makeCore()
        let before = try await graphOf(fake)

        let execution = try await core.create(.sceneExecution, .sceneExecution(sceneId: "scene-1"))
        #expect(execution.state == .staged)
        // Nothing ran: lastExecutionDate is untouched until approval.
        try await expectUnchanged(fake, from: before)

        #expect(try await approve(store, execution).state == .executed)
        let read = try await core.get(.scene, id: "scene-1")
        guard case .scene(let ranScene) = read else {
            Issue.record("expected a scene row")
            return
        }
        #expect(ranScene.lastExecutionDate != nil)
    }

    @Test func undoIsAResourceStagedAndApprovedLikeAnyWrite() async throws {
        let (_, store, core) = makeCore()

        let created = try await core.create(.room, .newRoom(homeId: "home-1", name: "Studio"))
        #expect(try await approve(store, created).state == .executed)

        // create(.undo) STAGES the revert — the room is still there.
        let revert = try await core.create(.undo, .undo(proposalId: created.id))
        #expect(revert.state == .staged)
        #expect(revert.revertsProposalId == created.id)
        #expect(try await rowNamed(core, .room, "Studio") != nil)

        // The human approves the revert from the queue — no special path.
        #expect(try await approve(store, revert).state == .executed)
        #expect(try await rowNamed(core, .room, "Studio") == nil)

        // No undo of an undo: the spent plan refuses.
        await #expect(throws: ProposalStoreError.self) {
            try await core.create(.undo, .undo(proposalId: created.id))
        }
    }

    @Test func batchIsAResourceStagedAsOneProposal() async throws {
        let (fake, store, core) = makeCore()
        let before = try await graphOf(fake)

        let batch = try await core.create(
            .batch,
            .batch([
                BatchOperation(
                    tool: "create_room",
                    arguments: ["homeId": .string("home-1"), "name": .string("Guest")]
                ),
                BatchOperation(
                    tool: "rename_room",
                    arguments: ["roomId": .string("room-1"), "name": .string("Study")]
                ),
            ])
        )
        #expect(batch.state == .staged)
        try await expectUnchanged(fake, from: before)

        #expect(try await approve(store, batch).state == .executed)
        #expect(try await rowNamed(core, .room, "Guest") != nil)
        #expect(try await rowNamed(core, .room, "Study") != nil)
    }

    // MARK: - Refusals at the core boundary

    @Test func unsupportedVerbsAndKindsRefuse() async throws {
        let (_, _, core) = makeCore()

        // HomeKit creates no accessories.
        await #expect(throws: CRUDError.self) {
            try await core.create(.accessory, .newRoom(homeId: "home-1", name: "X"))
        }
        // Executions, reverts, and batches are not queryable objects.
        await #expect(throws: CRUDError.self) { try await core.list(.undo, filter: nil) }
        await #expect(throws: CRUDError.self) {
            try await core.delete(.sceneExecution, id: "scene-1", deleteLinkedTriggers: false)
        }
        // Declared but not yet implemented (W4/W5) — refused by name.
        await #expect(throws: CRUDError.self) {
            try await core.create(.webhook, .newRoom(homeId: "home-1", name: "X"))
        }
        await #expect(throws: CRUDError.self) { try await core.list(.deviceMap, filter: nil) }
    }

    @Test func patchMismatchesRefuse() async throws {
        let (_, _, core) = makeCore()

        // A room has no action list; a scene has no rooms.
        await #expect(throws: CRUDError.self) {
            try await core.update(.room, id: "room-1", .sceneActions([]))
        }
        await #expect(throws: CRUDError.self) {
            try await core.update(.scene, id: "scene-1", .zoneRooms([]))
        }
        // Triggers cannot be renamed — the refusal the unified verbs give,
        // surfaced here as a patch mismatch.
        await #expect(throws: CRUDError.self) {
            try await core.update(.trigger, id: "trigger-1", .name("New Name"))
        }
    }

    @Test func getNotFoundNamesTheKindAndId() async throws {
        let (_, _, core) = makeCore()
        do {
            _ = try await core.get(.room, id: "room-99")
            Issue.record("expected notFound")
        } catch let error as CRUDError {
            #expect(error == .notFound(kind: .room, id: "room-99"))
            #expect(error.message.contains("room"))
        }
    }

    @Test func undoCannotRideInABatch() async throws {
        let (_, store, core) = makeCore()
        let created = try await core.create(.room, .newRoom(homeId: "home-1", name: "Studio"))
        #expect(try await approve(store, created).state == .executed)

        // An undo's conflict check must run against the live home alone,
        // not inside a batch snapshot — refused at planning, nothing staged.
        do {
            _ = try await core.create(
                .batch,
                .batch([
                    BatchOperation(tool: "create", arguments: [
                        "kind": .string("undo"), "proposalId": .string(created.id),
                    ])
                ])
            )
            Issue.record("expected the undo firewall to refuse the batch member")
        } catch let error as ProposalStoreError {
            guard case .validationFailed(let messages) = error else {
                Issue.record("expected validationFailed, got \(error)")
                return
            }
            #expect(messages.first?.contains("Undo cannot ride in a batch") == true)
        }
        // And nothing was staged for it.
        #expect(await store.allProposals().contains { $0.state == .staged } == false)
    }
}
