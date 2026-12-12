import Foundation

extension ProposalPlanner {
    // MARK: - W3: Accessory migration (spec art_nM0AhJg8, W3)

    /// Every scene action and trigger event in one home that references the
    /// accessory. The read-only `migrate_actions` planning step's payload —
    /// the agent resolves what it is about to rewrite before staging.
    struct AccessoryReference: Sendable, Equatable {
        struct SceneHit: Sendable, Equatable {
            let sceneId: String
            let sceneName: String
            let action: HomeGraph.SceneAction
        }

        struct TriggerHit: Sendable, Equatable {
            let triggerId: String
            let triggerName: String
            let eventIndex: Int
            let event: HomeGraph.EventRef
        }

        let homeId: String
        let scenes: [SceneHit]
        let triggers: [TriggerHit]

        var isEmpty: Bool { scenes.isEmpty && triggers.isEmpty }

        var count: Int { scenes.count + triggers.count }
    }

    /// The read-only planning step: collect every visible-scene action and
    /// structured trigger event referencing the accessory. Stages nothing —
    /// the result rides the tool output, and the caller renders it as text.
    /// Hidden automation-only action sets are Apple-private and cannot be
    /// listed here; the tool description states that constraint plainly.
    static func planAccessoryMigration(accessoryId: String, graph: HomeGraph) throws -> AccessoryReference {
        // Find the accessory to name its home — an unknown id is an error,
        // never an empty plan.
        var homeId: String?
        for home in graph.homes where accessory(id: accessoryId, in: home) != nil {
            homeId = home.id
            break
        }
        guard let homeId, let home = graph.homes.first(where: { $0.id == homeId }) else {
            throw PlannerError.unknownAccessory(id: accessoryId, home: "any home in this graph")
        }
        return Self.references(to: accessoryId, in: home)
    }

    /// Every reference to one accessory within one home — the pure collector
    /// the plan and the apply's diff both read, so what the plan listed is
    /// exactly what the apply rewrites.
    static func references(to accessoryId: String, in home: HomeGraph.Home) -> AccessoryReference {
        let sceneHits = home.scenes.flatMap { scene -> [AccessoryReference.SceneHit] in
            scene.actions.compactMap { action in
                guard action.accessoryId == accessoryId else { return nil }
                return AccessoryReference.SceneHit(
                    sceneId: scene.id, sceneName: scene.name, action: action
                )
            }
        }
        let triggerHits = home.triggers.flatMap { trigger -> [AccessoryReference.TriggerHit] in
            guard case .event(let detail) = trigger.detail else { return [] }
            return detail.events.enumerated().compactMap { index, event in
                guard event.accessoryId == accessoryId else { return nil }
                return AccessoryReference.TriggerHit(
                    triggerId: trigger.id, triggerName: trigger.name, eventIndex: index, event: event
                )
            }
        }
        return AccessoryReference(homeId: home.id, scenes: sceneHits, triggers: triggerHits)
    }

