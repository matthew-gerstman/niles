import Foundation

/// One webhook configuration: where matching home events are POSTed, and
/// what "matching" means. Device-local, not HomeKit — stored by the
/// executor that approves the staging proposal (the fake in tests, the
/// device config store on a real phone).
///
/// The configuration NEVER carries the webhook token. The token lives in
/// the Keychain (`WebhookTokenStoring`) from the moment the proposal is
/// staged; the proposal card shows its presence, never its value, and no
/// persisted record of the configuration ever contains it.
public struct WebhookConfiguration: Codable, Sendable, Equatable, Hashable, Identifiable {
    /// The event kinds this webhook is triggered by (the user-defined
    /// trigger list the review card shows before anything is saved).
    public enum EventType: String, Codable, Sendable, CaseIterable {
        case characteristicChange = "characteristic-change"
        case reachability = "reachability"
        case sceneExecution = "scene-execution"

        public init?(_ kind: HomeEvent.Kind) {
            self.init(rawValue: kind.rawValue)
        }

        public var homeEventKind: HomeEvent.Kind? {
            HomeEvent.Kind(rawValue: rawValue)
        }
    }

    public let id: String
    public let url: URL
    public let eventTypes: [EventType]
    /// Optional filter: only this accessory's events are delivered.
    public let accessoryId: String?
    public let createdAt: Date

    public init(
        id: String, url: URL, eventTypes: [EventType], accessoryId: String? = nil, createdAt: Date
    ) {
        self.id = id
        self.url = url
        self.eventTypes = eventTypes
        self.accessoryId = accessoryId
        self.createdAt = createdAt
    }

    /// Whether this webhook's trigger list matches an observed event.
    public func matches(_ event: HomeEvent) -> Bool {
        guard let type = EventType(event.kind), eventTypes.contains(type) else { return false }
        if let accessoryId, event.accessoryId != accessoryId { return false }
        return true
    }
}

/// One parsed webhook tool call — the typed form of `create_webhook`,
/// `update_webhook`, `delete_webhook`, or the unified
/// `create(kind: "webhook")`. The token rides here ONCE, from the tool
/// arguments to the credential store; nothing that persists sees it.
public struct WebhookCall: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case create, update, delete
    }

    public let kind: Kind
    public let url: String?
    public let eventTypes: [String]?
    public let accessoryId: String?
    public let token: String?
    public let webhookId: String?

    public init(
        kind: Kind, url: String? = nil, eventTypes: [String]? = nil,
        accessoryId: String? = nil, token: String? = nil, webhookId: String? = nil
    ) {
        self.kind = kind
        self.url = url
        self.eventTypes = eventTypes
        self.accessoryId = accessoryId
        self.token = token
        self.webhookId = webhookId
    }
}

/// Staged-write planning for the `webhook` resource: one webhook tool call
/// -> the review card and the single operation approval will run. Validation
/// is eager and pure over the already-read configuration list — the same
/// contract `ProposalPlanner` holds for HomeKit writes, over the executor's
/// webhook configurations instead of the home graph.
///
/// The safety line this module enforces: the plan's card names the URL, the
/// trigger list, and the token's PRESENCE — the token value itself never
/// enters a `Plan`, a `Proposal`, or a persisted operation.
public enum WebhookPlanning {

    /// Whether this tool name is a webhook staging call (the batch firewall
    /// and the store's routing read this).
    public static func isWebhookTool(_ tool: String) -> Bool {
        tool == "create_webhook" || tool == "update_webhook" || tool == "delete_webhook"
    }

