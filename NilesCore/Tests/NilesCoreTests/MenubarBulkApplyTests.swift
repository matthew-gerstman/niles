import Foundation
import Testing
@testable import NilesCore

@Suite struct MenubarBulkApplyTests {

    // MARK: - Fixtures

    /// One home, one room with one light, one scene, one zone — enough
    /// for three independent staged writes per bulk run.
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
        return HomeGraph(homes: [
            HomeGraph.Home(
                id: "home-1",
                name: "Townhouse",
                rooms: [HomeGraph.Room(id: "room-1", name: "Office", accessories: [lamp])],
                zones: [HomeGraph.Zone(id: "zone-1", name: "Upstairs", roomIds: ["room-1"])],
                scenes: [HomeGraph.Scene(id: "scene-1", name: "Goodnight", actions: [])]
            )
        ])
    }

    private func makeStore() -> (fake: FakeHomeKitService, store: ProposalStore, core: CRUDCore) {
        let fake = FakeHomeKitService(graph: Self.seededGraph)
        let store = ProposalStore(homeKit: fake)
        return (fake, store, CRUDCore(store: store))
    }

    /// Stages three independent writes — rename room, rename scene, create
    /// zone — each its own proposal, all staged (never applied).
    private func stageThree(
        _ core: CRUDCore
    ) async throws -> (room: Proposal, scene: Proposal, zone: Proposal) {
        let room = try await core.update(.room, id: "room-1", .name("Studio"))
        let scene = try await core.update(.scene, id: "scene-1", .name("Wind Down"))
        let zone = try await core.create(.zone, .newZone(homeId: "home-1", name: "Attic"))
        #expect(room.state == .staged)
        #expect(scene.state == .staged)
        #expect(zone.state == .staged)
        return (room, scene, zone)
    }

    // MARK: - Approve All: sequential apply with evidence

    @Test func approveAllRunsSequentiallyWithReadBackEvidence() async throws {
        let (fake, store, core) = makeStore()
        let staged = try await stageThree(core)

        let results = try await store.approveAll()

        // Every step ran to its own terminal state, in staged order.
        #expect(results.map { $0.state } == [.executed, .executed, .executed])
        #expect(results.map { $0.id } == [staged.room.id, staged.scene.id, staged.zone.id])
        // Read-back evidence per step: captured and confirmed.
        for proposal in results {
            #expect(!proposal.evidence.isEmpty)
            #expect(proposal.evidence.allSatisfy { $0.confirmed })
            #expect(WriteVerification.of(proposal) == .verified)
        }
        // And the home actually shows all three changes.
        let graph = try await fake.snapshot()
        #expect(graph.homes.first?.rooms.first?.name == "Studio")
        #expect(graph.homes.first?.scenes.first?.name == "Wind Down")
        #expect(graph.homes.first?.zones.contains { $0.name == "Attic" } == true)
    }

    // MARK: - Partial failure: named, applied steps restoreable

    @Test func partialFailureNamesTheFailedStep() async throws {
        let (fake, store, core) = makeStore()
        let staged = try await stageThree(core)
        // The first proposal's operation fails inside HomeKit.
        await fake.failNextPerforms(
            1, with: .objectMissing("Room vanished mid-approval.")
        )

        let results = try await store.approveAll()

        let outcome = MenubarBulkOutcome(bulkResults: results)
        #expect(outcome.isPartialFailure)
        #expect(outcome.failed.count == 1)
        #expect(outcome.failed.first?.proposalId == staged.room.id)
        #expect(outcome.failed.first?.title == staged.room.title)
        #expect(outcome.failed.first?.errorMessage.contains("Room vanished") == true)
        // The run got as far as two verified steps.
        #expect(outcome.applied.count == 2)
        #expect(outcome.verifiedCount == 2)
        #expect(outcome.appliedIds == [staged.scene.id, staged.zone.id])
        // The other two proposals still ran to executed with evidence.
        #expect(results.dropFirst().allSatisfy { $0.state == .executed })
        let graph = try await fake.snapshot()
        #expect(graph.homes.first?.scenes.first?.name == "Wind Down")
    }

    @Test func partialFailureLeavesAppliedStepsUndoableAndFailedStepNot() async throws {
        let (fake, store, core) = makeStore()
        _ = try await stageThree(core)
        await fake.failNextPerforms(
            1, with: .objectMissing("Room vanished mid-approval.")
        )
        let results = try await store.approveAll()
        let executed = results.first { $0.state == .executed }
        let failed = results.first { $0.state == .failed }
        #expect(executed != nil)
        #expect(failed != nil)

        // Restoring an applied step: the paired revert stages like any
        // proposal — the popover's Undo-all is this, per step.
        let revert = try await store.stageUndo(proposalId: executed!.id)
        #expect(revert.state == .staged)
        #expect(revert.revertsProposalId == executed!.id)
        // Approving the revert restores the scene name.
        let undone = try await store.approve(id: revert.id)
        #expect(undone.state == .executed)
        let graph = try await fake.snapshot()
        #expect(graph.homes.first?.scenes.first?.name == "Goodnight")

        // A failed proposal applied an unknown prefix at most — no honest
        // revert exists, and the store refuses with notRevertable.
        await #expect(throws: ProposalStoreError.self) {
            _ = try await store.stageUndo(proposalId: failed!.id)
        }
    }

    // MARK: - Deny All: nothing ever executes

    @Test func denyAllDeniesEverythingWithoutExecuting() async throws {
        let (fake, store, core) = makeStore()
        let staged = try await stageThree(core)
        let before = try await fake.snapshot()

        let denied = try await store.denyAll()

        #expect(denied.map { $0.id } == [staged.room.id, staged.scene.id, staged.zone.id])
        #expect(denied.allSatisfy { $0.state == .denied })
        // Denial never touches the home.
        #expect(try await fake.snapshot() == before)
    }

    // MARK: - The popover's three decision-bearing states

    @Test func queueStateIsEmptyWhenNothingStaged() {
        #expect(
            MenubarQueueState.of(stagedCount: 0, destructiveCount: 0, lastBulkOutcome: nil)
                == .empty
        )
    }

    @Test func queueStateIsQueuedWithCounts() {
        #expect(
            MenubarQueueState.of(stagedCount: 3, destructiveCount: 1, lastBulkOutcome: nil)
                == .queued(stagedCount: 3, destructiveCount: 1)
        )
    }

    @Test func partialFailureOutranksTheQueuedDisplay() async throws {
        let (fake, store, core) = makeStore()
        _ = try await stageThree(core)
        await fake.failNextPerforms(
            1, with: .objectMissing("Room vanished mid-approval.")
        )
        // The last bulk run partially failed…
        let outcome = MenubarBulkOutcome(
            bulkResults: try await store.approveAll()
        )
        #expect(outcome.isPartialFailure)

        // …and even with new staged proposals behind it, the popover
        // shows the failure — the thing the human must see — not the
        // queue.
        let state = MenubarQueueState.of(
            stagedCount: 2, destructiveCount: 0, lastBulkOutcome: outcome
        )
        guard case .partialFailure(let failed, let verifiedCount) = state else {
            Issue.record("Expected partialFailure, got \(state)")
            return
        }
        #expect(failed.count == 1)
        #expect(verifiedCount == 2)
    }

    @Test func emptyBulkOutcomeIsNeverAPartialFailure() {
        let outcome = MenubarBulkOutcome(bulkResults: [])
        #expect(!outcome.isPartialFailure)
        #expect(outcome.applied.isEmpty)
        #expect(outcome.failed.isEmpty)
        #expect(
            MenubarQueueState.of(stagedCount: 0, destructiveCount: 0, lastBulkOutcome: outcome)
                == .empty
        )
    }
}
