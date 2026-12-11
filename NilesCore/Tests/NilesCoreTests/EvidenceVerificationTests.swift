import Foundation
import Testing
@testable import NilesCore

/// The W5 verification state machine over the evidence path (spec
/// art_nM0AhJg8, W5): a clean read-back verifies; a HomeKit error is
/// write_failed; a write HomeKit accepted whose confirming read never came
/// back in window is write_unconfirmed — never success, and it blocks the
/// applied badge (`isCleanlyApplied`) in every client rendering proposals.
/// A fresh read promotes unconfirmed → verified and nothing else.
@Suite struct EvidenceVerificationTests {

    // MARK: - Fixture

    private static var seededGraph: HomeGraph {
        let lamp = HomeGraph.Accessory(
            id: "acc-1",
            name: "Desk Lamp",
            services: [
                HomeGraph.AccessoryService(
                    id: "svc-1",
                    name: "Lightbulb",
                    serviceType: "00000043-0000-1000-8000-0026BB765291",
                    characteristics: [
                        HomeGraph.CharacteristicRef(id: "ch-1", type: "On", name: "On", valueDescription: "0"),
                        HomeGraph.CharacteristicRef(id: "ch-2", type: "Brightness", name: "Brightness", valueDescription: "100"),
                    ]
                )
            ]
        )
        return HomeGraph(homes: [
            HomeGraph.Home(
                id: "home-1",
                name: "Townhouse",
                rooms: [HomeGraph.Room(id: "room-1", name: "Office", accessories: [lamp])]
            )
        ])
    }

    /// A double whose writes apply immediately but whose reads serve a stale
    /// view until `catchUp()` — exactly the "HomeKit accepted the write but
    /// no confirming read came back in window" shape the unconfirmed state
    /// exists for (a sleeping accessory reports old values after accepting).
    /// Renames are metadata HomeKit reports immediately, so the double makes
    /// them visible at once; characteristic values lag until catch-up.
    private final class StaleReadService: HomeKitWriting, @unchecked Sendable {
        private let truth: FakeHomeKitService
        private let visible: FakeHomeKitService

        init(graph: HomeGraph) {
            truth = FakeHomeKitService(graph: graph)
            visible = FakeHomeKitService(graph: graph)
        }

        func snapshot() async throws -> HomeGraph {
            try await visible.snapshot()
        }

        func webhookConfigurations() async -> [WebhookConfiguration] {
            []
        }

        func perform(_ operation: HomeKitOperation) async throws -> String? {
            if case .renameRoom = operation {
                _ = try await visible.perform(operation)
            }
            return try await truth.perform(operation)
        }

        /// The accessory catches up: reads now show what the writes did.
        func catchUp() async {
            let applied = try? await truth.snapshot()
            if let applied {
                await visible.setGraph(applied)
            }
        }

        /// The room moves on again — visible only to a fresh read (the
        /// truth), never to the stale view.
        func renameTruthOnly(to newName: String) async throws {
            _ = try await truth.perform(.renameRoom(homeId: "home-1", roomId: "room-1", to: newName))
        }
    }

    // MARK: - verified

    @Test func cleanExecutionVerifiesAndAppliesCleanly() async throws {
        let fake = FakeHomeKitService(graph: Self.seededGraph)
        let store = ProposalStore(homeKit: fake)
        let core = CRUDCore(store: store)

        let staged = try await core.create(.room, .newRoom(homeId: "home-1", name: "Studio"))
        let executed = try await store.approve(id: staged.id)
        #expect(executed.state == .executed)
        #expect(executed.evidence.first?.verification == .verified)
        #expect(executed.evidence.first?.confirmed == true)
        #expect(executed.isCleanlyApplied)
    }

    // MARK: - write_unconfirmed

    @Test func acceptedWriteWithStaleReadIsUnconfirmedAndNeverCleanlyApplied() async throws {
        let service = StaleReadService(graph: Self.seededGraph)
        let store = ProposalStore(homeKit: service)

        let staged = try await store.stage(
            tool: "write_characteristic",
            arguments: [
                "accessoryId": .string("acc-1"),
                "characteristic": .string("Brightness"),
                "value": .int(30),
            ]
        )
        let executed = try await store.approve(id: staged.id)

        // HomeKit accepted the write (the operation ran) but the read-back
        // still shows the old value: write_unconfirmed, never success.
        #expect(executed.state == .executed)
        #expect(executed.evidence.first?.verification == .writeUnconfirmed)
        #expect(executed.evidence.first?.confirmed == false)
        // The applied badge is blocked — the acceptance criterion.
        #expect(executed.isCleanlyApplied == false)
    }

    @Test func freshReadPromotesUnconfirmedToVerified() async throws {
        let service = StaleReadService(graph: Self.seededGraph)
        let store = ProposalStore(homeKit: service)

        let staged = try await store.stage(
            tool: "write_characteristic",
            arguments: [
                "accessoryId": .string("acc-1"),
                "characteristic": .string("Brightness"),
                "value": .int(30),
            ]
        )
        let executed = try await store.approve(id: staged.id)
        #expect(executed.evidence.first?.verification == .writeUnconfirmed)

        // The confirming read arrives; the fresh read (reconfirm — what
        // get_proposal runs) promotes the entry to verified.
        await service.catchUp()
        let reconfirmed = try await store.reconfirm(id: executed.id)
        #expect(reconfirmed.state == .executed)
        #expect(reconfirmed.evidence.first?.verification == .verified)
        #expect(reconfirmed.evidence.first?.observed.contains("fresh read") == true)
        #expect(reconfirmed.isCleanlyApplied)
    }

