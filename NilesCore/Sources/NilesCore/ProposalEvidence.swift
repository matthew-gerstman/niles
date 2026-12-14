import Foundation

/// Builds read-back evidence from the home graph AFTER an approved proposal
/// executes (spec: "read-back evidence after execution"). Pure over the
/// graph: the store snapshots the post-execution state and hands it here,
/// and every planned change yields one entry whose `confirmed` flag is
/// computed from what the graph actually shows.
public enum ProposalEvidenceCollector {

    /// One evidence entry per operation, in execution order. `createdIds`
    /// carries the id `perform` returned for each operation (nil for pure
    /// mutations or operations that never ran): a created room, scene,
    /// service group, or trigger is then matched by id, so a same-named
    /// pre-existing object cannot false-confirm a creation. Name matching
    /// is only the fallback when no created id is known.
    ///
    /// `ranFlags` carries the executor's per-entry applied marker — one Bool
    /// per operation, true when its `perform` returned. Graph-only read-back
    /// cannot distinguish executed from never-attempted (an "accessory still
    /// present" claim reads confirmed either way), so a forward-only abort
    /// is re-stamped here: entries after the first unrun flag were never
    /// attempted and read not-run; the failing entry keeps its real
    /// read-back but confirms false, with the HomeKit error (`failureMessage`)
    /// appended so the abort is on the row, not only on the card's error line.
    public static func collect(
        operations: [HomeKitOperation], createdIds: [String?], graph: HomeGraph,
        ranFlags: [Bool]? = nil, failureMessage: String? = nil,
        webhooks: [WebhookConfiguration] = []
    ) -> [ProposalEvidence] {
        let ids = createdIds.count == operations.count
            ? createdIds
            : Array(repeating: nil as String?, count: operations.count)
        let flags = ranFlags?.count == operations.count ? ranFlags! : nil
        let evidence = operations.enumerated().map { batchIndex, operation in
            collect(
                operation: operation, createdId: ids[batchIndex],
                batch: operations, batchIndex: batchIndex, graph: graph, webhooks: webhooks
            )
        }
        guard let flags, let failureIndex = flags.firstIndex(of: false) else {
            return evidence
        }
        return evidence.enumerated().map { index, item in
            guard index >= failureIndex else { return item }
            if index == failureIndex {
                // The entry HomeKit rejected: write_failed, whatever the
                // graph read back (a device may still apply a write it
                // reported an error for — the error is the verdict).
                guard let failureMessage else { return item }
                return ProposalEvidence(
                    claim: item.claim,
                    observed: "\(item.observed) — HomeKit reported: \(failureMessage)",
                    verification: .writeFailed
                )
            }
            return ProposalEvidence(
                claim: item.claim,
                observed: "Not run — the batch aborted at operation \(failureIndex + 1), "
                    + "and forward-only execution never attempted this entry.",
                confirmed: false,
                notRun: true
            )
        }
    }