    /// Parses a tool call into a `WebhookCall`, or nil when the call is not
    /// a webhook write. The unified `create(kind: "webhook")` resolves
    /// through the same create-kind table the other resources use.
    public static func parseCall(
        tool: String, arguments: [String: ToolArgument]?
    ) throws -> WebhookCall? {
        let raw = arguments ?? [:]
        var effectiveTool = tool
        if tool == "create", raw["kind"]?.stringValue?.lowercased() == ResourceKind.webhook.rawValue {
            effectiveTool = "create_webhook"
        }
        func string(_ name: String) -> String? { raw[name]?.stringValue }
        func stringArray(_ name: String) throws -> [String]? {
            guard let value = raw[name] else { return nil }
            guard let array = value.arrayValue else {
                throw ProposalStoreError.invalidArguments(
                    "Argument “\(name)” must be an array of strings."
                )
            }
            return try array.enumerated().map { index, element in
                guard let string = element.stringValue else {
                    throw ProposalStoreError.invalidArguments(
                        "Argument “\(name)\": element \(index) must be a string."
                    )
                }
                return string
            }
        }
        switch effectiveTool {
        case "create_webhook":
            return WebhookCall(
                kind: .create,
                url: string("url"),
                eventTypes: try stringArray("events"),
                accessoryId: string("accessoryId"),
                token: string("token")
            )
        case "update_webhook":
            return WebhookCall(
                kind: .update,
                url: string("url"),
                eventTypes: try stringArray("events"),
                accessoryId: string("accessoryId"),
                token: string("token"),
                webhookId: string("webhookId")
            )
        case "delete_webhook":
            return WebhookCall(kind: .delete, webhookId: string("webhookId"))
        default:
            return nil
        }
    }

    public enum PlanningError: Error, Equatable, Sendable {
        case invalidURL(String)
        case invalidEventTypes([String])
        case unknownWebhook(String)
        case noChange(String)

        public var message: String {
            switch self {
            case .invalidURL(let detail):
                "Argument “url” is not a valid webhook endpoint: \(detail)."
            case .invalidEventTypes(let given):
                "Argument “events” must be a non-empty array drawn from: "
                    + WebhookConfiguration.EventType.allCases.map(\.rawValue).joined(separator: ", ")
                    + ". Unknown entries: \(given)."
            case .unknownWebhook(let id):
                "No webhook with id \(id). Resolve webhook ids from create_webhook's response."
            case .noChange(let detail):
                "Nothing to change: \(detail)"
            }
        }
    }

    // MARK: - Create

    public static func planCreate(
        url: String,
        eventTypes: [String],
        accessoryId: String?,
        tokenConfigured: Bool,
        configId: String,
        now: Date
    ) throws -> Plan {
        let parsed = try parseURL(url)
        let types = try parseEventTypes(eventTypes)
        let config = WebhookConfiguration(
            id: configId, url: parsed, eventTypes: types, accessoryId: accessoryId, createdAt: now
        )
        return Plan(
            tool: "create_webhook",
            title: "Configure webhook — \(parsed.host ?? parsed.absoluteString)",
            summary: "POST matching home events to \(parsed.absoluteString).",
            isDestructive: false,
            operations: [.configureWebhook(config)],
            entries: [ProposalDiffEntry(
                object: ProposalObjectRef(kind: .webhook, id: configId, name: parsed.host),
                op: .create,
                before: nil,
                after: parsed.absoluteString
            )],
            card: cardLines(for: config, tokenConfigured: tokenConfigured, isNew: true)
        )
    }

    // MARK: - Update

    public static func planUpdate(
        id: String,
        url: String?,
        eventTypes: [String]?,
        accessoryId: String?,
        tokenConfigured: Bool,
        existing: [WebhookConfiguration],
        now: Date
    ) throws -> Plan {
        guard let current = existing.first(where: { $0.id == id }) else {
            throw PlanningError.unknownWebhook(id)
        }
        let parsed = try url.map(parseURL) ?? current.url
        let types = try eventTypes.map(parseEventTypes) ?? current.eventTypes
        let nextAccessory = accessoryId ?? current.accessoryId
        let config = WebhookConfiguration(
            id: current.id, url: parsed, eventTypes: types, accessoryId: nextAccessory, createdAt: current.createdAt
        )
        guard config != current else {
            throw PlanningError.noChange("webhook \(id) already has this configuration")
        }
        return Plan(
            tool: "update_webhook",
            title: "Update webhook — \(parsed.host ?? parsed.absoluteString)",
            summary: "Re-points webhook \(id) at \(parsed.absoluteString).",
            isDestructive: false,
            operations: [.configureWebhook(config)],
            entries: [ProposalDiffEntry(
                object: ProposalObjectRef(kind: .webhook, id: id, name: parsed.host),
                op: .update,
                before: describe(current),
                after: describe(config)
            )],
            card: cardLines(for: config, tokenConfigured: tokenConfigured, isNew: false)
        )
    }

