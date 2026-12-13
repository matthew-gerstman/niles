import Foundation

/// The resources the CRUD core answers, and the single source of truth that
/// binds them to the named MCP tools that wrap them (spec art_nM0AhJg8,
/// "The CRUD core and the agent interface").
///
/// Every parity feature becomes one entry here: W1's threshold operators are
/// fields on the trigger patch, W3's button programming is a new trigger
/// event kind, W4's webhooks are a new resource kind. The wrapper-consistency
/// test reads this registry, so a wrapper that drifts from the core — or a
/// core resource no wrapper covers — fails the build instead of the surface.
public enum ResourceKind: String, Codable, CaseIterable, Sendable {
    /// HomeKit action sets; execution is its own resource (`.sceneExecution`).
    case scene
    case room
    case zone
    /// Groups of services — not accessories (rooms group those).
    case serviceGroup = "service-group"
    /// Timer and event automations; arming rides `update` but is always its
    /// own proposal (the create/arm firewall).
    case trigger
    case accessory
    /// Webhook configuration (staged write). Pipeline lands with W4.
    case webhook
    /// User-defined device-map aliases (staged write). Pipeline lands with W5.
    case alias
    /// The LLM-shaped device map (read-only). Lands with W5.
    case deviceMap = "device-map"
    /// The home event log (read-only). Lands with W4.
    case eventQuery = "event-query"
    /// Running a scene now — a resource, not a verb: `create(.sceneExecution)`
    /// stages a proposal that, approved, runs the scene (`execute_scene`
    /// wraps it).
    case sceneExecution = "scene-execution"
    /// Undoing an executed proposal — itself staged and approved like any
    /// write: `create(.undo, proposalId)` stages the paired revert.
    case undo
    /// Wrapping 1–20 operations into one proposal (`stage_batch` wraps it).
    case batch
    /// Migrating one accessory's references to another (`migrate_actions`
    /// with apply: true wraps it) — an action resource like scene-execution:
    /// `create(.accessoryMigration)` stages a proposal that, approved,
    /// rewrites every visible scene action and readable trigger event.
    case accessoryMigration = "accessory-migration"
}

/// Which of the five CRUD verbs a resource kind answers. A verb a kind lacks
/// is refused at the core boundary with a message naming the kind and verb,
/// so agents re-shape the request instead of guessing.
public struct ResourceVerbs: Sendable, Equatable {
    public enum Verb: String, CaseIterable, Sendable {
        case list, get, create, update, delete
    }

    public var list = false
    public var get = false
    public var create = false
    public var update = false
    public var delete = false

    public init(
        list: Bool = false, get: Bool = false, create: Bool = false,
        update: Bool = false, delete: Bool = false
    ) {
        self.list = list
        self.get = get
        self.create = create
        self.update = update
        self.delete = delete
    }

    public func supports(_ verb: Verb) -> Bool {
        switch verb {
        case .list: list
        case .get: get
        case .create: create
        case .update: update
        case .delete: delete
        }
    }
}

public extension ResourceKind {
    /// The verbs the core answers for this kind. Everything else refuses.
    var verbs: ResourceVerbs {
        switch self {
        case .scene, .room, .zone, .serviceGroup:
            .init(list: true, get: true, create: true, update: true, delete: true)
        case .trigger:
            // update covers event replacement, schedule moves, and arming —
            // the last always its own proposal. Triggers cannot be renamed.
            .init(list: true, get: true, create: true, update: true, delete: true)
        case .accessory:
            // HomeKit creates no accessories; update covers rename and room
            // assignment.
            .init(list: true, get: true, update: true, delete: true)
        case .webhook, .alias:
            .init(create: true, update: true, delete: true)
        case .deviceMap, .eventQuery:
            .init(list: true, get: true)
        case .sceneExecution, .undo, .batch, .accessoryMigration:
            .init(create: true)
        }
    }

    /// Whether the core implements the kind today. `webhook` and
    /// `event-query` landed with W4; `alias` and `device-map` landed with
    /// W5. Every parity kind is now implemented.
    var isImplemented: Bool {
        switch self {
        case .scene, .room, .zone, .serviceGroup, .trigger, .accessory,
            .sceneExecution, .undo, .batch, .webhook, .eventQuery,
            .alias, .deviceMap, .accessoryMigration:
            true
        }
    }
}

/// The wrapper registry: resource kinds ↔ the named MCP tools that wrap them.
/// `resolveUnified` reads the create-kind table; the consistency test reads
/// everything, so a write tool outside this registry — or a registry entry
/// naming a tool that no longer exists — fails the build.
public enum ResourceRegistry {
    /// One create-kind string the unified `create` verb accepts, the resource
    /// it creates, and the per-type tool call it resolves to. Triggers keep
    /// their two spellings (`timer`/`event`); `group` stays the documented
    /// kind string for service groups.
    public struct CreateKind: Sendable, Equatable {
        public let accept: String
        public let resource: ResourceKind
        public let tool: String

        public init(accept: String, resource: ResourceKind, tool: String) {
            self.accept = accept
            self.resource = resource
            self.tool = tool
        }
    }

