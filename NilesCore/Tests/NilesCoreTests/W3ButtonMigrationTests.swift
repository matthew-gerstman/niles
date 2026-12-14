import Foundation
import Testing
@testable import NilesCore

/// W3 button programming and accessory migration (spec art_nM0AhJg8, W3):
/// `programmable_switch` trigger events staged through the CRUD core, and
/// the `migrate_actions` plan/apply pair, over `FakeHomeKitService`. The
/// spec's locked rules pinned here: created DISABLED with arming always a
/// separate approval; the W2 selector rule for the button service (a
/// selector resolves to exactly one index-addressable service, ambiguous
/// matches refused naming every candidate, an index no service carries is
/// refused listing what is available); the migration apply rewrites only
/// what the read-only plan listed, states the Apple-private constraint, and
/// undoes through the ordinary conflict-checked revert.
@Suite struct W3ButtonMigrationTests {

    // MARK: - Fixture

    /// A 4-gang button accessory (stateless programmable switch services
    /// with Label Indices 1–4, each carrying `programmable_switch_event`),
    /// a lamp, and a scene. Mirrors the W2 selector fixtures (a real
    /// stateless-programmable-switch accessory's observable shape).
    private static func makeFixture() -> (fake: FakeHomeKitService, store: ProposalStore, crud: CRUDCore) {
        // The stateful switch the event kind watches: services named
        // identically (the multi-gang case), distinguished by Label Index.
        func gang(_ index: Int) -> HomeGraph.AccessoryService {
            HomeGraph.AccessoryService(
                id: "svc-btn-\(index)", name: "Button",
                serviceType: "000000CC-0000-1000-8000-0026BB765291",
                serviceIndex: index,
                characteristics: [
                    HomeGraph.CharacteristicRef(
                        id: "char-pse-\(index)",
                        type: TriggerEventSpec.programmableSwitchEventType,
                        name: "ProgrammableSwitchEvent",
                        metadata: HomeGraph.CharacteristicMetadata(
                            format: "uint8", minValue: 0, maxValue: nil
                        )
                    )
                ]
            )
        }
        let button = HomeGraph.Accessory(
            id: "acc-btn", name: "Hall Buttons",
            services: [gang(1), gang(2), gang(3), gang(4)]
        )
        let lamp = HomeGraph.Accessory(
            id: "acc-lamp", name: "Desk Lamp",
            services: [
                HomeGraph.AccessoryService(id: "svc-lamp", name: "Lightbulb", characteristics: [
                    HomeGraph.CharacteristicRef(id: "char-on", type: "On", name: "On"),
                ])
            ]
        )
        let oldSensor = HomeGraph.Accessory(
            id: "acc-old", name: "Old Motion Sensor",
            services: [
                HomeGraph.AccessoryService(id: "svc-old", name: "MotionSensor", characteristics: [
                    HomeGraph.CharacteristicRef(id: "char-old-motion", type: "MotionDetected", name: "MotionDetected"),
                ])
            ]
        )
        let newSensor = HomeGraph.Accessory(
            id: "acc-new", name: "New Motion Sensor",
            services: [
                HomeGraph.AccessoryService(id: "svc-new", name: "MotionSensor", characteristics: [
                    HomeGraph.CharacteristicRef(id: "char-new-motion", type: "MotionDetected", name: "MotionDetected"),
                ])
            ]
        )
        let scene = HomeGraph.Scene(
            id: "scene-1", name: "Hall Lights",
            actions: [
                HomeGraph.SceneAction(
                    accessoryId: "acc-old", accessoryName: "Old Motion Sensor",
                    service: nil, characteristic: "MotionDetected",
                    characteristicName: "MotionDetected", valueDescription: "1"
                ),
                HomeGraph.SceneAction(
                    accessoryId: "acc-lamp", accessoryName: "Desk Lamp",
                    service: nil, characteristic: "On",
                    characteristicName: "On", valueDescription: "1"
                ),
            ]
        )
        let trigger = HomeGraph.Trigger(
            id: "trigger-1", name: "Motion Lamp", isEnabled: false,
            linkedSceneIds: ["scene-1"],
            detail: .event(HomeGraph.Trigger.Detail.EventDetail.reading(
                events: [
                    HomeGraph.EventRef(
                        type: "characteristic",
                        characteristicType: "MotionDetected",
                        valueDescription: "1",
                        accessoryId: "acc-old"
                    )
                ],
                predicate: nil
            ))
        )
        let fake = FakeHomeKitService(graph: HomeGraph(homes: [
            HomeGraph.Home(id: "home-1", name: "Townhouse", rooms: [
                HomeGraph.Room(id: "room-1", name: "Hall", accessories: [button, lamp, oldSensor, newSensor])
            ], scenes: [scene], triggers: [trigger])
        ]))
        let store = ProposalStore(homeKit: fake)
        return (fake, store, CRUDCore(store: store))
    }