    @Test func reconfirmNeverDemotesVerifiedEntries() async throws {
        let service = StaleReadService(graph: Self.seededGraph)
        let store = ProposalStore(homeKit: service)

        // A batch of two: the rename's read-back verifies off the immediate
        // read (room names report at once); the characteristic write's
        // read-back lags (unconfirmed).
        let mixed = try await store.stageBatch([
            BatchOperation(
                tool: "rename_room",
                arguments: ["roomId": .string("room-1"), "name": .string("Study")]
            ),
            BatchOperation(
                tool: "write_characteristic",
                arguments: [
                    "accessoryId": .string("acc-1"),
                    "characteristic": .string("Brightness"),
                    "value": .int(30),
                ]
            ),
        ])
        let executed = try await store.approve(id: mixed.id)
        #expect(executed.state == .executed)
        #expect(executed.evidence.count == 2)
        #expect(executed.evidence[0].verification == .verified)
        #expect(executed.evidence[1].verification == .writeUnconfirmed)

        // The home moves on: the room is renamed again in the truth (which
        // only a fresh read sees), then the accessory catches up — so the
        // fresh read DISAGREES with the first entry's claim. The
        // already-verified entry stays verified (a re-read never demotes);
        // the unconfirmed write, which the fresh read now agrees with,
        // promotes.
        try await service.renameTruthOnly(to: "Den")
        await service.catchUp()
        let reconfirmed = try await store.reconfirm(id: executed.id)
        #expect(reconfirmed.evidence[0].verification == .verified)
        #expect(reconfirmed.evidence[1].verification == .verified)
        #expect(reconfirmed.isCleanlyApplied)
    }

    @Test func reconfirmWithoutAConfirmingReadKeepsUnconfirmed() async throws {
        let service = StaleReadService(graph: Self.seededGraph)
        let store = ProposalStore(homeKit: service)

        let staged = try await store.stage(
            tool: "write_characteristic",
            arguments: [
                "accessoryId": .string("acc-1"),
                "characteristic": .string("Brightness"),
                "value": .int(30),
            ]
        )
        let executed = try await store.approve(id: staged.id)
        // No catch-up: the fresh read still shows the stale value.
        let reconfirmed = try await store.reconfirm(id: executed.id)
        #expect(reconfirmed.evidence.first?.verification == .writeUnconfirmed)
        #expect(reconfirmed.isCleanlyApplied == false)
    }

    // MARK: - write_failed

    @Test func homeKitErrorYieldsWriteFailed() async throws {
        let fake = FakeHomeKitService(graph: Self.seededGraph)
        let store = ProposalStore(homeKit: fake)

        // Stage a rename, then the room vanishes before approval — the home
        // drifted between staging and execution, and perform throws.
        let staged = try await store.stage(
            tool: "rename_room",
            arguments: ["roomId": .string("room-1"), "name": .string("Study")]
        )
        var drifted = Self.seededGraph
        drifted.homes[0].rooms = []
        await fake.setGraph(drifted)

        let failed = try await store.approve(id: staged.id)
        #expect(failed.state == .failed)
        #expect(failed.evidence.first?.verification == .writeFailed)
        #expect(failed.evidence.first?.confirmed == false)
        // A failed proposal is never "cleanly applied" either.
        #expect(failed.isCleanlyApplied == false)
    }

    // MARK: - Legacy decode

    @Test func legacyBooleanEvidenceDecodesIntoTheStateMachine() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        // confirmed: true → verified.
        let verified = try decoder.decode(
            ProposalEvidence.self,
            from: Data(#"{"claim":"c","observed":"o","confirmed":true}"#.utf8)
        )
        #expect(verified.verification == .verified)
        #expect(verified.confirmed)

        // confirmed: false, ran → write_unconfirmed (both blocked the badge
        // before; the distinction sharpens for new evidence only).
        let unconfirmed = try decoder.decode(
            ProposalEvidence.self,
            from: Data(#"{"claim":"c","observed":"o","confirmed":false}"#.utf8)
        )
        #expect(unconfirmed.verification == .writeUnconfirmed)
        #expect(unconfirmed.confirmed == false)

        // notRun: true → not_run.
        let notRun = try decoder.decode(
            ProposalEvidence.self,
            from: Data(
                #"{"claim":"c","observed":"o","confirmed":false,"notRun":true}"#.utf8
            )
        )
        #expect(notRun.verification == .notRun)
        #expect(notRun.notRun)

        // New-format files carry the verification state explicitly, and the
        // booleans ride along for older readers.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(
            ProposalEvidence(claim: "c", observed: "o", verification: .writeFailed)
        )
        let decoded = try decoder.decode(ProposalEvidence.self, from: data)
        #expect(decoded.verification == .writeFailed)
        #expect(String(decoding: data, as: UTF8.self).contains("write_failed"))
        #expect(String(decoding: data, as: UTF8.self).contains("\"confirmed\":false"))
    }
}