    private static func collect(
        operation: HomeKitOperation, createdId: String?,
        batch: [HomeKitOperation], batchIndex: Int, graph: HomeGraph,
        webhooks: [WebhookConfiguration] = []
    ) -> ProposalEvidence {
        switch operation {
        case .addRoom(let homeID, let name):
            let rooms = graph.homes.first(where: { $0.id == homeID })?.rooms ?? []
            let room = rooms.first { row in createdId.map { row.id == $0 } ?? (row.name == name) }
            let noun = room.map { $0.accessories.count == 1 ? "accessory" : "accessories" } ?? ""
            return ProposalEvidence(
                claim: "Room “\(name)” exists",
                observed: room.map { "Room “\($0.name)” contains \($0.accessories.count) \(noun)" }
                    ?? "Room “\(name)” not found after execution",
                confirmed: room?.name == name
            )

        case .renameRoom(_, let roomId, let to):
            let room = graph.homes.flatMap(\.rooms).first { $0.id == roomId }
            return ProposalEvidence(
                claim: renameClaim(kind: "Room", resolved: room?.name, id: roomId, to: to),
                observed: room.map { "Room now named “\($0.name)”" }
                    ?? "Room \(roomId) not found after execution",
                confirmed: room?.name == to
            )

        case .removeRoom(_, let roomId):
            let stillPresent = contains(roomId, in: graph.homes.flatMap(\.rooms).map(\.id))
            let label = subject("Room", roomName(roomId, graph: graph), roomId)
            return ProposalEvidence(
                claim: "\(label) is deleted",
                observed: stillPresent
                    ? "\(label) still present — delete did not take effect"
                    : "No room with id \(roomId) remains",
                confirmed: !stillPresent
            )

        case .setZoneRooms(_, let zoneId, let addRoomIds, let removeRoomIds):
            guard let zone = graph.homes.flatMap(\.zones).first(where: { $0.id == zoneId }) else {
                return ProposalEvidence(
                    claim: subject("Zone", zoneName(zoneId, graph: graph), zoneId) + " membership updated",
                    observed: Self.missingZoneObservation(zoneId: zoneId, batch: batch, batchIndex: batchIndex),
                    confirmed: false
                )
            }
            let memberNames = zone.roomIds.map { roomName($0, graph: graph) ?? $0 }
            var observed = "Zone “\(zone.name)” now contains \(zone.roomIds.count) room\(zone.roomIds.count == 1 ? "" : "s")"
            if let firstAdded = addRoomIds.first {
                observed += ", including “\(roomName(firstAdded, graph: graph) ?? firstAdded)”"
            }
            if !memberNames.isEmpty {
                observed += ": \(memberNames.joined(separator: ", "))"
            }
            let confirmed = addRoomIds.allSatisfy(zone.roomIds.contains)
                && removeRoomIds.allSatisfy { !zone.roomIds.contains($0) }
            return ProposalEvidence(
                claim: subject("Zone", zoneName(zoneId, graph: graph), zoneId) + " membership updated",
                observed: observed, confirmed: confirmed
            )

        case .createZone(let homeID, let name):
            let zones = graph.homes.first(where: { $0.id == homeID })?.zones ?? []
            let zone = zones.first { row in createdId.map { row.id == $0 } ?? (row.name == name) }
            if zone == nil, let createdId, Self.removedLaterInBatch(createdId, after: batchIndex, in: batch) {
                return ProposalEvidence(
                    claim: "Zone \(createdId) exists",
                    observed: Self.missingZoneObservation(zoneId: createdId, batch: batch, batchIndex: batchIndex),
                    confirmed: false
                )
            }
            return ProposalEvidence(
                claim: "Zone “\(name)” exists",
                observed: zone.map {
                    "Zone “\($0.name)” contains \($0.roomIds.count) room\($0.roomIds.count == 1 ? "" : "s")"
                } ?? "Zone “\(name)” not found after execution",
                confirmed: zone != nil
            )

        case .renameZone(_, let zoneId, let to):
            let zone = graph.homes.flatMap(\.zones).first { $0.id == zoneId }
            if zone == nil, Self.removedLaterInBatch(zoneId, after: batchIndex, in: batch) {
                return ProposalEvidence(
                    claim: renameClaim(kind: "Zone", resolved: zone?.name, id: zoneId, to: to),
                    observed: Self.missingZoneObservation(zoneId: zoneId, batch: batch, batchIndex: batchIndex),
                    confirmed: false
                )
            }
            return ProposalEvidence(
                claim: renameClaim(kind: "Zone", resolved: zone?.name, id: zoneId, to: to),
                observed: zone.map { "Zone now named “\($0.name)”" }
                    ?? "Zone \(zoneId) not found after execution",
                confirmed: zone?.name == to
            )

        case .removeZone(_, let zoneId):
            let stillPresent = contains(zoneId, in: graph.homes.flatMap(\.zones).map(\.id))
            let roomsStillThere = graph.homes.flatMap(\.rooms).count
            let label = subject("Zone", zoneName(zoneId, graph: graph), zoneId)
            return ProposalEvidence(
                claim: "\(label) is deleted, rooms preserved",
                observed: stillPresent
                    ? "\(label) still present — delete did not take effect"
                    : "No zone with id \(zoneId) remains; \(roomsStillThere) room\(roomsStillThere == 1 ? "" : "s") untouched",
                confirmed: !stillPresent
            )

        case .addActionSet(let homeID, let name, let actions):
            let scenes = graph.homes.first(where: { $0.id == homeID })?.scenes ?? []
            let scene = scenes.first { row in createdId.map { row.id == $0 } ?? (row.name == name) }
            let noun = scene.map { $0.actions.count == 1 ? "action" : "actions" } ?? ""
            return ProposalEvidence(
                claim: "Scene “\(name)” exists",
                observed: scene.map { "Scene “\($0.name)” holds \($0.actions.count) \(noun)" }
                    ?? "Scene “\(name)” not found after execution",
                confirmed: scene.map { row in
                    guard let home = graph.homes.first(where: { $0.id == homeID }) else { return false }
                    let actual = row.actions.map { SceneActionKey(action: $0, resolvingIn: home) }
                    let expected = actions.map { SceneActionKey(spec: $0, resolvingIn: home) }
                    return row.name == name && actual.count == expected.count && Set(actual) == Set(expected)
                } ?? false
            )

        case .setSceneActions(_, let sceneId, let add, let remove):
            guard let scene = graph.homes.flatMap(\.scenes).first(where: { $0.id == sceneId }) else {
                return ProposalEvidence(
                    claim: subject("Scene", sceneName(sceneId, graph: graph), sceneId) + " actions updated",
                    observed: "Scene \(sceneId) not found after execution",
                    confirmed: false
                )
            }
            guard let home = graph.homes.first(where: { $0.scenes.contains { $0.id == sceneId } }) else {
                return ProposalEvidence(
                    claim: subject("Scene", scene.name, sceneId) + " actions updated",
                    observed: "Scene \(sceneId) not found after execution",
                    confirmed: false
                )
            }
            // The read-back confirms through the same canonical rule the diff
            // ran — accessory id or name, service gang by resolved id,
            // characteristic by type UUID or friendly name, value by magnitude.
            let current = scene.actions.map { SceneActionKey(action: $0, resolvingIn: home) }
            let confirmed = add.allSatisfy { spec in current.contains(SceneActionKey(spec: spec, resolvingIn: home)) }
                && remove.allSatisfy { key in !current.contains(key) }
            let noun = scene.actions.count == 1 ? "action" : "actions"
            return ProposalEvidence(
                claim: subject("Scene", sceneName(sceneId, graph: graph), sceneId) + " actions updated",
                observed: "Scene “\(scene.name)” now holds \(scene.actions.count) \(noun)",
                confirmed: confirmed
            )

        case .renameActionSet(_, let sceneId, let to):
            let scene = graph.homes.flatMap(\.scenes).first { $0.id == sceneId }
            return ProposalEvidence(
                claim: renameClaim(kind: "Scene", resolved: scene?.name, id: sceneId, to: to),
                observed: scene.map { "Scene now named “\($0.name)”" }
                    ?? "Scene \(sceneId) not found after execution",
                confirmed: scene?.name == to
            )

        case .removeActionSet(_, let sceneId):
            let stillPresent = contains(sceneId, in: graph.homes.flatMap(\.scenes).map(\.id))
            let danglingLinks = graph.homes.flatMap(\.triggers).filter { $0.linkedSceneIds.contains(sceneId) }
            let label = subject("Scene", sceneName(sceneId, graph: graph), sceneId)
            var observed = stillPresent
                ? "\(label) still present — delete did not take effect"
                : "No scene with id \(sceneId) remains"
            if !danglingLinks.isEmpty {
                let names = danglingLinks.map(\.name).joined(separator: ", ")
                observed += "; triggers still referencing it: \(names)"
            }
            return ProposalEvidence(
                claim: "\(label) is deleted",
                observed: observed,
                confirmed: !stillPresent
            )

        case .executeActionSet(_, let sceneId):
            // Execution has no graph-observable signature until
            // lastExecutionDate lands (read-depth group); the honest
            // read-back is that the scene exists and HomeKit accepted the
            // run — not a claim the devices moved.
            guard let scene = graph.homes.flatMap(\.scenes).first(where: { $0.id == sceneId }) else {
                return ProposalEvidence(
                    claim: subject("Scene", sceneName(sceneId, graph: graph), sceneId) + " ran",
                    observed: "Scene \(sceneId) not found after execution",
                    confirmed: false
                )
            }
            let noun = scene.actions.count == 1 ? "action" : "actions"
            return ProposalEvidence(
                claim: subject("Scene", sceneName(sceneId, graph: graph), sceneId) + " ran",
                observed: "HomeKit accepted the run — scene “\(scene.name)” is present with \(scene.actions.count) \(noun)",
                confirmed: true
            )

        case .addServiceGroup(let homeID, let name, let serviceIds):
            let groups = graph.homes.first(where: { $0.id == homeID })?.serviceGroups ?? []
            let group = groups.first { row in createdId.map { row.id == $0 } ?? (row.name == name) }
            let noun = group.map { $0.services.count == 1 ? "service" : "services" } ?? ""
            let expected = serviceIds.isEmpty ? "" : " — expected \(serviceIds.count) \(serviceIds.count == 1 ? "member" : "members")"
            return ProposalEvidence(
                claim: "Service group “\(name)” exists",
                observed: group.map { "Group “\($0.name)” holds \($0.services.count) \(noun)\(expected)" }
                    ?? "Service group “\(name)” not found after execution",
                confirmed: group?.name == name && group.map { Set($0.services.map(\.id)) == Set(serviceIds) } == true
            )

        case .setServiceGroupMembers(_, let groupId, let addServiceIds, let removeServiceIds):
            guard let group = graph.homes.flatMap(\.serviceGroups).first(where: { $0.id == groupId }) else {
                return ProposalEvidence(
                    claim: subject("Service group", serviceGroupName(groupId, graph: graph), groupId) + " membership updated",
                    observed: "Service group \(groupId) not found after execution",
                    confirmed: false
                )
            }
            let current = group.services.map(\.id)
            let confirmed = addServiceIds.allSatisfy(current.contains)
                && removeServiceIds.allSatisfy { !current.contains($0) }
            var observed = "Group “\(group.name)” now holds \(group.services.count) service\(group.services.count == 1 ? "" : "s")"
            let names = group.services.map(\.name)
            if !names.isEmpty {
                observed += ": \(names.joined(separator: ", "))"
            }
            return ProposalEvidence(
                claim: subject("Service group", serviceGroupName(groupId, graph: graph), groupId) + " membership updated",
                observed: observed,
                confirmed: confirmed
            )

        case .renameServiceGroup(_, let groupId, let to):
            let group = graph.homes.flatMap(\.serviceGroups).first { $0.id == groupId }
            return ProposalEvidence(
                claim: renameClaim(kind: "Service group", resolved: group?.name, id: groupId, to: to),
                observed: group.map { "Group now named “\($0.name)”" }
                    ?? "Service group \(groupId) not found after execution",
                confirmed: group?.name == to
            )

        case .removeServiceGroup(_, let groupId):
            let stillPresent = contains(groupId, in: graph.homes.flatMap(\.serviceGroups).map(\.id))
            let label = subject("Service group", serviceGroupName(groupId, graph: graph), groupId)
            return ProposalEvidence(
                claim: "\(label) is deleted",
                observed: stillPresent
                    ? "\(label) still present — delete did not take effect"
                    : "No service group with id \(groupId) remains",
                confirmed: !stillPresent
            )

        case .addTimerTrigger(let homeID, let name, let fireDate, let recurrence, let sceneId):
            return triggerCreatedEvidence(
                claim: "Timer trigger “\(name)” exists (disabled)",
                homeID: homeID, name: name, createdId: createdId, sceneId: sceneId, graph: graph
            ) { _, trigger in
                guard case .timer(let date, let repeatRule) = trigger.detail else { return false }
                return abs(date.timeIntervalSince(fireDate)) < 1 && repeatRule == recurrence
            }

        case .addEventTrigger(let homeID, let name, let events, let end, let once, let sceneId):
            return triggerCreatedEvidence(
                claim: "Event trigger “\(name)” exists (disabled)",
                homeID: homeID, name: name, createdId: createdId, sceneId: sceneId, graph: graph
            ) { home, trigger in
                guard case .event(let detail) = trigger.detail else { return false }
                return matches(events, detail.events, in: home) && matches(end, detail.endEvents ?? [], in: home)
                    && detail.executeOnce == once
            }

        case .setTriggerEnabled(_, let triggerId, let enabled):
            return triggerStateEvidence(triggerId: triggerId, expected: enabled, graph: graph)

        case .updateTimerTrigger(_, let triggerId, let fireDate, let recurrence):
            guard let trigger = graph.homes.flatMap(\.triggers).first(where: { $0.id == triggerId }) else {
                return ProposalEvidence(
                    claim: subject("Timer trigger", triggerName(triggerId, graph: graph), triggerId) + " schedule updated",
                    observed: "Trigger \(triggerId) not found after execution",
                    confirmed: false
                )
            }
            guard case .timer(let observedDate, let observedRecurrence) = trigger.detail else {
                return ProposalEvidence(
                    claim: subject("Timer trigger", triggerName(triggerId, graph: graph), triggerId) + " schedule updated",
                    observed: "Trigger “\(trigger.name)” is no longer a timer trigger",
                    confirmed: false
                )
            }
            let confirmed = observedDate == fireDate && observedRecurrence == recurrence
            return ProposalEvidence(
                claim: subject("Timer trigger", triggerName(triggerId, graph: graph), triggerId) + " schedule updated",
                observed: confirmed
                    ? "Trigger “\(trigger.name)” now fires \(ISOTimestamps.render(observedDate))"
                    : "Trigger “\(trigger.name)” shows a different schedule after execution",
                confirmed: confirmed
            )

        case .updateEventTrigger(
            _, let triggerId, let events, let end, let recurrences, let once, let sceneId
        ):
            // Read-back for a declarative edit: the trigger exists, is still
            // an event trigger, and now watches exactly the proposed events
            // — matched by canonical identity (name or UUID), the one shared
            // rule — and runs the proposed scene when one was passed.
            guard let home = graph.homes.first(where: { $0.triggers.contains { $0.id == triggerId } }),
                let trigger = home.triggers.first(where: { $0.id == triggerId })
            else {
                return ProposalEvidence(
                    claim: subject("Event trigger", triggerName(triggerId, graph: graph), triggerId) + " events updated",
                    observed: "Trigger \(triggerId) not found after execution",
                    confirmed: false
                )
            }
            guard case .event(let detail) = trigger.detail else {
                return ProposalEvidence(
                    claim: subject("Event trigger", triggerName(triggerId, graph: graph), triggerId) + " events updated",
                    observed: "Trigger “\(trigger.name)” is no longer an event trigger",
                    confirmed: false
                )
            }
            let currentEvents = detail.events
            let eventsConfirmed = matches(events, currentEvents, in: home)
                && (end.map { matches($0, detail.endEvents ?? [], in: home) } ?? true)
                && (recurrences.map { requested in
                    guard let actual = detail.recurrences else { return false }
                    return Set(requested) == Set(actual)
                } ?? true)
                && (once.map { $0 == detail.executeOnce } ?? true)
            let sceneConfirmed = sceneId.map { trigger.linkedSceneIds == [$0] } ?? true
            let confirmed = eventsConfirmed && sceneConfirmed
            let state = trigger.isEnabled ? "enabled" : "disabled"
            return ProposalEvidence(
                claim: subject("Event trigger", triggerName(triggerId, graph: graph), triggerId) + " events updated",
                observed: confirmed
                    ? "Trigger “\(trigger.name)” now watches \(currentEvents.count) event\(currentEvents.count == 1 ? "" : "s") and stays \(state)"
                    : "Trigger “\(trigger.name)” shows different events after execution",
                confirmed: confirmed
            )

        case .renameTrigger(let homeId, let triggerId, let target):
            let actual = graph.homes.first(where: { $0.id == homeId })?.triggers.first(where: { $0.id == triggerId })?.name
            return ProposalEvidence(claim: "Rename automation to \(target)", observed: actual ?? "Automation missing",
                                    confirmed: actual == target)
        case .removeTrigger(_, let triggerId):
            let stillPresent = contains(triggerId, in: graph.homes.flatMap(\.triggers).map(\.id))
            let label = subject("Trigger", triggerName(triggerId, graph: graph), triggerId)
            return ProposalEvidence(
                claim: "\(label) is deleted",
                observed: stillPresent
                    ? "\(label) still present — delete did not take effect"
                    : "No trigger with id \(triggerId) remains",
                confirmed: !stillPresent
            )

        case .renameAccessory(_, let accessoryId, let to):
            let accessory = graph.homes.flatMap(\.rooms).flatMap(\.accessories).first { $0.id == accessoryId }
            return ProposalEvidence(
                claim: renameClaim(kind: "Accessory", resolved: accessory?.name, id: accessoryId, to: to),
                observed: accessory.map { "Accessory now named “\($0.name)”" }
                    ?? "Accessory \(accessoryId) not found after execution",
                confirmed: accessory?.name == to
            )

        case .setDisplayType(let homeId, let accessoryId, let serviceId, let type):
            let service = graph.homes.first(where: { $0.id == homeId })?.rooms.flatMap(\.accessories)
                .first(where: { $0.id == accessoryId })?.services.first(where: { $0.id == serviceId })
            return ProposalEvidence(claim: "Display as \(ProposalPlanner.displayName(type))",
                observed: service.map { "\($0.name) displays as \(ProposalPlanner.displayName($0.associatedServiceType))" }
                    ?? "Service missing", confirmed: service != nil && service?.associatedServiceType == type)
        case .renameService(_, let target, let to):
            let accessory = graph.homes.flatMap(\.rooms).flatMap(\.accessories).first { $0.id == target.accessoryId }
            let service = accessory?.services.first { $0.id == target.service }
            let targetId = target.service ?? target.accessoryId
            return ProposalEvidence(
                claim: renameClaim(kind: "Service", resolved: service?.name, id: targetId, to: to),
                observed: service.map {
                    let index = $0.serviceIndex.map(String.init) ?? "?"
                    return "Service “\($0.name)” (service_index \(index)) now named “\(to)”"
                } ?? "Service \(targetId) not found after execution",
                confirmed: service?.name == to
            )

        case .identifyAccessory(_, let accessoryId):
            let stillPresent = contains(
                accessoryId, in: graph.homes.flatMap(\.rooms).flatMap(\.accessories).map(\.id)
            )
            let label = subject("Accessory", accessoryName(accessoryId, graph: graph), accessoryId)
            return ProposalEvidence(
                claim: "\(label) was identified",
                observed: stillPresent
                    ? "\(label) still present — identify (flash/beep) has no graph-observable effect"
                    : "Accessory \(accessoryId) not found after execution",
                confirmed: stillPresent
            )

        case .assignAccessoryToRoom(_, let accessoryId, let roomId):
            let accessory = graph.homes.flatMap(\.rooms).flatMap(\.accessories).first { $0.id == accessoryId }
            let room = graph.homes.flatMap(\.rooms).first { $0.accessories.contains { $0.id == accessoryId } }
            let confirmed = room?.id == roomId
            let accessoryLabel = subject("Accessory", accessory?.name, accessoryId)
            let targetLabel = roomName(roomId, graph: graph).map { "room “\($0)”" } ?? "room \(roomId)"
            return ProposalEvidence(
                claim: "\(accessoryLabel) is in \(targetLabel)",
                observed: confirmed
                    ? "\(accessoryLabel) now sits in \(targetLabel)"
                    : room.map { "\(accessoryLabel) sits in room “\($0.name)”, not \(targetLabel)" }
                        ?? "Accessory \(accessoryId) not found after execution",
                confirmed: confirmed
            )

        case .unblockAccessory(_, let accessoryId):
            let stillPresent = contains(
                accessoryId, in: graph.homes.flatMap(\.rooms).flatMap(\.accessories).map(\.id)
            )
            let label = subject("Accessory", accessoryName(accessoryId, graph: graph), accessoryId)
            return ProposalEvidence(
                claim: "\(label) was unblocked",
                observed: stillPresent
                    ? "\(label) still present — blocked state is not graph-observable"
                    : "Accessory \(accessoryId) not found after execution",
                confirmed: stillPresent
            )

        case .removeAccessory(_, let accessoryId):
            let stillPresent = contains(
                accessoryId, in: graph.homes.flatMap(\.rooms).flatMap(\.accessories).map(\.id)
            )
            let label = subject("Accessory", accessoryName(accessoryId, graph: graph), accessoryId)
            return ProposalEvidence(
                claim: "\(label) is deleted",
                observed: stillPresent
                    ? "\(label) still present — delete did not take effect"
                    : "No accessory with id \(accessoryId) remains",
                confirmed: !stillPresent
            )

        case .writeCharacteristic(_, let action):
            let accessory = graph.homes.flatMap(\.rooms).flatMap(\.accessories).first { $0.id == action.accessoryId }
            let ref = accessory?.characteristic(action.characteristic, service: action.service)
            let label = ref?.name ?? action.characteristic
            let name = accessory?.name ?? action.accessoryId
            let confirmed = ref?.valueDescription == action.value.rendered
            return ProposalEvidence(
                claim: "\(name) \(label) is \(action.value.rendered)",
                observed: ref.map {
                    "\(name) \(label) now reads \($0.valueDescription ?? "no value")"
                } ?? "Accessory \(action.accessoryId) not found after execution",
                confirmed: confirmed
            )

        // Webhook configuration read-back: confirmed against the executor's
        // configuration list, not the home graph — device-local state.
        case .configureWebhook(let config):
            let saved = webhooks.first { $0.id == config.id }
            return ProposalEvidence(
                claim: "Webhook \(config.url.absoluteString) is configured",
                observed: saved.map { "Webhook \($0.id) delivers \(WebhookPlanning.describe($0))" }
                    ?? "No webhook with id \(config.id) after execution",
                confirmed: saved != nil
            )
        case .removeWebhook(let webhookId):
            let stillPresent = webhooks.contains { $0.id == webhookId }
            return ProposalEvidence(
                claim: "Webhook \(webhookId) is deleted",
                observed: stillPresent
                    ? "Webhook \(webhookId) still configured — delete did not take effect"
                    : "No webhook with id \(webhookId) remains",
                confirmed: !stillPresent
            )
        }
    }