    // MARK: - Delete

    public static func planDelete(id: String, existing: [WebhookConfiguration]) throws -> Plan {
        guard let current = existing.first(where: { $0.id == id }) else {
            throw PlanningError.unknownWebhook(id)
        }
        return Plan(
            tool: "delete_webhook",
            title: "Delete webhook — \(current.url.host ?? current.url.absoluteString)",
            summary: "Stops delivering home events to \(current.url.absoluteString).",
            isDestructive: true,
            operations: [.removeWebhook(webhookId: id)],
            entries: [ProposalDiffEntry(
                object: ProposalObjectRef(kind: .webhook, id: id, name: current.url.host),
                op: .delete,
                before: describe(current),
                after: nil
            )],
            card: [
                ProposalCardLine(.remove, "Webhook \(current.url.absoluteString) — deleted; its delivery token is removed with it."),
            ]
        )
    }

    // MARK: - Parsing and card text

    /// The validated endpoint — internal so the store's token keying runs
    /// the same URL rules the review card was planned against.
    static func parseURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else {
            throw PlanningError.invalidURL("“\(raw)” does not parse as a URL.")
        }
        // Token-authenticated webhooks over plaintext HTTP would broadcast
        // the signature to anyone on the path — loopback is the one
        // plaintext exception (local listeners during development).
        guard scheme == "https" || url.host == "localhost" || url.host == "127.0.0.1" else {
            throw PlanningError.invalidURL("only https endpoints are accepted (loopback http is allowed for local listeners).")
        }
        guard url.host != nil else {
            throw PlanningError.invalidURL("“\(raw)” has no host.")
        }
        return url
    }

    private static func parseEventTypes(_ raw: [String]) throws -> [WebhookConfiguration.EventType] {
        var seen: Set<WebhookConfiguration.EventType> = []
        var types: [WebhookConfiguration.EventType] = []
        for entry in raw {
            guard let type = WebhookConfiguration.EventType(rawValue: entry.lowercased()) else {
                throw PlanningError.invalidEventTypes(raw)
            }
            if seen.insert(type).inserted {
                types.append(type)
            }
        }
        guard !types.isEmpty else { throw PlanningError.invalidEventTypes(raw) }
        return types
    }

    /// Agent-readable one-line description of a configuration — shared with
    /// the evidence collector's read-back.
    static func describe(_ config: WebhookConfiguration) -> String {
        let types = config.eventTypes.map(\.rawValue).joined(separator: ", ")
        let filter = config.accessoryId.map { " (accessory \($0))" } ?? ""
        return "\(config.url.absoluteString) — \(types)\(filter)"
    }

    /// The review card: URL, trigger list, token presence. The token's VALUE
    /// is never here — `tokenConfigured` is the only fact this module holds
    /// about it.
    private static func cardLines(
        for config: WebhookConfiguration, tokenConfigured: Bool, isNew: Bool
    ) -> [ProposalCardLine] {
        var lines: [ProposalCardLine] = []
        lines.append(ProposalCardLine(
            isNew ? .add : .plain,
            "URL: \(config.url.absoluteString)"
        ))
        let types = config.eventTypes.map(\.rawValue).joined(separator: ", ")
        lines.append(ProposalCardLine(.plain, "Delivers: \(types)"))
        if let accessoryId = config.accessoryId {
            lines.append(ProposalCardLine(.plain, "Filtered to accessory \(accessoryId)."))
        }
        lines.append(ProposalCardLine(
            .note,
            tokenConfigured
                ? "Token: configured — stored in the Keychain and used only to sign deliveries; never serialized into a payload."
                : "No token — deliveries are unsigned."
        ))
        lines.append(ProposalCardLine(
            .note,
            "Payloads carry home state only, never credentials."
        ))
        return lines
    }
}
