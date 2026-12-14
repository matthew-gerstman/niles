import Foundation
import Testing
@testable import NilesCore

/// W1 trigger expressions (spec art_nM0AhJg8): comparison operators on
/// characteristic events, significant-time events, and duration end events —
/// staged through the CRUD core, executed over `FakeHomeKitService`. The
/// HomeClaw hardening rules are pinned here verbatim: omitted operator ==
/// equality, unknown operators error, ordered operators refuse non-numeric
/// characteristics, multiple conditions AND. Pre-W1 events and persisted
/// proposals must round-trip unchanged.
@Suite struct TriggerOperatorTests {

    // MARK: Fixture

    /// A home with one light (On: bool, Brightness: int) and one sensor
    /// (CurrentAmbientLightLevel: float, OccupancyDetected: bool) — the
    /// numeric/boolean/string families the operator rules distinguish.
    private func makeStore() -> (fake: FakeHomeKitService, store: ProposalStore, crud: CRUDCore) {
        let metadata = { (format: String, min: Double?, max: Double?) in
            HomeGraph.CharacteristicMetadata(format: format, minValue: min, maxValue: max)
        }
        let light = HomeGraph.Accessory(
            id: "light-1", name: "Living Room Lamp",
            services: [
                HomeGraph.AccessoryService(id: "svc-light", name: "Lightbulb", characteristics: [
                    HomeGraph.CharacteristicRef(
                        id: "char-on", type: "On",
                        metadata: metadata("bool", nil, nil)
                    ),
                    HomeGraph.CharacteristicRef(
                        id: "char-brightness", type: "Brightness",
                        metadata: metadata("int", 0, 100)
                    ),
                ]),
            ]
        )
        let sensor = HomeGraph.Accessory(
            id: "sensor-1", name: "Hallway Sensor",
            services: [
                HomeGraph.AccessoryService(id: "svc-sensor", name: "LightSensor", characteristics: [
                    HomeGraph.CharacteristicRef(
                        id: "char-lux", type: "current_light_level",
                        metadata: metadata("float", 0, 100_000)
                    ),
                    HomeGraph.CharacteristicRef(
                        id: "char-occupancy", type: "OccupancyDetected",
                        metadata: metadata("bool", nil, nil)
                    ),
                ]),
            ]
        )
        let fake = FakeHomeKitService(graph: HomeGraph(homes: [
            HomeGraph.Home(id: "home-1", name: "Townhouse", rooms: [
                HomeGraph.Room(id: "room-1", name: "Living Room", accessories: [light, sensor])
            ])
        ]))
        let store = ProposalStore(homeKit: fake)
        return (fake, store, CRUDCore(store: store))
    }

    private var thresholdEvent: TriggerEventSpec {
        .characteristic(
            accessoryId: "sensor-1", characteristic: "current_light_level",
            value: .int(30), op: .lessThan
        )
    }

    // MARK: Operator round-trip

    /// The spec's acceptance case: a staged trigger with
    /// `current_light_level < 30` ANDs with an equality condition and
    /// round-trips — the executed trigger reads back with the operator on
    /// the event, the serialized predicate, and `readable: true`.
    @Test func thresholdTriggerStagesExecutesAndRoundTrips() async throws {
        let (fake, store, crud) = makeStore()
        let proposal = try await crud.create(.trigger, .newEventTrigger(
            homeId: "home-1", name: "Dark hallway",
            events: [thresholdEvent],
            endEvents: [], executeOnce: false, sceneId: nil
        ))
        #expect(proposal.state == .staged)
        let approved = try await store.approve(id: proposal.id)
        #expect(approved.state == .executed)

        let graph = try await fake.snapshot()
        guard case .event(let detail)? = graph.homes.first?.triggers.first?.detail else {
            Issue.record("Expected an event trigger")
            return
        }
        #expect(detail.events.count == 1)
        #expect(detail.events.first?.op == "<")
        #expect(detail.events.first?.valueDescription == "30")
        #expect(detail.predicate == "current_light_level < 30")
        #expect(detail.readable)
        // Born disabled — the create/arm firewall holds for new event kinds.
        #expect(graph.homes.first?.triggers.first?.isEnabled == false)
    }

