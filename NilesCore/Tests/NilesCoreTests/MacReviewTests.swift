import Foundation
import HomeKit
import Testing

@testable import NilesCore

@Suite struct MacReviewTests {
    private let graph = HomeGraph(homes: [
        .init(
            id: "home", name: "Sample Home",
            rooms: [
                .init(
                    id: "study", name: "Study",
                    accessories: (1...40).map {
                        .init(id: "lamp-\($0)", name: "Lamp \($0)")
                    }),
                .init(id: "office", name: "Office"),
            ])
    ])

    private let moves = (1...40).map { index in
        BatchOperation(
            tool: "assign_accessory_to_room",
            arguments: [
                "accessoryId": .string("lamp-\(index)"), "roomId": .string("office"),
            ])
    }

    @Test func invalidCommandsNeverStageChanges() async throws {
        let store = ProposalStore(homeKit: FakeHomeKitService(graph: graph), configurationOnly: true)
        let commands = LocalCommands(store: store)
        for input in [
            #"{"method":"initialize","params":{}}"#, #"{"name":"approve","arguments":{}}"#,
            #"{"name":"execute_scene","arguments":{"sceneId":"scene"}}"#,
            #"{"name":"create","arguments":{"kind":"webhook"}}"#,
            #"{"name":"rename","arguments":[]}"#
        ] {
            let reply = await commands.handle(Data(input.utf8))
            #expect(try JSONDecoder().decode([String: String].self, from: reply)["commandError"] != nil)
        }
        #expect(await store.allProposals().isEmpty)
    }

    @Test(arguments: ["conditions", "timeWindow", "durationSeconds", "actions"])
    func neverDropAnAutomationConstraint(_ key: String) async {
        let store = ProposalStore(homeKit: FakeHomeKitService(graph: graph))
        let result = await LocalTools.call("preview", [
            "tool": .string("create"),
            "arguments": .object([
                "kind": .string("event"), "homeId": .string("home"), "name": .string("Sunset"),
                "events": .array([.object(["significantTime": .string("sunset")])]),
                key: .int(60),
            ]),
        ], store: store)
        #expect(result?.isError == true)
        #expect(await store.allProposals().isEmpty)
    }

    @Test func previewIsIsolated() async throws {
        let fake = FakeHomeKitService(graph: graph)
        let store = ProposalStore(homeKit: fake)
        let result = await LocalTools.call(
            "preview",
            [
                "tool": .string("rename"),
                "arguments": .object(["entityId": .string("study"), "newName": .string("Reading Room")]),
            ], store: store)
        #expect(result?.isError == false)
        #expect(await store.allProposals().isEmpty)
        #expect(await fake.graph == graph)
        let denied = await LocalTools.call("create", ["kind": .string("webhook")], store: store)
        #expect(denied?.isError == true)
    }

