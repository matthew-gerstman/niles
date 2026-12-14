import Foundation

/// One line of a proposal's human-readable diff, as rendered on review cards.
public struct ProposalDiffLine: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// A line being added — green treatment.
        case add
        /// A line being removed — red treatment.
        case remove
        /// A blast-radius or validation warning — amber treatment.
        case note
        /// Neutral context, only shown in the detail sheet.
        case plain
    }

    public let id = UUID()
    public let kind: Kind
    public let text: String

    public init(_ kind: Kind, _ text: String) {
        self.kind = kind
        self.text = text
    }
}

/// A staged write proposal. Nothing in here mutates HomeKit — it is the
/// review-card payload the agent's request turns into.
public struct NilesProposal: Identifiable, Hashable, Sendable {
    public let id: String
    public let tool: String
    public let title: String
    public let agentName: String
    public let createdAt: Date
    /// Destructive proposals (room/zone/scene deletion) get the danger treatment:
    /// red edge on the card, danger-styled Deny in the detail sheet.
    public let isDestructive: Bool
    /// Post-execution read-back evidence, structured: what each change
    /// claimed, what the home actually showed, and whether they agree.
    /// Empty until the proposal executes.
    public let evidence: [ProposalEvidence]
    public var isCleanlyApplied: Bool { WriteVerification.of(state: state, evidence: evidence) == .verified }
    /// Diff lines shown on the queue card.
    public let diff: [ProposalDiffLine]
    /// Extra context lines shown only in the detail sheet.
    public var context: [ProposalDiffLine] = []
    /// The proposal's change lines in original card order — the detail
    /// sheet's single source of order. Batches stage one banner line per
    /// operation followed by that operation's lines; the sheet groups on
    /// exactly that sequence. Live proposals always carry it; fixtures
    /// predating the redesign set only diff/context, which the computed
    /// fallback below keeps rendering.
    public var changes: [ProposalDiffLine] = []
    /// The launch-revalidation reason a reloaded staged proposal can no
    /// longer be approved — its target object left the home. Rendered on
    /// the queue row; nil for everything else.
    public var staleReason: String? = nil

    /// True for a batch proposal (`stage_batch`): one review card for many
    /// staged writes. A batch's first diff line is the first operation's
    /// own summary — information the batch title ("Batch: 2 changes") does
    /// not carry — so rows render it. A single-op proposal's first diff
    /// line merely restates the title, so its row renders title + status +
    /// timestamp with nothing duplicative (2026-11-12 declutter).
    public var isBatch: Bool { tool == ProposalStore.batchToolName }

    /// Ordered change lines for the detail sheet: the card order when the
    /// store supplied it, else the legacy diff-then-context concatenation
    /// (pre-redesign fixtures).
    public var orderedChanges: [ProposalDiffLine] { changes.isEmpty ? diff + context : changes }

    public var isPending: Bool { state == .staged }
    /// Defaults to staged — every proposal enters the pipeline staged.
    public var state: ProposalState = .staged
    /// Set on a revert proposal: the id of the executed proposal it reverts.
    public var revertsProposalId: String?

    /// The package boundary: the implicit memberwise initializer is
    /// internal, so the app (previews, fixtures) needs this explicit one.
    public init(
        id: String,
        tool: String,
        title: String,
        agentName: String,
        createdAt: Date,
        isDestructive: Bool,
        evidence: [ProposalEvidence],
        diff: [ProposalDiffLine],
        context: [ProposalDiffLine] = [],
        changes: [ProposalDiffLine] = [],
        staleReason: String? = nil,
        state: ProposalState = .staged,
        revertsProposalId: String? = nil
    ) {
        self.id = id
        self.tool = tool
        self.title = title
        self.agentName = agentName
        self.createdAt = createdAt
        self.isDestructive = isDestructive
        self.evidence = evidence
        self.diff = diff
        self.context = context
        self.changes = changes
        self.staleReason = staleReason
        self.state = state
        self.revertsProposalId = revertsProposalId
    }
}

/// An agent seen on the LAN, for the dashboard and pairing lists.
public struct AgentConnection: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let detail: String
    public let isActive: Bool
}

/// What kind of graph entity a Home row represents. Only rows carrying a
/// kind and entity id can stage actions — the swipe actions map a row to the
/// same write tool call an agent would make.
public enum HomeRowKind: Hashable, Sendable {
    case room, zone, scene, trigger
}

/// A user-initiated action on a Home row. Rename carries no payload: the
/// screen collects the new name in an alert and passes it to the stage call.
public enum HomeRowAction: Hashable, Sendable {
    case run
    case rename
    case delete
    case setArmed(Bool)

