import Foundation

/// The five CRUD verbs over the typed resource kinds — the write surface's
/// core protocol (spec art_nM0AhJg8, "The CRUD core and the agent interface").
/// There are no special-case verbs: scene execution, arming, undo, and
/// batching are resources (`scene-execution`, trigger-state patches, `undo`,
/// `batch`), so they flow through the same five calls as everything else.
///
/// Every write returns a `Proposal` and STAGES — nothing applies until a
/// human approves it. Planning, validation, evidence capture, undo
/// bookkeeping, and 24-hour expiry live inside the pipeline
/// (`ProposalStore`) this core drives: a wrapper cannot stage a write
/// without getting the pipeline, and no wrapper can apply without approval.
///
/// The named MCP tools remain the agent surface — thin wrappers over this
/// protocol, with the per-type tools deprecated (see `ResourceRegistry`).
/// Three staged accessory operations are not CRUD-shaped and stay
/// registry-level wrappers over the same pipeline: `identify_accessory`
/// (a physical action), `unblock_accessory`, and `write_characteristic`
/// (a device-immediate characteristic write).
public protocol HomeCRUD: Sendable {
    /// Reads the kind's rows from the current home graph. Read tools bypass
    /// the proposal pipeline; `filter` narrows to one home.
    func list(_ kind: ResourceKind, filter: ResourceFilter?) async throws -> [ResourceRow]

    /// Reads one row by id; `CRUDError.notFound` names the kind and id.
    func get(_ kind: ResourceKind, id: String) async throws -> ResourceRow

    /// Stages a creation (or, for the action resources, the execution,
    /// revert, or batch the patch names). Returns the staged proposal.
    func create(_ kind: ResourceKind, _ patch: ResourcePatch) async throws -> Proposal

    /// Stages a declarative replacement against one resource — rename,
    /// membership, actions, events, schedule, or arming. Anything the patch
    /// omits keeps today's value; what the patch states replaces it whole.
    func update(_ kind: ResourceKind, id: String, _ patch: ResourcePatch) async throws -> Proposal

    /// Stages a deletion. `deleteLinkedTriggers` applies to scenes only:
    /// false leaves a deleted scene's triggers in place (they run nothing).
    func delete(
        _ kind: ResourceKind, id: String, deleteLinkedTriggers: Bool
    ) async throws -> Proposal
}

public extension HomeCRUD {
    /// Deletes with scenes keeping their linked triggers — the default the
    /// per-type tools document.
    func delete(_ kind: ResourceKind, id: String) async throws -> Proposal {
        try await delete(kind, id: id, deleteLinkedTriggers: false)
    }
}

/// Narrows a read to one home. Multi-home scoping follows the implemented
/// rule: reads filter by home, writes require an explicit `homeId` (creates)
/// or resolve the home from the target entity (mutations).
public struct ResourceFilter: Sendable, Equatable {
    public var homeId: String?

    public init(homeId: String? = nil) {
        self.homeId = homeId
    }
}