    /// Every create-kind string, in listing order. `undo_proposal` is a store
    /// resolution target, not a registered tool: `create(.undo)` intercepts at
    /// `ProposalStore.stage`, whose paired `RevertPlan` the pure planner
    /// cannot build.
    public static let createKinds: [CreateKind] = [
        CreateKind(accept: "room", resource: .room, tool: "create_room"),
        CreateKind(accept: "zone", resource: .zone, tool: "create_zone"),
        CreateKind(accept: "scene", resource: .scene, tool: "create_scene"),
        CreateKind(accept: "group", resource: .serviceGroup, tool: "create_service_group"),
        CreateKind(accept: "timer", resource: .trigger, tool: "create_timer_trigger"),
        CreateKind(accept: "event", resource: .trigger, tool: "create_event_trigger"),
        CreateKind(accept: "alias", resource: .alias, tool: "set_alias"),
        CreateKind(accept: "scene-execution", resource: .sceneExecution, tool: "execute_scene"),
        CreateKind(accept: "undo", resource: .undo, tool: "undo_proposal"),
        CreateKind(accept: "batch", resource: .batch, tool: "stage_batch"),
        CreateKind(accept: "webhook", resource: .webhook, tool: "create_webhook"),
        CreateKind(accept: "accessory-migration", resource: .accessoryMigration, tool: "migrate_actions"),
    ]

    /// The per-type tool call a create-kind string resolves to, or nil for an
    /// unknown kind (the caller renders the valid-kinds error).
    public static func createTool(for kind: String) -> String? {
        let lowered = kind.lowercased()
        return createKinds.first { $0.accept == lowered }?.tool
    }

    /// The proposal id a `create(kind: "undo")` call targets, or nil when the
    /// call is not an undo request. A kind-undo call without a proposal id
    /// returns nil too, falling through to the planner's precise
    /// missing-argument error instead of a silent no-op.
    public static func undoResourceId(
        tool: String, arguments: [String: ToolArgument]?
    ) -> String? {
        guard tool == "create",
            arguments?["kind"]?.stringValue?.lowercased() == ResourceKind.undo.rawValue
        else { return nil }
        return arguments?["proposalId"]?.stringValue
    }

    /// The operations a `create(kind: "batch")` call wraps, or nil when the
    /// call is not a batch request. Batching routes at the store (like undo):
    /// a batch is all-or-nothing planning over one snapshot, which the
    /// single-request planner cannot express. Malformed batches throw
    /// `invalidArguments` with the offending entry named.
    public static func batchMembers(
        tool: String, arguments: [String: ToolArgument]?
    ) throws -> [BatchOperation]? {
        guard tool == "create",
            arguments?["kind"]?.stringValue?.lowercased() == ResourceKind.batch.rawValue
        else { return nil }
        guard let operations = arguments?["operations"]?.arrayValue else {
            throw ProposalStoreError.invalidArguments(
                "Missing required argument “operations” — an array of {tool, arguments}."
            )
        }
        return try operations.enumerated().map { index, element in
            guard let entry = element.objectValue else {
                throw ProposalStoreError.invalidArguments(
                    "Operation \(index + 1): must be an object {tool, arguments}."
                )
            }
            guard let entryTool = entry["tool"]?.stringValue, !entryTool.isEmpty else {
                throw ProposalStoreError.invalidArguments(
                    "Operation \(index + 1): “tool” is required — the name of a staged write tool."
                )
            }
            return BatchOperation(tool: entryTool, arguments: entry["arguments"]?.objectValue)
        }
    }

    /// The named write tools that wrap each resource kind — unified verbs
    /// listed per kind they serve, per-type (deprecated) tools attached to
    /// their kind. The consistency test asserts every registered write tool
    /// is claimed here and every claim is a registered tool.
    ///
    /// `.webhook`, `.alias`, `.deviceMap`, and `.eventQuery` land their
    /// wrappers in the same PRs as their pipelines (W4/W5).
    public static let wrapperTools: [ResourceKind: Set<String>] = [
        .room: ["create", "rename", "delete", "create_room", "rename_room", "delete_room"],
        .zone: [
            "create", "rename", "delete", "update",
            "create_zone", "rename_zone", "delete_zone", "set_zone_rooms",
        ],
        .scene: [
            "create", "rename", "delete", "update",
            "create_scene", "rename_scene", "delete_scene", "set_scene_actions",
        ],
        .serviceGroup: [
            "create", "rename", "delete", "update",
            "create_service_group", "rename_service_group",
            "delete_service_group", "set_service_group_members",
        ],
        .trigger: [
            "create", "update", "delete",
            "create_timer_trigger", "create_event_trigger",
            "update_event_trigger", "set_trigger_state", "delete_trigger",
        ],
        .accessory: [
            "rename", "delete", "rename_accessory", "remove_accessory",
            "identify_accessory", "assign_accessory_to_room",
            "unblock_accessory", "write_characteristic", "rename_service",
            // W3: the staged apply of migrate_actions rewrites scene
            // actions and trigger events — an accessory-scoped mutation.
            // The apply: false planning step is a read and stays out of
            // this registry (like get_events).
            "migrate_actions",
        ],
        .sceneExecution: ["execute_scene"],
        .undo: ["create"],
        .batch: ["stage_batch"],
        // W3: the create-kind spelling of the migration — migrate_actions
        // itself is claimed under .accessory above (its only implemented
        // wrapper).
        .accessoryMigration: ["migrate_actions"],
        // W4: webhook configuration stages through the store's webhook path
        // (its token argument never reaches a plan). `get_events` is a READ
        // tool over `event-query` — read tools bypass the pipeline and stay
        // out of this registry (see ResourceRegistryConsistencyTests).
        .webhook: ["create_webhook", "update_webhook", "delete_webhook"],
        // W5: aliases are Niles-local graph metadata staged like any write.
        .alias: ["set_alias", "update_alias", "remove_alias"],
    ]
}