    /// Label and glyph for the swipe buttons.
    public var title: String {
        switch self {
        case .run: return "Run"
        case .rename: return "Rename"
        case .delete: return "Delete"
        case .setArmed(true): return "Arm"
        case .setArmed(false): return "Disarm"
        }
    }

    public var systemImage: String {
        switch self {
        case .run: return "play.fill"
        case .rename: return "pencil"
        case .delete: return "trash"
        case .setArmed(true): return "shield.fill"
        case .setArmed(false): return "shield.slash.fill"
        }
    }
}

/// One row of the home graph. All four graph sections render the
/// same row shape; disabled rows (e.g. an off trigger) gray out and show an
/// OFF tag instead of a count. `kind` + `entityId` make a row actionable:
/// the swipe actions stage write-tool proposals against that entity.
public struct HomeRow: Identifiable, Hashable, Sendable {
    public let id = UUID()
    public let name: String
    public let subtitle: String
    public let systemImage: String
    public var trailingCount: Int?
    public var isEnabled: Bool = true
    public var kind: HomeRowKind?
    public var entityId: String?

    public init(
        name: String,
        subtitle: String,
        systemImage: String,
        trailingCount: Int? = nil,
        isEnabled: Bool = true,
        kind: HomeRowKind? = nil,
        entityId: String? = nil
    ) {
        self.name = name
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.trailingCount = trailingCount
        self.isEnabled = isEnabled
        self.kind = kind
        self.entityId = entityId
    }

    /// Whether this row can stage any action (has both kind and entity id).
    public var isActionable: Bool { kind != nil && entityId != nil }

    /// The swipe-right action: Run for scenes, Arm/Disarm for triggers
    /// (the opposite of its current state). Rooms and zones have no quick
    /// action — their structural changes live in the Queue.
    public var primaryAction: HomeRowAction? {
        guard isActionable else { return nil }
        switch kind {
        case .scene: return .run
        case .trigger: return .setArmed(!isEnabled)
        case .room, .zone: return nil
        case nil: return nil
        }
    }

    /// The quick actions for the row menu and context menu, per row kind:
    /// Run for scenes, Arm/Disarm for triggers. Rename and delete are
    /// deliberately absent — HomeKit structural management is not a
    /// Home-tab quick action; those changes are reviewed in the Queue like
    /// everything else (agents still stage them via the MCP write tools).
    public var quickActions: [HomeRowAction] {
        guard isActionable else { return [] }
        switch kind {
        case .scene: return [.run]
        case .trigger: return [.setArmed(!isEnabled)]
        case .room, .zone: return []
        case nil: return []
        }
    }

    /// The staged write tool this action maps to, with its decoded
    /// arguments — the same call the agent's write tool would make, so the
    /// proposal lands in the queue as a normal review card. Nil when the
    /// row kind has no tool for the action (e.g. HomeKit has no trigger
    /// rename).
    public func stageRequest(for action: HomeRowAction, newName: String?) -> (tool: String, arguments: [String: ToolArgument])? {
        guard let kind, let entityId else { return nil }
        let id = ToolArgument.string(entityId)
        switch (kind, action) {
        case (.scene, .run):
            return ("execute_scene", ["sceneId": id])
        case (.scene, .rename):
            return ("rename_scene", ["sceneId": id, "name": .string(newName ?? "")])
        case (.scene, .delete):
            return ("delete_scene", ["sceneId": id])
        case (.trigger, .setArmed(let enabled)):
            return ("set_trigger_state", ["triggerId": id, "enabled": .bool(enabled)])
        case (.trigger, .delete):
            return ("delete_trigger", ["triggerId": id])
        case (.room, .rename):
            return ("rename_room", ["roomId": id, "name": .string(newName ?? "")])
        case (.room, .delete):
            return ("delete_room", ["roomId": id])
        case (.zone, .rename):
            return ("rename_zone", ["zoneId": id, "name": .string(newName ?? "")])
        case (.zone, .delete):
            return ("delete_zone", ["zoneId": id])
        default:
            return nil
        }
    }
}

/// A titled section of the home graph (Rooms, Zones, Scenes, Triggers).
public struct HomeSection: Identifiable, Hashable, Sendable {
    public var id: String { title }
    public let title: String
    public let rows: [HomeRow]
}

/// Relative timestamps like "2 min ago" / "now", deterministic and pure so
/// previews and tests stay stable.
public enum RelativeTime {
    public static func label(for date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "now" }
        let minutes = Int(seconds) / 60
        if minutes < 60 { return "\(minutes) min ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) hr ago" }
        return "\(hours / 24) d ago"
    }
}