    @Test(arguments: [true, false])
    func failureStopsAtTwelveAndRecoveryNeedsReview(restore: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = ProposalStoreFile(directory: folder)
        let fake = FakeHomeKitService(graph: graph)
        let store = ProposalStore(homeKit: fake, persistence: file)
        let request = try await store.stageBatch(moves)
        #expect(try await store.stageBatch(moves).id == request.id)
        let later = try await store.stage(
            tool: "rename", arguments: ["entityId": .string("study"), "newName": .string("Library")])
        #expect(await fake.graph == graph)
        await fake.failNextPerforms(1, after: 11, with: .objectMissing("Device disconnected."))
        let result = try await store.approve(id: request.id)
        #expect(result.state == .failed)
        #expect(
            result.evidence.map(\.verification) == Array(repeating: .verified, count: 11) + [.writeFailed]
                + Array(repeating: .notRun, count: 28))
        let lookup = try JSONSerialization.data(withJSONObject: [
            "name": "get_proposal", "arguments": ["proposalId": request.id]
        ])
        let reply = await LocalCommands(store: store).handle(lookup)
        let body = try #require(JSONSerialization.jsonObject(with: reply) as? [String: Any])
        #expect(body["commandError"] == nil)
        #expect(body["state"] as? String == "failed")
        #expect((body["evidence"] as? [[String: Any]])?.count == 40)
        let partial = await fake.graph
        #expect(partial.homes[0].rooms[1].accessories.count == 11)
        let reopened = ProposalStore(homeKit: fake, persistence: file)
        let next =
            try await
            (restore ? reopened.stageUndo(proposalId: request.id) : reopened.reviewRemaining(id: request.id))
        #expect(next.state == .staged)
        #expect(next.entries.count == (restore ? 11 : 29))
        #expect(await fake.graph == partial)
        let final = try await reopened.approve(id: next.id)
        #expect(WriteVerification.of(final) == .verified)
        let home = await fake.graph.homes[0]
        #expect(home.rooms[1].accessories.count == (restore ? 0 : 40))
        #expect(
            Set(home.rooms[restore ? 0 : 1].accessories.map(\.id))
                == Set(graph.homes[0].rooms[0].accessories.map(\.id)))
        #expect(try await reopened.proposal(id: later.id).state == .staged)
    }

    @Test func staleOrConflictingMovesAreRefused() async throws {
        let fake = FakeHomeKitService(graph: graph)
        let store = ProposalStore(homeKit: fake)
        await #expect(throws: ProposalStoreError.self) { try await store.stageBatch([moves[0], moves[0]]) }
        let request = try await store.stageBatch(moves)
        var changed = graph
        changed.homes[0].rooms[1].name = "Different room"
        await fake.setGraph(changed)
        await #expect(throws: ProposalStoreError.self) { try await store.approve(id: request.id) }
        #expect(await fake.graph == changed)
    }

    @Test func interruptedBatchNeverRunsAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = ProposalStoreFile(directory: folder)
        let fake = FakeHomeKitService(graph: graph)
        let store = ProposalStore(homeKit: fake, persistence: file)
        let request = try await store.stageBatch(moves)
        var state = file.load()
        let ops = try #require(state.operations[request.id])
        state.proposals[0].state = .approved
        state.revertPlans[request.id] = RevertPlanBuilder.plan(
            operations: ops, createdIds: Array(repeating: nil, count: ops.count), preGraph: graph, postGraph: graph)
        state.moveProgress[request.id] = 2
        #expect(file.persist(state))
        for op in ops.prefix(2) { _ = try await fake.perform(op) }
        let reopened = ProposalStore(homeKit: fake, persistence: file)
        #expect(try await reopened.proposal(id: request.id).state == .failed)
        await #expect(throws: ProposalStoreError.self) { try await reopened.approve(id: request.id) }
        #expect(await reopened.resumableIDs.isEmpty)
        let undo = try await reopened.stageUndo(proposalId: request.id)
        #expect(undo.entries.count == 2)
        #expect(await fake.graph.homes[0].rooms[1].accessories.count == 2)
        _ = try await reopened.approve(id: undo.id)
        #expect(await fake.graph.homes[0].rooms[1].accessories.isEmpty)
    }

    @Test func nativeAutomationRenameAndUndoKeepLinks() async throws {
        let initial = CommandContractTests.seededGraph
        let fake = FakeHomeKitService(graph: initial)
        let store = ProposalStore(homeKit: fake)
        let staged = try await store.stage(
            tool: "rename", arguments: ["entityId": .string("trigger-1"), "newName": .string("After Dark")])
        #expect(await fake.graph == initial)
        let result = try await store.approve(id: staged.id)
        var updated = initial
        updated.homes[0].triggers[0].name = "After Dark"
        #expect(await fake.graph == updated)
        let undo = try await store.stageUndo(proposalId: result.id)
        _ = try await store.approve(id: undo.id)
        #expect(await fake.graph == initial)
    }

    @Test func displayTypeUndoResetsTheSameService() async throws {
        let initial = CommandContractTests.seededGraph
        let fake = FakeHomeKitService(graph: initial)
        let store = ProposalStore(homeKit: fake)
        let staged = try await store.stage(
            tool: "set_display_as",
            arguments: [
                "accessoryId": .string("acc-1"), "serviceId": .string("svc-1"), "displayAs": .string("fan"),
            ])
        let result = try await store.approve(id: staged.id)
        let map = DeviceMapBuilder.homes(await fake.graph)
        #expect(map[0].rooms[0].accessories[0].services[0].displayAs == "fan")
        let undo = try await store.stageUndo(proposalId: result.id)
        _ = try await store.approve(id: undo.id)
        #expect(await fake.graph == initial)
    }

    @Test func lockReadRefusesUnknownStateOrWrongService() async throws {
        var initial = CommandContractTests.seededGraph
        initial.homes[0].rooms[0].accessories[0].services[0].characteristics = [
            .init(
                id: "state",
                type: HMCharacteristicTypeCurrentLockMechanismState, valueDescription: "1")
        ]
        let fake = FakeHomeKitService(graph: initial)
        let store = ProposalStore(homeKit: fake)
        var args: [String: ToolArgument] = [
            "homeId": .string("home-1"), "accessoryId": .string("acc-1"), "serviceId": .string("svc-1"),
        ]
        let result = await LocalTools.call("get_lock_state", args, store: store)
        guard case .success(let data) = result else { Issue.record("Missing lock state"); return }
        #expect(try JSONDecoder().decode([String: String].self, from: data)["state"] == "secured")
        initial.homes[0].rooms[0].accessories[0].services[0].characteristics[0].valueDescription = nil
        await fake.setGraph(initial)
        #expect(await LocalTools.call("get_lock_state", args, store: store)?.isError == true)
        args["serviceId"] = .string("other")
        #expect(await LocalTools.call("get_lock_state", args, store: store)?.isError == true)
    }

    @Test func staleRenameDoesNotOverwriteANewerName() async throws {
        let fake = FakeHomeKitService(graph: graph)
        let store = ProposalStore(homeKit: fake)
        let request = try await store.stage(
            tool: "rename", arguments: ["entityId": .string("study"), "newName": .string("Den")])
        var fresh = graph
        fresh.homes[0].rooms[0].name = "Library"
        await fake.setGraph(fresh)
        await #expect(throws: ProposalStoreError.self) { try await store.approve(id: request.id) }
        #expect(await fake.graph == fresh)
        let updated = try await store.stage(
            tool: "rename", arguments: ["entityId": .string("study"), "newName": .string("Den")])
        #expect(request.id != updated.id)
    }
}