/// The typed payload of one create or update against a resource kind. Cases
/// carry exactly the fields the corresponding `WriteRequest` needs; the core
/// refuses a patch that does not fit the kind and verb it is handed with
/// (`CRUDError.patchMismatch`) instead of planning a request the resource
/// never had.
public enum ResourcePatch: Sendable, Equatable {
    // Create-shaped payloads — creates carry the explicit homeId the
    // multi-home rule requires.
    case newRoom(homeId: String, name: String)
    case newZone(homeId: String, name: String)
    case newScene(homeId: String, name: String, actions: [SceneActionSpec])
    case newServiceGroup(homeId: String, name: String, serviceIds: [String])
    case newTimerTrigger(
        homeId: String, name: String, fireDate: Date, recurrence: [String: Int]?, sceneId: String?
    )
    case newEventTrigger(
        homeId: String, name: String, events: [TriggerEventSpec],
        endEvents: [TriggerEventSpec], executeOnce: Bool, sceneId: String?
    )
    /// Set (or re-set) a user-defined device alias — the staged write W5's
    /// device map renders. The target is named in the payload.
    case newAlias(accessoryId: String, serviceId: String?, alias: String)
    // Action resources — create-only, the target named in the payload.
    case sceneExecution(sceneId: String)
    case undo(proposalId: String)
    case batch([BatchOperation])
    /// The staged apply of `migrate_actions` (W3): rewrite every scene
    /// action and trigger event referencing `accessoryId` to point at
    /// `replacementId` (same home). One proposal, full before/after list,
    /// undo via the paired revert.
    case accessoryMigration(accessoryId: String, replacementId: String)
    // Update-shaped payloads — the id rides the verb.
    case name(String)
    case sceneActions([SceneActionSpec])
    case zoneRooms([String])
    case serviceGroupMembers([String])
    case eventTriggerUpdate(
        events: [TriggerEventSpec], endEvents: [TriggerEventSpec]?,
        recurrences: [[String: Int]]?, executeOnce: Bool?, sceneId: String?
    )
    /// Arm or disarm — arming is always its own proposal, never bundled
    /// (the create/arm firewall).
    case triggerState(enabled: Bool, fireDate: Date?, recurrence: [String: Int]?)
    case accessoryRoom(roomId: String)
    // Webhook configuration — a staged write. The token value rides the
    // patch only as far as the credential store; it never reaches a plan,
    // a proposal, or a payload.
    case newWebhook(url: String, eventTypes: [String], accessoryId: String?, token: String?)
    case webhookUpdate(url: String, eventTypes: [String], accessoryId: String?, token: String?)
}

/// A read result: one row of the home graph for the requested kind.
/// Accessories are nested in rooms in the graph; reads flatten them.
public enum ResourceRow: Sendable, Equatable {
    case room(HomeGraph.Room)
    case zone(HomeGraph.Zone)
    case scene(HomeGraph.Scene)
    case serviceGroup(HomeGraph.ServiceGroup)
    case trigger(HomeGraph.Trigger)
    case accessory(HomeGraph.Accessory)
    /// One home-event log entry — an observation or a gap marker (W4).
    case event(HomeEvent.Entry)
    /// The W5 device map — one row per home, the whole home in one call.
    case deviceMap(DeviceMap.Home)

    public var id: String {
        switch self {
        case .room(let row): row.id
        case .zone(let row): row.id
        case .scene(let row): row.id
        case .serviceGroup(let row): row.id
        case .trigger(let row): row.id
        case .accessory(let row): row.id
        case .event(let entry): entry.id
        case .deviceMap(let row): row.id
        }
    }

    /// The row's display name, when the row carries one — what list results
    /// are asserted (and rendered) by.
    public var name: String? {
        switch self {
        case .room(let row): row.name
        case .zone(let row): row.name
        case .scene(let row): row.name
        case .serviceGroup(let row): row.name
        case .trigger(let row): row.name
        case .accessory(let row): row.name
        case .event(let entry): entry.name
        case .deviceMap(let row): row.name
        }
    }
}

/// Refusals at the core boundary. Every case renders an agent-readable
/// message; nothing here is ever a silent fallback.
public enum CRUDError: Error, Equatable, Sendable {
    /// The kind does not answer this verb (e.g. creating an accessory, or
    /// listing a scene execution — executions are not queryable objects).
    case verbNotSupported(kind: ResourceKind, verb: ResourceVerbs.Verb)
    /// The kind is declared in the resource registry but its pipeline has
    /// not landed yet (webhook/event-query → W4, alias/device-map → W5).
    case notImplemented(kind: ResourceKind, message: String)
    /// The patch does not fit the kind and verb it was handed with.
    case patchMismatch(kind: ResourceKind, verb: ResourceVerbs.Verb, patch: ResourcePatch)
    /// `get(id:)` found nothing for the kind.
    case notFound(kind: ResourceKind, id: String)