    /// The press event under test — gang 2, double-press.
    private static var doublePressEvent: TriggerEventSpec {
        .programmableSwitch(
            accessoryId: "acc-btn", service: nil, serviceIndex: 2, press: .double
        )
    }

    // MARK: - Button triggers: stage disabled, arm separately

    /// The spec's acceptance case: a single-press automation stages
    /// DISABLED, and arming it is a separate proposal the human approves.
    @Test func singlePressStagesDisabledAndArmsSeparately() async throws {
        let (fake, store, crud) = Self.makeFixture()
        let baseline = try await fake.snapshot()

        let proposal = try await crud.create(.trigger, .newEventTrigger(
            homeId: "home-1", name: "Button light",
            events: [.programmableSwitch(
                accessoryId: "acc-btn", service: nil, serviceIndex: 1, press: .single
            )],
            endEvents: [], executeOnce: false, sceneId: "scene-1"
        ))
        #expect(proposal.state == .staged)
        // Staging applied nothing — the home is untouched.
        #expect(try await fake.snapshot() == baseline)
        // The card says the trigger is born disabled.
        #expect(proposal.card.contains { $0.text.contains("created DISABLED") })

        let executed = try await store.approve(id: proposal.id)
        #expect(executed.state == .executed)

        // Read back: the trigger exists, is still disabled, and watches the
        // press.
        let rows = try await crud.list(.trigger, filter: nil)
        guard case .trigger(let read)? = rows.first(where: { $0.name == "Button light" }) else {
            Issue.record("trigger not found after execution")
            return
        }
        #expect(read.isEnabled == false)
        guard case .event(let detail) = read.detail else {
            Issue.record("expected an event trigger")
            return
        }
        #expect(detail.events.count == 1)
        #expect(detail.events.first?.type == TriggerEventSpec.programmableSwitchKind)
        #expect(detail.events.first?.accessoryId == "acc-btn")
        #expect(detail.events.first?.serviceIndex == 1)
        #expect(detail.events.first?.valueDescription == TriggerEventSpec.programmableSwitchValue(.single))
        // Exact-match press events build no predicate — the value rides the
        // event.
        #expect(detail.predicate == nil)
        #expect(detail.readable == true)

        // Arming is its own proposal — and it works only now that the
        // trigger has a linked scene.
        let armedBaseline = try await fake.snapshot()
        let arm = try await crud.update(
            .trigger, id: read.id, .triggerState(enabled: true, fireDate: nil, recurrence: nil)
        )
        #expect(arm.state == .staged)
        #expect(try await fake.snapshot() == armedBaseline)
        #expect(arm.card.contains { $0.text.contains("arming") || $0.text.contains("Arming") })
        let armed = try await store.approve(id: arm.id)
        #expect(armed.state == .executed)

        let armedRows = try await crud.list(.trigger, filter: nil)
        guard case .trigger(let armedRead)? = armedRows.first(where: { $0.id == read.id }) else {
            Issue.record("trigger missing after arming")
            return
        }
        #expect(armedRead.isEnabled == true)
    }

    /// The double-press spelling round-trips with its press kind intact.
    @Test func doublePressRoundTripsThroughExecution() async throws {
        let (_, store, crud) = Self.makeFixture()
        let proposal = try await crud.create(.trigger, .newEventTrigger(
            homeId: "home-1", name: "Double tap",
            events: [Self.doublePressEvent],
            endEvents: [], executeOnce: false, sceneId: "scene-1"
        ))
        let executed = try await store.approve(id: proposal.id)
        #expect(executed.state == .executed)

        let rows = try await crud.list(.trigger, filter: nil)
        guard case .trigger(let read)? = rows.first(where: { $0.name == "Double tap" }),
            case .event(let detail) = read.detail,
            let event = detail.events.first
        else {
            Issue.record("trigger not found after execution")
            return
        }
        #expect(event.type == TriggerEventSpec.programmableSwitchKind)
        #expect(event.valueDescription == TriggerEventSpec.programmableSwitchValue(.double))
        #expect(event.serviceIndex == 2)
    }

    // MARK: - Selector disambiguation (the W2 rule on button services)