extension MacReviewTests {
    @Test(arguments: ["everyEntry", "everyExit", "firstEntry", "lastExit"])
    func presenceIsStoredAsANativeEvent(_ transition: String) async throws {
        let fake = FakeHomeKitService(graph: CommandContractTests.seededGraph)
        let store = ProposalStore(homeKit: fake)
        let users = transition.hasPrefix("every") ? "currentUser" : "homeUsers"
        let request = try await store.stage(
            tool: "create",
            arguments: [
                "kind": .string("event"), "name": .string("Entry"), "homeId": .string("home-1"),
                "sceneId": .string("scene-1"),
                "events": .array([.object(["presence": .string(transition), "users": .string(users)])]),
            ])
        let result = try await store.approve(id: request.id)
        #expect(result.isCleanlyApplied)
        let trigger = try #require(await fake.graph.homes[0].triggers.last)
        #expect(!trigger.isEnabled)
        #expect(trigger.linkedSceneIds == ["scene-1"])
        guard case .event(let detail) = trigger.detail else {
            Issue.record("Expected a native event")
            return
        }
        #expect(detail.events.first?.presenceUsers == users)
        #expect(detail.events.first?.valueDescription == transition)
    }

    @Test func weekdayReadBackMustMatchTheApprovedSchedule() async throws {
        let fake = FakeHomeKitService(graph: CommandContractTests.seededGraph)
        let store = ProposalStore(homeKit: fake)
        let request = try await store.stage(tool: "update", arguments: [
            "entityId": .string("trigger-1"),
            "events": .array([.object(["significantTime": .string("sunset")])]),
            "recurrences": .array([.object(["weekday": .int(2)])]),
        ])
        let result = try await store.approve(id: request.id)
        #expect(result.isCleanlyApplied)
        let graph = await fake.graph
        let wrongDay = HomeKitOperation.updateEventTrigger(
            homeId: "home-1", triggerId: "trigger-1", events: [.significantTime(significantEvent: .sunset)],
            endEvents: nil, recurrences: [["weekday": 3]], executeOnce: nil, sceneId: nil)
        let evidence = ProposalEvidenceCollector.collect(operations: [wrongDay], createdIds: [nil], graph: graph)
        #expect(evidence.first?.confirmed == false)
    }