    /// Read-back for a created trigger: it must exist, still be disabled
    /// (the locked rule — creation never arms), and any referenced scene
    /// must exist in the same graph.
    private static func matches(_ expected: [TriggerEventSpec], _ observed: [HomeGraph.EventRef], in home: HomeGraph.Home) -> Bool {
        expected.count == observed.count &&
            Set(expected.map { $0.canonicalKey(in: home) }) == Set(observed.map { $0.canonicalKey(in: home) })
    }

    private static func triggerCreatedEvidence(
        claim: String, homeID: String, name: String, createdId: String?, sceneId: String?, graph: HomeGraph,
        matches: (HomeGraph.Home, HomeGraph.Trigger) -> Bool
    ) -> ProposalEvidence {
        let home = graph.homes.first { $0.id == homeID }
        let trigger = home?.triggers.first { row in createdId.map { row.id == $0 } ?? (row.name == name) }
        let scenePresent = trigger?.linkedSceneIds == (sceneId.map { [$0] } ?? [])
        let confirmed = trigger?.name == name && trigger?.isEnabled == false && scenePresent
            && home.flatMap { row in trigger.map { matches(row, $0) } } == true
        var observed: String
        if let trigger {
            observed = trigger.isEnabled
                ? "Trigger “\(trigger.name)” exists but is ENABLED — creation must never arm"
                : "Trigger “\(trigger.name)” exists and is disabled"
        } else {
            observed = "Trigger “\(name)” not found after execution"
        }
        if trigger != nil && !confirmed {
            observed += scenePresent ? ". Check the saved schedule and settings." : ". Scene links differ from the request."
        }
        return ProposalEvidence(claim: claim, observed: observed, confirmed: confirmed)
    }