    /// The staged apply: rewrite every reference the collector found from
    /// the old accessory to the new one, as scene updates and event-trigger
    /// updates. One proposal, full before/after on the card, undo via the
    /// ordinary RevertPlan (declarative updates revert to the prior lists).
    ///
    /// HomeClaw's constraint carries over verbatim: only visible scenes'
    /// actions and structured trigger events are rewritten — hidden
    /// automation-only action sets and unreadable (foreign) trigger parts
    /// are Apple-private and survive untouched. The card says so out loud.
    static func applyAccessoryMigration(
        accessoryId: String, replacementId: String, graph: HomeGraph
    ) throws -> Plan {
        guard accessoryId != replacementId else {
            throw PlannerError.invalidInput(
                "migrate_actions: the replacement accessory is the same as the one being replaced."
            )
        }
        // Both accessories must exist, in the same home — a migration is a
        // like-for-like swap, not a cross-home move.
        let sourceHome = try home(containing: accessoryId, in: graph)
        guard accessory(id: replacementId, in: sourceHome) != nil else {
            throw PlannerError.unknownAccessory(
                id: replacementId, home: sourceHome.name
            )
        }
        let found = references(to: accessoryId, in: sourceHome)
        guard !found.isEmpty else {
            throw PlannerError.noChange(
                "no visible scene action or readable trigger event references “\(accessoryName(of: accessoryId, in: sourceHome) ?? accessoryId)”. "
                    + "Hidden automation-only action sets are Apple-private and cannot be migrated."
            )
        }

        let oldAccessory = accessory(id: accessoryId, in: sourceHome)
        let newAccessory = accessory(id: replacementId, in: sourceHome)
        let oldName = oldAccessory?.name ?? accessoryId
        let newName = newAccessory?.name ?? replacementId

        // Rewrite: each affected scene's full action list with the old
        // accessory's rows re-pointed at the replacement; each affected
        // event trigger's full event list likewise. Values and other
        // characteristics carry over unchanged — a migration re-points
        // references, it does not re-derive them.
        var operations: [HomeKitOperation] = []
        var entries: [ProposalDiffEntry] = []
        var card: [ProposalCardLine] = [
            ProposalCardLine(
                .plain,
                "Migrate “\(oldName)” → “\(newName)”: \(found.scenes.count) scene action\(found.scenes.count == 1 ? "" : "s"), "
                    + "\(found.triggers.count) trigger event\(found.triggers.count == 1 ? "" : "s")."
            )
        ]

        for scene in sourceHome.scenes where scene.actions.contains(where: { $0.accessoryId == accessoryId }) {
            // Remove the old accessory's rows and add the re-pointed ones —
            // a re-point, not an append (leaving the old rows would grow the
            // scene and diverge the undo).
            let remove = scene.actions
                .filter { $0.accessoryId == accessoryId }
                .map { SceneActionKey(action: $0, resolvingIn: sourceHome) }
            let newActions = scene.actions.map { action -> SceneActionSpec in
                guard action.accessoryId == accessoryId else {
                    return SceneActionSpec(
                        accessoryId: action.accessoryId ?? "", service: action.service,
                        serviceIndex: action.serviceIndex,
                        characteristic: action.characteristic,
                        value: HomeKitValue(rendered: action.valueDescription)
                    )
                }
                return SceneActionSpec(
                    accessoryId: replacementId, service: action.service,
                    serviceIndex: action.serviceIndex,
                    characteristic: action.characteristic,
                    value: HomeKitValue(rendered: action.valueDescription)
                )
            }
            operations.append(.setSceneActions(
                homeId: sourceHome.id, sceneId: scene.id, add: newActions, remove: remove
            ))
            for action in scene.actions where action.accessoryId == accessoryId {
                entries.append(ProposalDiffEntry(
                    object: ProposalObjectRef(kind: .scene, id: scene.id, name: scene.name),
                    op: .update,
                    before: "\(oldName): \(action.characteristic) → \(action.valueDescription)",
                    after: "\(newName): \(action.characteristic) → \(action.valueDescription)"
                ))
                card.append(ProposalCardLine(
                    .plain,
                    "Scene “\(scene.name)”: \(oldName) \(action.characteristic) → \(action.valueDescription) now runs on “\(newName)”"
                ))
            }
        }

        for trigger in sourceHome.triggers {
            guard case .event(let detail) = trigger.detail,
                detail.events.contains(where: { $0.accessoryId == accessoryId })
            else { continue }
            let newEvents: [TriggerEventSpec] = detail.events.map { ref in
                guard ref.accessoryId == accessoryId else {
                    return Self.spec(from: ref)
                }
                return Self.spec(from: ref, re_pointedTo: replacementId)
            }
            operations.append(.updateEventTrigger(
                homeId: sourceHome.id, triggerId: trigger.id,
                events: newEvents, endEvents: nil, recurrences: nil,
                executeOnce: nil, sceneId: nil
            ))
            for (index, ref) in detail.events.enumerated() where ref.accessoryId == accessoryId {
                entries.append(ProposalDiffEntry(
                    object: ProposalObjectRef(kind: .trigger, id: trigger.id, name: trigger.name),
                    op: .update,
                    before: describe(event: ref, accessoryName: oldName),
                    after: describe(event: ref, accessoryName: newName)
                ))
                card.append(ProposalCardLine(
                    .plain,
                    "Trigger “\(trigger.name)” event \(index + 1): watched “\(oldName)”, now watches “\(newName)”"
                ))
            }
        }

        // The constraint, stated plainly — HomeClaw's, carried over. A
        // migration that claimed completeness over Apple-private state
        // would be lying by omission.
        card.append(ProposalCardLine(
            .note,
            "⚠ Visible scenes and readable trigger events only. Hidden automation-only action sets are Apple-private and are NOT migrated — re-point those in the Home app. Unreadable (foreign) trigger parts are left untouched."
        ))
        card.append(ProposalCardLine(
            .note, "⚠ Undo restores the originals — stage it after approving this (create(kind: \"undo\"))."
        ))

        return Plan(
            tool: "migrate_actions",
            title: "Migrate “\(oldName)” references to “\(newName)”",
            summary: "Rewrite \(found.count) reference\(found.count == 1 ? "" : "s") from “\(oldName)” to “\(newName)”",
            isDestructive: true,
            operations: operations,
            entries: entries,
            card: card
        )
    }

    /// The home containing the accessory, or an unknown-accessory error.
    private static func home(containing accessoryId: String, in graph: HomeGraph) throws -> HomeGraph.Home {
        for home in graph.homes where accessory(id: accessoryId, in: home) != nil {
            return home
        }
        throw PlannerError.invalidInput(
            "No accessory with id \(accessoryId). Accessory ids come from get_rooms."
        )
    }

    /// A graph event ref as the spec a declarative update re-stages — the
    /// same reverse mapping `RevertPlanBuilder.eventSpecs` runs, minus the
    /// unknown-kind bail (a migration only rewrites readable events).
    private static func spec(from ref: HomeGraph.EventRef, re_pointedTo replacementId: String? = nil) -> TriggerEventSpec {
        let accessoryId = replacementId ?? ref.accessoryId
        switch ref.type {
        case "presence":
            return .presence(atHome: ref.valueDescription == "atHome")
        case TriggerEventSpec.significantTimeKind:
            let kind = SignificantTimeEventKind(rawValue: ref.valueDescription ?? "") ?? .sunset
            return .significantTime(significantEvent: kind, offsetMinutes: ref.offsetMinutes)
        case TriggerEventSpec.durationKind:
            return .duration(seconds: Int(ref.valueDescription ?? "0") ?? 0)
        case TriggerEventSpec.programmableSwitchKind:
            let raw = ref.valueDescription.flatMap(Int.init) ?? 0
            return .programmableSwitch(
                accessoryId: accessoryId ?? "", service: nil,
                serviceIndex: ref.serviceIndex,
                press: TriggerEventSpec.press(forEventValue: raw) ?? .single
            )
        default:
            // Characteristic events — the overwhelmingly common shape.
            let op = ref.op.flatMap(TriggerOperator.init(rawValue:))
            return .characteristic(
                accessoryId: accessoryId ?? "", characteristic: ref.characteristicType ?? "",
                value: ref.valueDescription.map { HomeKitValue(rendered: $0) },
                op: op == .equal ? nil : op
            )
        }
    }
}