    @Test func emptyEventsAndUnrepresentableEndConditionsAreRefused() {
        let start = TriggerEventSpec.significantTime(significantEvent: .sunset)
        let threshold = TriggerEventSpec.characteristic(accessoryId: "lamp", characteristic: "Brightness",
                                                       value: .int(50), op: .greaterThan)
        #expect(throws: ProposalPlanner.PlannerError.self) {
            try ProposalPlanner.validateEventRoles(main: [], end: [])
        }
        #expect(throws: ProposalPlanner.PlannerError.self) {
            try ProposalPlanner.validateEventRoles(main: [start], end: [threshold])
        }
        #expect(throws: ProposalPlanner.PlannerError.self) {
            try ProposalPlanner.validateEventRoles(main: [start], end: [.duration(seconds: 0)])
        }
    }

    @Test func existingSceneDoesNotProveItIsLinked() {
        let graph = CommandContractTests.seededGraph
        let operation = HomeKitOperation.addEventTrigger(
            homeId: "home-1", name: "Old", events: [], endEvents: [], executeOnce: false, sceneId: nil)
        let evidence = ProposalEvidenceCollector.collect(
            operations: [operation], createdIds: ["trigger-1"], graph: graph)
        #expect(evidence.first?.confirmed == false)
    }
}

extension MacReviewTests {
    @Test func reschedulingPreservesIdentityLinksAndEnabledState() async throws {
        var initial = CommandContractTests.seededGraph
        let date = Date(timeIntervalSince1970: 2_100_000_000)
        initial.homes[0].triggers[0].detail = .timer(fireDate: date, recurrence: ["day": 1])
        let fake = FakeHomeKitService(graph: initial)
        let store = ProposalStore(homeKit: fake)
        let newDate = date.addingTimeInterval(3600)
        let request = try await store.stage(
            tool: "set_trigger_state",
            arguments: [
                "triggerId": .string("trigger-1"), "enabled": .bool(false),
                "fireDate": .string(newDate.ISO8601Format()),
            ])
        let result = try await store.approve(id: request.id)
        #expect(result.isCleanlyApplied)
        initial.homes[0].triggers[0].detail = .timer(fireDate: newDate, recurrence: ["day": 1])
        #expect(await fake.graph == initial)
    }

    @Test func exactEventReplacementPreservesTheOtherEventAndRefusesDrift() async throws {
        var initial = CommandContractTests.seededGraph
        var first = HomeGraph.EventRef(type: "significantTime", characteristicType: nil, valueDescription: "sunrise")
        first.eventId = "event"
        let other = HomeGraph.EventRef(type: "significantTime", characteristicType: nil, valueDescription: "sunset")
        initial.homes[0].triggers[0].detail = .event(.init(events: [first, other], predicate: nil, readable: true))
        let fake = FakeHomeKitService(graph: initial)
        let store = ProposalStore(homeKit: fake)
        let staged = try await store.stage(
            tool: "update",
            arguments: [
                "entityId": "trigger-1", "replaceEventId": "event",
                "events": [["significantTime": "sunrise", "offsetMinutes": 10]],
            ])
        var drift = initial
        first.eventId = "replacement"
        drift.homes[0].triggers[0].detail = .event(.init(events: [first, other], predicate: nil, readable: true))
        await fake.setGraph(drift)
        await #expect(throws: Error.self) { try await store.approve(id: staged.id) }
        #expect(await fake.graph == drift)
        await fake.setGraph(initial)
        let result = try await store.approve(id: staged.id)
        #expect(result.isCleanlyApplied)
        guard case .event(let detail) = await fake.graph.homes[0].triggers[0].detail else {
            Issue.record("Expected event automation")
            return
        }
        #expect(detail.events.count == 2)
        #expect(detail.events.first?.offsetMinutes == 10)
        #expect(detail.events.last == other)
    }
}