    /// Multiple conditions AND: the threshold and an equality condition
    /// join into one compound predicate; the equality event keeps its
    /// value on the event (no clause), the threshold contributes its clause.
    @Test func thresholdANDsWithEqualityCondition() async throws {
        let (fake, store, crud) = makeStore()
        let proposal = try await crud.create(.trigger, .newEventTrigger(
            homeId: "home-1", name: "Dark and occupied",
            events: [
                thresholdEvent,
                .characteristic(
                    accessoryId: "sensor-1", characteristic: "OccupancyDetected",
                    value: .bool(true), op: nil
                ),
            ],
            endEvents: [], executeOnce: false, sceneId: nil
        ))
        _ = try await store.approve(id: proposal.id)

        let graph = try await fake.snapshot()
        guard case .event(let detail)? = graph.homes.first?.triggers.first?.detail else {
            Issue.record("Expected an event trigger")
            return
        }
        #expect(detail.events.count == 2)
        // The equality event reads as it always did — no op, value on the event.
        #expect(detail.events.first { $0.characteristicType == "OccupancyDetected" }?.op == nil)
        #expect(detail.events.first { $0.characteristicType == "OccupancyDetected" }?.valueDescription == "1")
        // One clause from the threshold event, ANDed with the equality's
        // own trigger value in the serialized form.
        #expect(detail.predicate == "current_light_level < 30")
        #expect(detail.readable)
    }

    /// Two threshold events AND: the canonical predicate carries both
    /// clauses joined with " AND ".
    @Test func twoThresholdsANDIntoOneCompoundPredicate() async throws {
        let (fake, store, crud) = makeStore()
        let proposal = try await crud.create(.trigger, .newEventTrigger(
            homeId: "home-1", name: "Comfortable",
            events: [
                .characteristic(
                    accessoryId: "sensor-1", characteristic: "current_light_level",
                    value: .int(30), op: .greaterThan
                ),
                .characteristic(
                    accessoryId: "light-1", characteristic: "Brightness",
                    value: .int(10), op: .lessThanOrEqual
                ),
            ],
            endEvents: [], executeOnce: false, sceneId: nil
        ))
        _ = try await store.approve(id: proposal.id)

        let graph = try await fake.snapshot()
        guard case .event(let detail)? = graph.homes.first?.triggers.first?.detail else {
            Issue.record("Expected an event trigger")
            return
        }
        #expect(detail.predicate == "current_light_level > 30 AND Brightness <= 10")
        #expect(detail.readable)
    }

    /// An edit that only changes an event's operator is a real change: the
    /// canonical identity carries the operator, so the card shows it and
    /// the executed trigger reads the new operator.
    @Test func operatorEditIsADetectedChange() async throws {
        let (fake, store, crud) = makeStore()
        let created = try await crud.create(.trigger, .newEventTrigger(
            homeId: "home-1", name: "Dark hallway",
            events: [thresholdEvent],
            endEvents: [], executeOnce: false, sceneId: nil
        ))
        _ = try await store.approve(id: created.id)

        let triggerId = try await fake.snapshot().homes.first?.triggers.first?.id ?? ""
        // Same event, flipped operator: not a no-op.
        let edited = try await crud.update(.trigger, id: triggerId, .eventTriggerUpdate(
            events: [
                .characteristic(
                    accessoryId: "sensor-1", characteristic: "current_light_level",
                    value: .int(30), op: .greaterThan
                ),
            ],
            endEvents: nil, recurrences: nil, executeOnce: nil, sceneId: nil
        ))
        _ = try await store.approve(id: edited.id)

        let graph = try await fake.snapshot()
        guard case .event(let detail)? = graph.homes.first?.triggers.first?.detail else {
            Issue.record("Expected an event trigger")
            return
        }
        #expect(detail.events.first?.op == ">")
        #expect(detail.predicate == "current_light_level > 30")
        #expect(detail.readable)
    }