    public var message: String {
        switch self {
        case .verbNotSupported(let kind, let verb):
            "\(kind.rawValue) does not support \(verb.rawValue) — the \(kind.rawValue) resource answers: \(kind.verbs.supportedVerbs)."
        case .notImplemented(let kind, let message):
            "\(kind.rawValue) is a declared resource but its pipeline has not landed yet: \(message)."
        case .patchMismatch(let kind, let verb, _):
            "This patch does not fit \(verb.rawValue) on a \(kind.rawValue) — check the resource's patch vocabulary."
        case .notFound(let kind, let id):
            "No \(kind.rawValue) with id \(id) — resolve ids with search or get_details first."
        }
    }
}

extension ResourceVerbs {
    /// "list, get, create, update, delete" — the verbs this kind answers,
    /// for refusal messages.
    var supportedVerbs: String {
        ResourceVerbs.Verb.allCases
            .filter { supports($0) }
            .map(\.rawValue)
            .joined(separator: ", ")
    }
}

/// The CRUD core: the only place typed patches become staged proposals.
/// Wrappers — the MCP registries today, the Catalyst menubar app and any
/// future CLI later — call this through `HomeCRUD`; none of them can apply
/// a write without the pipeline, because the pipeline lives in
/// `ProposalStore` and `ProposalStore` alone touches HomeKit.
public struct CRUDCore: HomeCRUD {
    private let store: ProposalStore

    public init(store: ProposalStore) {
        self.store = store
    }

    // MARK: - Reads (plain values, no proposals)

    public func list(_ kind: ResourceKind, filter: ResourceFilter?) async throws -> [ResourceRow] {
        try Self.check(kind, .list)
        // The event log is not part of the home graph — its rows come from
        // the event store; a store-less store refuses rather than reading
        // as an empty log (an empty log and no log are different facts).
        if kind == .eventQuery {
            guard let eventStore = store.eventStore else {
                throw CRUDError.notImplemented(kind: kind, message: "no event store is wired into this instance")
            }
            return await eventStore.query(limit: nil).map(ResourceRow.event)
        }
        let graph = try await store.homeKit.snapshot()
        return Self.rows(kind, filter: filter, in: graph)
    }

    public func get(_ kind: ResourceKind, id: String) async throws -> ResourceRow {
        try Self.check(kind, .get)
        if kind == .eventQuery {
            guard let eventStore = store.eventStore else {
                throw CRUDError.notImplemented(kind: kind, message: "no event store is wired into this instance")
            }
            guard let entry = await eventStore.query(limit: nil).first(where: { $0.id == id }) else {
                throw CRUDError.notFound(kind: kind, id: id)
            }
            return .event(entry)
        }
        let graph = try await store.homeKit.snapshot()
        guard let row = Self.rows(kind, filter: nil, in: graph).first(where: { $0.id == id }) else {
            throw CRUDError.notFound(kind: kind, id: id)
        }
        return row
    }

    // MARK: - Writes (always stage)

    public func create(_ kind: ResourceKind, _ patch: ResourcePatch) async throws -> Proposal {
        try Self.check(kind, .create)
        switch (kind, patch) {
        case (.undo, .undo(let proposalId)):
            // Undo is staged, not executed: the paired revert joins the
            // queue like any write and a human approves it (the spec's
            // create(.undo) resource).
            return try await store.stageUndo(proposalId: proposalId)
        case (.batch, .batch(let operations)):
            return try await store.stageBatch(operations)
        case (.webhook, .newWebhook(let url, let eventTypes, let accessoryId, let token)):
            // Webhook configuration rides the store's webhook path — its
            // token (if any) never reaches a plan or persisted proposal.
            return try await store.stageWebhook(call: WebhookCall(
                kind: .create, url: url, eventTypes: eventTypes,
                accessoryId: accessoryId, token: token
            ))
        default:
            return try await stage(try Self.createRequest(kind: kind, patch: patch))
        }
    }

    public func update(_ kind: ResourceKind, id: String, _ patch: ResourcePatch) async throws -> Proposal {
        try Self.check(kind, .update)
        if case .webhookUpdate = patch, kind == .webhook {
            guard case .webhookUpdate(let url, let eventTypes, let accessoryId, let token) = patch else {
                fatalError("unreachable")
            }
            return try await store.stageWebhook(call: WebhookCall(
                kind: .update, url: url, eventTypes: eventTypes,
                accessoryId: accessoryId, token: token, webhookId: id
            ))
        }
        return try await stage(Self.updateRequest(kind: kind, id: id, patch: patch))
    }