extension MacReviewTests {
    @Test func upgradeRetiresWholeAliasRequestsAndPreservesOtherHistory() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = ProposalStoreFile(directory: dir)
        let fake = FakeHomeKitService(graph: graph)
        let store = ProposalStore(homeKit: fake, persistence: file)
        func create(_ name: String) async throws -> String {
            try await store.stage(tool: "create_room", arguments: [
                "homeId": .string("home"), "name": .string(name)
            ]).id
        }
        let applied = try await create("Den")
        _ = try await store.approve(id: applied)
        let pending = try await create("Waiting")
        let mixed = try await create("Mixed")
        let legacy = try await create("Legacy")
        var raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file.fileURL)) as? [String: Any])
        var ops = try #require(raw["operations"] as? [String: [Any]])
        let retired = ["setAlias": ["accessoryId": "lamp-1", "alias": "Old"]]
        ops[mixed]?.append(retired)
        ops[legacy] = [["removeAlias": ["aliasId": "old"]]]
        raw["operations"] = ops
        var reverts = try #require(raw["revertPlans"] as? [String: Any])
        reverts["retired"] = ["operations": [retired], "executed": []] as [String: Any]
        raw["revertPlans"] = reverts
        raw["reconfirmDetails"] = ["retired": ["operations": [retired], "createdIds": ["old"]] as [String: Any]]
        try JSONSerialization.data(withJSONObject: raw).write(to: file.fileURL)

        let upgraded = ProposalStore(homeKit: fake, persistence: file, configurationOnly: true)
        for id in [legacy, mixed] {
            let request = try await upgraded.proposal(id: id)
            #expect(request.state == .denied && request.cancellationReason != nil)
            await #expect(throws: Error.self) { try await upgraded.approve(id: id) }
        }
        #expect(try await upgraded.proposal(id: pending).state == .staged)
        #expect(try await upgraded.proposal(id: applied).state == .executed)
        #expect(file.load().revertPlans[applied] != nil)
        #expect(file.load().revertPlans["retired"] == nil)
        #expect(file.load().reconfirmDetails.isEmpty)
        #expect(await fake.graph.homes[0].rooms.count == 3)
    }

    @Test func aliasesAreUnavailableEvenInBatches() async throws {
        let store = ProposalStore(homeKit: FakeHomeKitService(graph: graph))
        let registry = WriteToolRegistry(store: store)
        let args: [String: ToolArgument] = [
            "kind": .string("alias"), "accessoryId": .string("lamp-1"), "alias": .string("Old")
        ]
        for tool in ["set_alias", "remove_alias", "update_alias", "create"] {
            if tool != "create" { #expect(!registry.toolNames.contains(tool)) }
            await #expect(throws: Error.self) { try await store.stage(tool: tool, arguments: args) }
            await #expect(throws: Error.self) {
                try await store.stageBatch([.init(tool: tool, arguments: args)])
            }
        }
        #expect(await store.allProposals().isEmpty)
    }

    @Test func allRoomZonesAreReadable() async throws {
        var initial = graph
        initial.homes[0].zones = [
            .init(id: "floor", name: "Downstairs", roomIds: ["office", "study"]),
            .init(id: "work", name: "Work", roomIds: ["office"])
        ]
        let map = DeviceMapBuilder.homes(initial)
        let room = try #require(map.first?.rooms.first { $0.id == "office" })
        #expect(room.zones.map(\.id) == ["floor", "work"])
        #expect(room.zone == nil)
        let registry = ReadToolRegistry(service: FakeHomeKitService(graph: initial))
        for (tool, args) in [
            ("get_details", ["kind": ToolArgument.string("room"), "id": .string("office")]),
            ("get_rooms", ["detail": ToolArgument.string("full")]),
            ("get_rooms", [:])
        ] {
            let result = await registry.call(name: tool, arguments: args)
            guard case let .success(data) = result else {
                Issue.record("Missing room data")
                return
            }
            let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let rooms = json["rooms"] as? [[String: Any]]
            let office = try #require((json["object"] as? [String: Any]) ?? rooms?.first { $0["id"] as? String == "office" })
            let zones = try #require(office["zones"] as? [[String: String]])
            #expect(zones.map { $0["id"] } == ["floor", "work"])
            #expect(office["zoneName"] == nil)
        }
    }

    @Test func upgradeWithdrawsDeviceCommandsButKeepsConfiguration() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = ProposalStoreFile(directory: dir)
        let initial = CommandContractTests.seededGraph
        let fake = FakeHomeKitService(graph: initial)
        let old = ProposalStore(homeKit: fake, persistence: file)
        let rename = try await old.stage(tool: "rename", arguments: [
            "entityId": .string("room-1"), "newName": .string("Work")
        ])
        let power: [String: ToolArgument] = [
            "accessoryId": .string("acc-1"), "characteristic": .string("On"), "value": .bool(true)
        ]
        let direct = try await old.stage(tool: "write_characteristic", arguments: power)
        let batch = try await old.stageBatch([
            .init(tool: "create_room", arguments: ["homeId": .string("home-1"), "name": .string("New room")]),
            .init(tool: "execute_scene", arguments: ["sceneId": .string("scene-1")]),
        ])
        let mac = ProposalStore(homeKit: fake, persistence: file, configurationOnly: true)
        for id in [direct.id, batch.id] {
            let canceled = try await mac.proposal(id: id)
            #expect(canceled.state == .denied && canceled.cancellationReason != nil)
            await #expect(throws: Error.self) { try await mac.approve(id: id) }
        }
        #expect(try await mac.proposal(id: rename.id).state == .staged)
        await #expect(throws: Error.self) { try await mac.stage(tool: "write_characteristic", arguments: power) }
        await #expect(throws: Error.self) {
            try await mac.stageBatch([.init(tool: "write_characteristic", arguments: power)])
        }
        await #expect(throws: Error.self) {
            try await mac.stage(tool: "create", arguments: ["kind": .string("scene-execution"), "sceneId": .string("scene-1")])
        }
        let withdrawal = await LocalTools.call("cancel_proposal", ["proposalId": .string(rename.id)], store: mac)
        #expect(withdrawal?.isError == false)
        #expect(try await mac.cancel(id: rename.id).state == .denied)
        let reopened = ProposalStore(homeKit: fake, persistence: file, configurationOnly: true)
        #expect(await reopened.allProposals().allSatisfy { $0.state == .denied && $0.cancellationReason != nil })
        #expect(await fake.graph == initial)
    }

    @Test func bulkReviewOnlyRunsSelectedRequestsAndStopsOnFailure() async throws {
        let fake = FakeHomeKitService(graph: graph)
        let store = ProposalStore(homeKit: fake, configurationOnly: true)
        func stage(_ name: String) async throws -> String {
            try await store.stage(tool: "create_room", arguments: [
                "homeId": .string("home"), "name": .string(name)
            ]).id
        }
        let first = try await stage("New Room")
        let waiting = try await stage("Waiting")
        let later = try await stage("Later")
        await #expect(throws: Error.self) { try await store.approveReviewed(ids: [first, first]) }
        let approved = try await store.approveReviewed(ids: [first]) { _, _ in
            _ = try? await store.stage(tool: "create_room", arguments: [
                "homeId": .string("home"), "name": .string("Incoming")
            ])
        }
        #expect(approved.map(\.id) == [first] && approved[0].isCleanlyApplied)
        await #expect(throws: Error.self) { try await store.cancel(id: first) }
        let undo = try await store.stageUndo(proposalId: first)
        await #expect(throws: Error.self) { try await store.approveReviewed(ids: [undo.id, waiting]) }
        await fake.failNextPerforms(1, with: .objectMissing("Unavailable"))
        let results = try await store.approveReviewed(ids: [waiting, later])
        #expect(results.map(\.state) == [.failed])
        #expect(try await store.proposal(id: later).state == .staged)
        #expect(await store.allProposals().filter { $0.state == .staged }.count == 3)
        let reverted = try await store.approveReviewed(ids: [undo.id])
        #expect(reverted.first?.isCleanlyApplied == true)
        #expect(await fake.graph == graph)
    }

    @Test func renamedSceneTargetRequiresANewReview() async throws {
        var home = CommandContractTests.seededGraph
        let fake = FakeHomeKitService(graph: home)
        let store = ProposalStore(homeKit: fake, configurationOnly: true)
        let pending = try await store.stage(tool: "create", arguments: [
            "kind": .string("scene"), "homeId": .string("home-1"), "name": .string("Reading"),
            "actions": .array([.object(["accessoryId": .string("acc-1"), "service": .string("svc-1"),
                                       "characteristic": .string("On"), "value": .bool(true)])])
        ])
        home.homes[0].rooms[0].accessories[0].name = "Reading Light"
        await fake.setGraph(home)
        await #expect(throws: ProposalStoreError.self) { try await store.approve(id: pending.id) }
        let refreshed = try await store.proposal(id: pending.id)
        #expect(refreshed.state == .staged && refreshed.card.contains { $0.text.contains("Reading Light") })
        #expect(await fake.graph == home)
        #expect(try await store.approve(id: pending.id).state == .executed)
    }
}