    private static func triggerStateEvidence(
        triggerId: String, expected: Bool, graph: HomeGraph
    ) -> ProposalEvidence {
        let claim = subject("Trigger", triggerName(triggerId, graph: graph), triggerId)
            + " is \(expected ? "enabled" : "disabled")"
        guard let trigger = graph.homes.flatMap(\.triggers).first(where: { $0.id == triggerId }) else {
            return ProposalEvidence(
                claim: claim,
                observed: "Trigger \(triggerId) not found after execution",
                confirmed: false
            )
        }
        let confirmed = trigger.isEnabled == expected
        return ProposalEvidence(
            claim: claim,
            observed: "Trigger “\(trigger.name)” is now \(trigger.isEnabled ? "enabled" : "disabled")",
            confirmed: confirmed
        )
    }

    /// Ids are globally unique across homes, so a flat membership check is exact.
    private static func contains(_ id: String, in ids: [String]) -> Bool {
        ids.contains(id)
    }

    // MARK: Friendly-name resolution
    //
    // Read-back is for people: every claim and failure-path observation names
    // the object it talks about. Each resolver returns the object's name from
    // the post-execution graph, or nil when the object has vanished — raw ids
    // appear only in that vanished case, paired with a "not found" explanation.

    private static func roomName(_ roomId: String, graph: HomeGraph) -> String? {
        graph.homes.flatMap(\.rooms).first(where: { $0.id == roomId })?.name
    }