    public func delete(
        _ kind: ResourceKind, id: String, deleteLinkedTriggers: Bool
    ) async throws -> Proposal {
        try Self.check(kind, .delete)
        if kind == .webhook {
            return try await store.stageWebhook(call: WebhookCall(kind: .delete, webhookId: id))
        }
        return try await stage(Self.deleteRequest(kind: kind, id: id, deleteLinkedTriggers: deleteLinkedTriggers))
    }

    // MARK: - Internals

    /// Plans the request against a fresh snapshot and stages the plan — the
    /// same pure planner and pipeline every tool wrapper reaches.
    private func stage(_ request: WriteRequest) async throws -> Proposal {
        let graph = try await store.homeKit.snapshot()
        let plan = try ProposalPlanner.plan(request, graph: graph)
        return try await store.stage(plan: plan)
    }

    /// Refuses unimplemented kinds by name, then unsupported verbs.
    private static func check(_ kind: ResourceKind, _ verb: ResourceVerbs.Verb) throws {
        guard kind.isImplemented else {
            throw CRUDError.notImplemented(kind: kind, message: Self.plannedPipeline(kind) ?? "no workstream scheduled")
        }
        guard kind.verbs.supports(verb) else {
            throw CRUDError.verbNotSupported(kind: kind, verb: verb)
        }
    }

    private static func plannedPipeline(_ kind: ResourceKind) -> String? {
        switch kind {
        // W4's webhook/event-query pipeline and W5's alias/device-map
        // pipeline have both landed — nothing is a declared-but-unimplemented
        // extension point any more.
        case .webhook: nil
        case .eventQuery: nil
        case .alias: nil
        case .deviceMap: nil
        default: nil
        }
    }

    private static func createRequest(kind: ResourceKind, patch: ResourcePatch) throws -> WriteRequest {
        // (.undo, .undo) and (.batch, .batch) never reach here — create
        // routes them to the store before planning.
        switch (kind, patch) {
        case (.room, .newRoom(let homeId, let name)):
            return .createRoom(homeId: homeId, name: name)
        case (.zone, .newZone(let homeId, let name)):
            return .createZone(homeId: homeId, name: name)
        case (.scene, .newScene(let homeId, let name, let actions)):
            return .createScene(homeId: homeId, name: name, actions: actions)
        case (.serviceGroup, .newServiceGroup(let homeId, let name, let serviceIds)):
            return .createServiceGroup(homeId: homeId, name: name, serviceIds: serviceIds)
        case (.trigger, .newTimerTrigger(let homeId, let name, let fireDate, let recurrence, let sceneId)):
            return .createTimerTrigger(
                homeId: homeId, name: name, fireDate: fireDate, recurrence: recurrence, sceneId: sceneId
            )
        case (.trigger, .newEventTrigger(let homeId, let name, let events, let endEvents, let executeOnce, let sceneId)):
            return .createEventTrigger(
                homeId: homeId, name: name, events: events, endEvents: endEvents,
                executeOnce: executeOnce, sceneId: sceneId
            )
        case (.accessoryMigration, .accessoryMigration(let accessoryId, let replacementId)):
            return .applyAccessoryMigration(accessoryId: accessoryId, replacementId: replacementId)
        case (.sceneExecution, .sceneExecution(let sceneId)):
            return .executeScene(sceneId: sceneId)
        case (.alias, .newAlias(let accessoryId, let serviceId, let alias)):
            return .setAlias(accessoryId: accessoryId, serviceId: serviceId, alias: alias)
        default:
            throw CRUDError.patchMismatch(kind: kind, verb: .create, patch: patch)
        }
    }