    // MARK: Hardening refusals

    /// Ordered comparisons refuse non-numeric characteristics at staging —
    /// never a predicate that can never match. Boolean operands are refused
    /// by both the planner (graph metadata) and the resolver (device view).
    @Test func orderedOperatorOnBooleanCharacteristicIsRefusedAtStaging() async {
        let (_, store, crud) = makeStore()
        await #expect(throws: ProposalPlanner.PlannerError.self) {
            try await crud.create(.trigger, .newEventTrigger(
                homeId: "home-1", name: "Impossible",
                events: [.characteristic(
                    accessoryId: "sensor-1", characteristic: "OccupancyDetected",
                    value: .int(1), op: .lessThan
                )],
                endEvents: [], executeOnce: false, sceneId: nil
            ))
        }
        // Nothing staged — the refusal precedes any proposal.
        #expect(await store.allProposals().isEmpty)
    }

    /// String formats are refused too — a string characteristic has no
    /// ordering.
    @Test func orderedOperatorOnStringCharacteristicIsRefused() async throws {
        let (fake, _, crud) = makeStore()
        var graph = try await fake.snapshot()
        graph.homes[0].rooms[0].accessories[0].services[0].characteristics.append(
            HomeGraph.CharacteristicRef(
                id: "char-label", type: "Name",
                metadata: HomeGraph.CharacteristicMetadata(format: "string")
            )
        )
        await fake.setGraph(graph)
        await #expect(throws: ProposalPlanner.PlannerError.self) {
            try await crud.create(.trigger, .newEventTrigger(
                homeId: "home-1", name: "Impossible",
                events: [.characteristic(
                    accessoryId: "light-1", characteristic: "Name",
                    value: .string("a"), op: .greaterThan
                )],
                endEvents: [], executeOnce: false, sceneId: nil
            ))
        }
    }

    /// An operator on an any-change event (no value) is a staging error —
    /// there is nothing to compare against.
    @Test func operatorWithoutValueIsRefused() async {
        let (_, store, crud) = makeStore()
        await #expect(throws: ProposalPlanner.PlannerError.self) {
            try await crud.create(.trigger, .newEventTrigger(
                homeId: "home-1", name: "Impossible",
                events: [.characteristic(
                    accessoryId: "sensor-1", characteristic: "current_light_level",
                    value: nil, op: .lessThan
                )],
                endEvents: [], executeOnce: false, sceneId: nil
            ))
        }
        #expect(await store.allProposals().isEmpty)
    }

    /// Unknown operators error, never fall back to equality — at the
    /// argument-parsing boundary, where the agent's spelling lands.
    @Test func unknownOperatorSpellingIsAnArgumentError() {
        #expect(TriggerOperator(spelling: "ltt") == nil)
        #expect(TriggerOperator(spelling: "=>") == nil)
        #expect(TriggerOperator(spelling: "less") == nil)
        // The known spellings parse, symbols and words alike.
        #expect(TriggerOperator(spelling: "<") == .lessThan)
        #expect(TriggerOperator(spelling: "lt") == .lessThan)
        #expect(TriggerOperator(spelling: "GE") == .greaterThanOrEqual)
        #expect(TriggerOperator(spelling: "equals") == .equal)
    }

    /// The mixed spellings the parser accepts all mean the same condition.
    @Test func wordSpellingsStageAsTheirSymbols() async throws {
        let (fake, store, crud) = makeStore()
        let proposal = try await crud.create(.trigger, .newEventTrigger(
            homeId: "home-1", name: "By words",
            events: [.characteristic(
                accessoryId: "sensor-1", characteristic: "current_light_level",
                value: .int(30), op: .init(spelling: "lt")
            )],
            endEvents: [], executeOnce: false, sceneId: nil
        ))
        _ = try await store.approve(id: proposal.id)
        let graph = try await fake.snapshot()
        guard case .event(let detail)? = graph.homes.first?.triggers.first?.detail else {
            Issue.record("Expected an event trigger")
            return
        }
        #expect(detail.events.first?.op == "<")
        #expect(detail.predicate == "current_light_level < 30")
    }

    // MARK: Backward compatibility

    /// Omitted operator means ==: pre-W1 events validate and stage
    /// unchanged — no predicate, readable, equality on the event.
    @Test func omittedOperatorRoundTripsUnchanged() async throws {
        let (fake, store, crud) = makeStore()
        let proposal = try await crud.create(.trigger, .newEventTrigger(
            homeId: "home-1", name: "Exactly like before",
            events: [.characteristic(
                accessoryId: "sensor-1", characteristic: "OccupancyDetected",
                value: .bool(true), op: nil
            )],
            endEvents: [], executeOnce: false, sceneId: nil
        ))
        _ = try await store.approve(id: proposal.id)

        let graph = try await fake.snapshot()
        guard case .event(let detail)? = graph.homes.first?.triggers.first?.detail else {
            Issue.record("Expected an event trigger")
            return
        }
        #expect(detail.events.first?.op == nil)
        #expect(detail.events.first?.valueDescription == "1")
        #expect(detail.predicate == nil)
        #expect(detail.readable)
    }

    /// An explicit `==` behaves exactly like an omitted operator.
    @Test func explicitEqualityBehavesLikeOmitted() async throws {
        let (fake, store, crud) = makeStore()
        let proposal = try await crud.create(.trigger, .newEventTrigger(
            homeId: "home-1", name: "Explicit equals",
            events: [.characteristic(
                accessoryId: "sensor-1", characteristic: "OccupancyDetected",
                value: .bool(true), op: .equal
            )],
            endEvents: [], executeOnce: false, sceneId: nil
        ))
        _ = try await store.approve(id: proposal.id)
        let graph = try await fake.snapshot()
        guard case .event(let detail)? = graph.homes.first?.triggers.first?.detail else {
            Issue.record("Expected an event trigger")
            return
        }
        // The fake serializes the operator as staged; equality still builds
        // no predicate.
        #expect(detail.events.first?.op == "==")
        #expect(detail.predicate == nil)
        #expect(detail.readable)
    }

    /// Pre-W1 persisted proposals still decode: the characteristic event's
    /// coded form without `op` reads back with `op == nil`, and the decoded
    /// proposal is byte-equal to one staged fresh with the operator omitted.
    @Test func preW1ProposalCodingStillDecodes() throws {
        let preW1JSON = """
        {"characteristic":{"accessoryId":"sensor-1","characteristic":"current_light_level","value":{"int":{"_0":30}}}}
        """
        let decoded = try JSONDecoder().decode(TriggerEventSpec.self, from: Data(preW1JSON.utf8))
        #expect(decoded == thresholdEvent.withoutOperator())

        // Round-trip: new encodings carry op only when present, and the
        // pre-W1 form re-encodes to itself.
        let reencoded = try JSONDecoder().decode(
            TriggerEventSpec.self,
            from: try JSONEncoder().encode(decoded)
        )
        #expect(reencoded == decoded)

        // Presence events (the pre-W1 direct-value wire form) still decode.
        let presenceJSON = """
        {"presence":{"atHome":true}}
        """
        let presence = try JSONDecoder().decode(TriggerEventSpec.self, from: Data(presenceJSON.utf8))
        #expect(presence == .presence(atHome: true))
    }

    // MARK: Significant-time events and auto-revert

    /// A sunset boundary with an offset stages, executes, and reads back
    /// with its offset; combined with a threshold condition the two AND.
    @Test func significantTimeEventStagesExecutesAndRoundTrips() async throws {
        let (fake, store, crud) = makeStore()
        let proposal = try await crud.create(.trigger, .newEventTrigger(
            homeId: "home-1", name: "Dark at dusk",
            events: [
                .significantTime(significantEvent: .sunset, offsetMinutes: 30),
                thresholdEvent,
            ],
            endEvents: [], executeOnce: false, sceneId: nil
        ))
        _ = try await store.approve(id: proposal.id)

        let graph = try await fake.snapshot()
        guard case .event(let detail)? = graph.homes.first?.triggers.first?.detail else {
            Issue.record("Expected an event trigger")
            return
        }
        #expect(detail.events.first { $0.type == "significantTime" }?.valueDescription == "sunset")
        #expect(detail.events.first { $0.type == "significantTime" }?.offsetMinutes == 30)
        #expect(detail.events.first { $0.type == "characteristic" }?.op == "<")
        #expect(detail.predicate == "current_light_level < 30")
        #expect(detail.readable)
    }

    /// Auto-revert: a duration end event stages and round-trips; HomeKit
    /// fires it N seconds after the trigger runs to restore the prior state.
    @Test func durationEndEventStagesAndRoundTrips() async throws {
        let (fake, store, crud) = makeStore()
        let proposal = try await crud.create(.trigger, .newEventTrigger(
            homeId: "home-1", name: "Five minute light",
            events: [thresholdEvent],
            endEvents: [.duration(seconds: 300)],
            executeOnce: false, sceneId: nil
        ))
        _ = try await store.approve(id: proposal.id)

        let graph = try await fake.snapshot()
        guard case .event(let detail)? = graph.homes.first?.triggers.first?.detail else {
            Issue.record("Expected an event trigger")
            return
        }
        #expect(detail.endEvents?.count == 1)
        #expect(detail.endEvents?.first?.type == "duration")
        #expect(detail.endEvents?.first?.valueDescription == "300")
        #expect(detail.readable)
    }

    /// Role rules: a duration in `events` and a significant time in
    /// `endEvents` are staging errors, named, staging nothing.
    @Test func misplacedEventKindsAreRefused() async {
        let (_, store, crud) = makeStore()
        await #expect(throws: ProposalPlanner.PlannerError.self) {
            try await crud.create(.trigger, .newEventTrigger(
                homeId: "home-1", name: "Backwards",
                events: [.duration(seconds: 300)],
                endEvents: [], executeOnce: false, sceneId: nil
            ))
        }
        await #expect(throws: ProposalPlanner.PlannerError.self) {
            try await crud.create(.trigger, .newEventTrigger(
                homeId: "home-1", name: "Backwards",
                events: [thresholdEvent],
                endEvents: [.significantTime(significantEvent: .sunset, offsetMinutes: nil)],
                executeOnce: false, sceneId: nil
            ))
        }
        #expect(await store.allProposals().isEmpty)
    }

    /// The review card shows the operator in words and the canonical
    /// serialized predicate appears in the proposal's own title parts —
    /// a human approves "Fires Hallway Sensor current_light_level is below 30".
    @Test func reviewCardRendersThresholdInWords() async throws {
        let (_, _, crud) = makeStore()
        let proposal = try await crud.create(.trigger, .newEventTrigger(
            homeId: "home-1", name: "Dark hallway",
            events: [thresholdEvent],
            endEvents: [], executeOnce: false, sceneId: nil
        ))
        let lines = proposal.card.map(\.text)
        #expect(lines.contains { $0.contains("is below 30") })
        #expect(lines.contains { $0.contains("created DISABLED") })
    }
}

extension TriggerEventSpec {
    /// The same event with any explicit equality operator dropped, so a
    /// decoded pre-W1 event compares equal to one staged fresh.
    func withoutOperator() -> TriggerEventSpec {
        guard case .characteristic(let accessoryId, let characteristic, let value, _, _, _) = self else {
            return self
        }
        return .characteristic(accessoryId: accessoryId, characteristic: characteristic, value: value, op: nil)
    }
}