    private static func zoneName(_ zoneId: String, graph: HomeGraph) -> String? {
        graph.homes.flatMap(\.zones).first(where: { $0.id == zoneId })?.name
    }

    private static func sceneName(_ sceneId: String, graph: HomeGraph) -> String? {
        graph.homes.flatMap(\.scenes).first(where: { $0.id == sceneId })?.name
    }

    private static func serviceGroupName(_ groupId: String, graph: HomeGraph) -> String? {
        graph.homes.flatMap(\.serviceGroups).first(where: { $0.id == groupId })?.name
    }

    private static func triggerName(_ triggerId: String, graph: HomeGraph) -> String? {
        graph.homes.flatMap(\.triggers).first(where: { $0.id == triggerId })?.name
    }

    private static func accessoryName(_ accessoryId: String, graph: HomeGraph) -> String? {
        graph.homes.flatMap(\.rooms).flatMap(\.accessories)
            .first(where: { $0.id == accessoryId })?.name
    }

    /// Claim subject: “Room “Studio”” when the name resolves, the bare id
    /// when the object has vanished ("Room room-9").
    private static func subject(_ kind: String, _ name: String?, _ id: String) -> String {
        name.map { "\(kind) “\($0)”" } ?? "\(kind) \(id)"
    }

    /// Claim for a rename. After a successful rename the graph only knows the
    /// object by its new name — “X is named “X”” reads like a bug, so the
    /// subject drops; when the resolved name differs (the rename failed or
    /// never ran), the old name identifies the object; a vanished object
    /// falls back to the raw id.
    private static func renameClaim(kind: String, resolved: String?, id: String, to: String) -> String {
        switch resolved {
        case .some(let name) where name != to: "\(kind) “\(name)” is named “\(to)”"
        case .some: "\(kind) is named “\(to)”"
        case nil: "\(kind) \(id) is named “\(to)”"
        }
    }

    /// The honest "zone is gone from the read-back" observation. A later
    /// operation in the same approval batch can delete the zone an earlier
    /// operation just updated or created — the write executed first, but
    /// the final graph no longer contains the zone to read back. That
    /// ordering artifact must not read as "execution failed". (Device QA F3.)
    private static func missingZoneObservation(
        zoneId: String, batch: [HomeKitOperation], batchIndex: Int
    ) -> String {
        if removedLaterInBatch(zoneId, after: batchIndex, in: batch) {
            return "Zone \(zoneId) was deleted by a later operation in this batch — the write executed before the delete, so the final zone no longer exists to read back"
        }
        return "Zone \(zoneId) not found after execution"
    }

    /// True when an operation after `index` in the same approval batch
    /// removes the object with this id. Only deletions matter here: they
    /// are the one later change that makes an object unreadable.
    private static func removedLaterInBatch(
        _ objectId: String, after index: Int, in batch: [HomeKitOperation]
    ) -> Bool {
        batch.dropFirst(index + 1).contains { operation in
            switch operation {
            case .removeZone(_, let id): id == objectId
            default: false
            }
        }
    }
}