    private static func updateRequest(
        kind: ResourceKind, id: String, patch: ResourcePatch
    ) throws -> WriteRequest {
        switch (kind, patch) {
        case (.room, .name(let name)):
            return .renameRoom(roomId: id, name: name)
        case (.zone, .name(let name)):
            return .renameZone(zoneId: id, name: name)
        case (.zone, .zoneRooms(let roomIds)):
            return .setZoneRooms(zoneId: id, roomIds: roomIds)
        case (.scene, .name(let name)):
            return .renameScene(sceneId: id, name: name)
        case (.scene, .sceneActions(let actions)):
            return .setSceneActions(sceneId: id, actions: actions)
        case (.serviceGroup, .name(let name)):
            return .renameServiceGroup(groupId: id, name: name)
        case (.serviceGroup, .serviceGroupMembers(let serviceIds)):
            return .setServiceGroupMembers(groupId: id, serviceIds: serviceIds)
        case (.trigger, .eventTriggerUpdate(let events, let endEvents, let recurrences, let executeOnce, let sceneId)):
            return .updateEventTrigger(
                triggerId: id, events: events, endEvents: endEvents,
                recurrences: recurrences, executeOnce: executeOnce, sceneId: sceneId
            )
        case (.trigger, .triggerState(let enabled, let fireDate, let recurrence)):
            // Arming rides update like any other patch, but the pipeline
            // keeps it its own proposal: triggers are born disabled and
            // set_trigger_state is rejected as a batch member — the
            // three-layer create/arm firewall, unchanged.
            return .setTriggerState(triggerId: id, enabled: enabled, fireDate: fireDate, recurrence: recurrence)
        case (.accessory, .name(let name)):
            return .renameAccessory(accessoryId: id, name: name)
        case (.accessory, .accessoryRoom(let roomId)):
            return .assignAccessoryToRoom(accessoryId: id, roomId: roomId)
        case (.alias, .name(let alias)):
            return .updateAlias(aliasId: id, alias: alias)
        default:
            throw CRUDError.patchMismatch(kind: kind, verb: .update, patch: patch)
        }
    }

    private static func deleteRequest(
        kind: ResourceKind, id: String, deleteLinkedTriggers: Bool
    ) throws -> WriteRequest {
        switch kind {
        case .room: return .deleteRoom(roomId: id)
        case .zone: return .deleteZone(zoneId: id)
        case .scene: return .deleteScene(sceneId: id, deleteLinkedTriggers: deleteLinkedTriggers)
        case .serviceGroup: return .deleteServiceGroup(groupId: id)
        case .trigger: return .deleteTrigger(triggerId: id)
        case .accessory: return .removeAccessory(accessoryId: id)
        case .alias: return .removeAlias(aliasId: id)
        default: throw CRUDError.verbNotSupported(kind: kind, verb: .delete)
        }
    }

    private static func rows(
        _ kind: ResourceKind, filter: ResourceFilter?, in graph: HomeGraph
    ) -> [ResourceRow] {
        let homes = Self.homes(filter, in: graph)
        switch kind {
        case .room:
            return homes.flatMap { home in home.rooms.map(ResourceRow.room) }
        case .accessory:
            return homes.flatMap { home in home.rooms.flatMap(\.accessories).map(ResourceRow.accessory) }
        case .zone:
            return homes.flatMap { home in home.zones.map(ResourceRow.zone) }
        case .scene:
            return homes.flatMap { home in home.scenes.map(ResourceRow.scene) }
        case .serviceGroup:
            return homes.flatMap { home in home.serviceGroups.map(ResourceRow.serviceGroup) }
        case .trigger:
            return homes.flatMap { home in home.triggers.map(ResourceRow.trigger) }
        case .deviceMap:
            // One row per home — the whole home as one compact map (W5).
            // The filter is applied to the homes first, so a homeId names
            // the single row it returns.
            return DeviceMapBuilder.homes(HomeGraph(homes: homes, aliases: graph.aliases))
                .map(ResourceRow.deviceMap)
        // Action resources (scene-execution, undo, batch) have no graph rows
        // to list, and unimplemented kinds are refused before this runs.
        default:
            return []
        }
    }

    private static func homes(_ filter: ResourceFilter?, in graph: HomeGraph) -> [HomeGraph.Home] {
        guard let homeId = filter?.homeId else { return graph.homes }
        return graph.homes.filter { $0.id == homeId }
    }
}