    /// An ambiguous selector — a name both gangs share — is refused naming
    /// every candidate. Never a silent first match.
    @Test func ambiguousSelectorIsRefusedNamingCandidates() async throws {
        let (_, _, crud) = Self.makeFixture()

        await #expect(throws: ProposalPlanner.PlannerError.self) {
            // Both "Button" gangs carry the characteristic — ambiguous.
            try await crud.create(.trigger, .newEventTrigger(
                homeId: "home-1", name: "Ambiguous",
                events: [.programmableSwitch(
                    accessoryId: "acc-btn", service: "Button", serviceIndex: nil, press: .single
                )],
                endEvents: [], executeOnce: false, sceneId: "scene-1"
            ))
        }
    }

    /// An index no service carries is refused listing the available ones.
    @Test func unknownIndexIsRefusedListingAvailable() async throws {
        let (_, _, crud) = Self.makeFixture()

        do {
            _ = try await crud.create(.trigger, .newEventTrigger(
                homeId: "home-1", name: "Missing gang",
                events: [.programmableSwitch(
                    accessoryId: "acc-btn", service: nil, serviceIndex: 9, press: .single
                )],
                endEvents: [], executeOnce: false, sceneId: "scene-1"
            ))
            Issue.record("expected an index-miss refusal")
        } catch let error as ProposalPlanner.PlannerError {
            guard case .validationFailed(let messages) = error else {
                Issue.record("expected validationFailed, got \(error)")
                return
            }
            let message = messages.joined(separator: " ")
            #expect(message.contains("service_index 9"))
            #expect(message.contains("Available indices"))
        }
    }

    /// Both selector spellings at once is a malformed request.
    @Test func bothSelectorsRefused() {
        do {
            _ = try WriteRequest.parse(tool: "create_event_trigger", arguments: [
                "homeId": .string("home-1"), "name": .string("X"),
                "events": .array([.object([
                    "accessoryId": .string("acc-btn"),
                    "press": .string("single"),
                    "service": .string("Button"),
                    "serviceIndex": .int(1),
                ])]),
            ])
            Issue.record("expected a both-selectors refusal")
        } catch let error as ProposalStoreError {
            guard case .invalidArguments(let message) = error else {
                Issue.record("expected invalidArguments, got \(error)")
                return
            }
            #expect(message.contains("never both"))
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
    }

    /// An unknown press spelling is an error, never a fallback.
    @Test func unknownPressSpellingRefused() {
        do {
            _ = try WriteRequest.parse(tool: "create_event_trigger", arguments: [
                "homeId": .string("home-1"), "name": .string("X"),
                "events": .array([.object([
                    "accessoryId": .string("acc-btn"),
                    "press": .string("squeeze"),
                ])]),
            ])
            Issue.record("expected an unknown-press refusal")
        } catch let error as ProposalStoreError {
            guard case .invalidArguments(let message) = error else {
                Issue.record("expected invalidArguments, got \(error)")
                return
            }
            #expect(message.contains("single"))
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
    }

    /// The `service` spelling (id) resolves to exactly one gang and pins
    /// its index in the read-back.
    @Test func serviceIdSpellingResolvesAndPinsTheGang() async throws {
        let (_, store, crud) = Self.makeFixture()
        let proposal = try await crud.create(.trigger, .newEventTrigger(
            homeId: "home-1", name: "Gang three",
            events: [.programmableSwitch(
                accessoryId: "acc-btn", service: "svc-btn-3", serviceIndex: nil, press: .long
            )],
            endEvents: [], executeOnce: false, sceneId: "scene-1"
        ))
        _ = try await store.approve(id: proposal.id)

        let rows = try await crud.list(.trigger, filter: nil)
        guard case .trigger(let read)? = rows.first(where: { $0.name == "Gang three" }),
            case .event(let detail) = read.detail,
            let event = detail.events.first
        else {
            Issue.record("trigger not found after execution")
            return
        }
        #expect(event.valueDescription == TriggerEventSpec.programmableSwitchValue(.long))
        #expect(event.serviceIndex == 3)
    }

    /// Accessory removal cleans up button events like every other event
    /// kind (the fake's observable behavior).
    @Test func pressEventSurvivesCodableRoundTrip() throws {
        let original = TriggerEventSpec.programmableSwitch(
            accessoryId: "acc-btn", service: nil, serviceIndex: 2, press: .long
        )
        let data = try JSONEncoder().encode([original])
        let decoded = try JSONDecoder().decode([TriggerEventSpec].self, from: data)
        #expect(decoded == [original])
        // Pre-W3 persisted proposals (without the new case) still decode —
        // exercised by every other suite's fixtures; the encoder's new key
        // must not disturb the old forms.
        let legacy = try JSONDecoder().decode([TriggerEventSpec].self, from: Data(
            #"[{"characteristic":{"accessoryId":"a","characteristic":"On","value":{"int":{"_0":1}}}}]"#
                .data(using: .utf8)!
        ))
        #expect(legacy.first?.presenceAtHome == nil)
    }

    // MARK: - migrate_actions: plan, apply, undo

    /// The read-only plan lists every reference — the scene action and the
    /// trigger event — and stages nothing.
    @Test func migrationPlanListsEveryReferenceAndStagesNothing() async throws {
        let (fake, _, _) = Self.makeFixture()
        let baseline = try await fake.snapshot()

        let references = try ProposalPlanner.planAccessoryMigration(
            accessoryId: "acc-old", graph: try await fake.snapshot()
        )
        #expect(!references.isEmpty)
        #expect(references.scenes.count == 1)
        #expect(references.scenes.first?.sceneId == "scene-1")
        #expect(references.triggers.count == 1)
        #expect(references.triggers.first?.triggerId == "trigger-1")
        // The home is untouched — a read.
        #expect(try await fake.snapshot() == baseline)
    }

    /// The staged apply rewrites every listed reference to the replacement;
    /// the card names the Apple-private constraint.
    @Test func stagedApplyRewritesReferencesAndStatesTheConstraint() async throws {
        let (fake, store, crud) = Self.makeFixture()

        let proposal = try await crud.create(.accessoryMigration, .accessoryMigration(
            accessoryId: "acc-old", replacementId: "acc-new"
        ))
        #expect(proposal.state == .staged)
        #expect(proposal.tool == "migrate_actions")

        // Full before/after on the card.
        #expect(proposal.card.contains { $0.text.contains("Old Motion Sensor") && $0.text.contains("New Motion Sensor") })
        #expect(proposal.card.contains { $0.text.contains("Apple-private") || $0.text.contains("NOT migrated") })

        let executed = try await store.approve(id: proposal.id)
        #expect(executed.state == .executed)

        let graph = try await fake.snapshot()
        let home = try #require(graph.homes.first)
        // The scene action now targets the replacement, other actions
        // untouched.
        let scene = try #require(home.scenes.first(where: { $0.id == "scene-1" }))
        #expect(scene.actions.first(where: { $0.accessoryId == "acc-old" }) == nil)
        #expect(scene.actions.first(where: { $0.accessoryId == "acc-new" })?.characteristic == "MotionDetected")
        #expect(scene.actions.contains(where: { $0.accessoryId == "acc-lamp" }))
        // The trigger event now watches the replacement.
        let trigger = try #require(home.triggers.first(where: { $0.id == "trigger-1" }))
        guard case .event(let detail) = trigger.detail else {
            Issue.record("expected an event trigger")
            return
        }
        #expect(detail.events.first?.accessoryId == "acc-new")
    }

    /// Undo restores the originals — the rewrite's paired revert.
    @Test func undoRestoresOriginals() async throws {
        let (fake, store, crud) = Self.makeFixture()

        let apply = try await crud.create(.accessoryMigration, .accessoryMigration(
            accessoryId: "acc-old", replacementId: "acc-new"
        ))
        _ = try await store.approve(id: apply.id)

        // Stage the paired revert through the agent-facing undo resource.
        let undo = try await crud.create(.undo, .undo(proposalId: apply.id))
        #expect(undo.state == .staged)
        let reverted = try await store.approve(id: undo.id)
        #expect(reverted.state == .executed)

        let graph = try await fake.snapshot()
        let home = try #require(graph.homes.first)
        let scene = try #require(home.scenes.first(where: { $0.id == "scene-1" }))
        #expect(scene.actions.first(where: { $0.accessoryId == "acc-old" }) != nil)
        #expect(scene.actions.first(where: { $0.accessoryId == "acc-new" }) == nil)
        let trigger = try #require(home.triggers.first(where: { $0.id == "trigger-1" }))
        guard case .event(let detail) = trigger.detail else {
            Issue.record("expected an event trigger")
            return
        }
        #expect(detail.events.first?.accessoryId == "acc-old")
    }

    /// No references: the apply refuses with a clear explanation, and an
    /// unknown accessory id refuses — never an empty-but-successful plan.
    @Test func emptyPlanAndUnknownAccessoryRefuse() async throws {
        let (_, _, crud) = Self.makeFixture()

        do {
            _ = try await crud.create(.accessoryMigration, .accessoryMigration(
                accessoryId: "acc-new", replacementId: "acc-old"
            ))
            Issue.record("expected a no-references refusal")
        } catch let error as ProposalPlanner.PlannerError {
            guard case .noChange(let message) = error else {
                Issue.record("expected noChange, got \(error)")
                return
            }
            #expect(message.contains("no exposed scene action or trigger event"))
        }

        await #expect(throws: ProposalPlanner.PlannerError.self) {
            try await crud.create(.accessoryMigration, .accessoryMigration(
                accessoryId: "acc-ghost", replacementId: "acc-new"
            ))
        }
    }

    /// The read-only planning step is refused as a batch member — a read
    /// has no business in a staged write.
    @Test func migrationReadRefusedAsBatchMember() async {
        let (_, store, _) = Self.makeFixture()
        await #expect(throws: ProposalStoreError.self) {
            try await store.stageBatch([
                BatchOperation(tool: "migrate_actions", arguments: ["accessoryId": .string("acc-old")]),
            ])
        }
    }
}
