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
            let readOnly: Bool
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
    /// Automation-owned and incomplete sets are listed as read-only.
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
    /// both the plan and the apply diff read.
    static func references(to accessoryId: String, in home: HomeGraph.Home) -> AccessoryReference {
        let sceneHits = home.scenes.flatMap { scene -> [AccessoryReference.SceneHit] in
            scene.actions.compactMap { action in
                guard action.accessoryId == accessoryId else { return nil }
                return AccessoryReference.SceneHit(
                    sceneId: scene.id, sceneName: scene.name, action: action, readOnly: scene.readOnly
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
    /// Skip read-only sets and refuse migrations that cannot be validated.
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
        guard let replacement = accessory(id: replacementId, in: sourceHome) else {
            throw PlannerError.unknownAccessory(
                id: replacementId, home: sourceHome.name
            )
        }
        let found = references(to: accessoryId, in: sourceHome)
        guard !found.isEmpty else {
            throw PlannerError.noChange(
                "no exposed scene action or trigger event references “\(accessoryName(of: accessoryId, in: sourceHome) ?? accessoryId)”."
            )
        }

        let oldAccessory = accessory(id: accessoryId, in: sourceHome)
        let oldName = oldAccessory?.name ?? accessoryId
        let newName = replacement.name

        // Scene updates are deltas. Event updates replace the full event list.
        var operations: [HomeKitOperation] = []
        var entries: [ProposalDiffEntry] = []
        var card: [ProposalCardLine] = []

        for scene in sourceHome.scenes where scene.actions.contains(where: { $0.accessoryId == accessoryId }) {
            guard !scene.readOnly else { continue }
            let affected = scene.actions.filter { $0.accessoryId == accessoryId }
            let remove = affected.map { SceneActionKey(action: $0, resolvingIn: sourceHome) }
            // Add only replacements. Re-adding the unaffected members duplicates
            // actions and can make undo remove work that predates this migration.
            let newActions = try affected.map { action -> SceneActionSpec in
                guard let target = replacement.selectedService(action.characteristic, service: nil, index: nil),
                      let ref = replacement.characteristic(action.characteristic, service: target.id) else {
                    throw PlannerError.invalidInput("The replacement has no unique channel for \(action.characteristic) in “\(scene.name)”.")
                }
                guard !scene.actions.contains(where: {
                    $0.accessoryId == replacementId && $0.characteristic == action.characteristic
                }) else {
                    throw PlannerError.invalidInput("The replacement already has an action in “\(scene.name)”. Review it separately.")
                }
                return SceneActionSpec(
                    accessoryId: replacementId, service: target.id, characteristic: ref.type,
                    value: HomeKitValue(rendered: action.valueDescription, format: ref.metadata?.format)
                )
            }
            guard Set(newActions.map { [$0.service ?? "", $0.characteristic] }).count == newActions.count else {
                throw PlannerError.invalidInput("Several actions would target the same replacement channel.")
            }
            let verified = try validatedActions(newActions, home: sourceHome)
            operations.append(.setSceneActions(
                homeId: sourceHome.id, sceneId: scene.id, add: verified, remove: remove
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
            guard detail.readable, let current = RevertPlanBuilder.eventSpecs(from: detail.events) else {
                throw PlannerError.invalidInput("A referenced automation cannot be read completely.")
            }
            let newEvents = current.map { event -> TriggerEventSpec in
                switch event {
                case .characteristic(let id, let type, let value, let op, _, _) where id == accessoryId:
                    return .characteristic(accessoryId: replacementId, characteristic: type, value: value, op: op)
                case .programmableSwitch(let id, _, let index, let press) where id == accessoryId:
                    return .programmableSwitch(accessoryId: replacementId, service: nil, serviceIndex: index, press: press)
                default: return event
                }
            }
            let verified = try validatedEvents(newEvents, home: sourceHome)
            operations.append(.updateEventTrigger(
                homeId: sourceHome.id, triggerId: trigger.id,
                events: verified, endEvents: nil, recurrences: nil,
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

        let skipped = found.scenes.filter(\.readOnly)
        guard !operations.isEmpty else {
            throw PlannerError.invalidInput("Only read-only action sets reference this accessory. Review those in Apple Home.")
        }
        card.insert(.init(.plain, "Migrate “\(oldName)” → “\(newName)” · \(entries.count) changes"), at: 0)
        for hit in skipped {
            card.append(.init(.note, "Not migrated: “\(hit.sceneName)” is read-only. Review it in Apple Home."))
        }
        card.append(.init(.note, "Automation-owned and incomplete action sets are NOT migrated."))
        return Plan(
            tool: "migrate_actions",
            title: "Migrate “\(oldName)” references to “\(newName)”",
            summary: "Rewrite \(entries.count) reference\(entries.count == 1 ? "" : "s") from “\(oldName)” to “\(newName)”",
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
}
