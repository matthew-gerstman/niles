import Foundation

/// Which configuration object a diff entry touches (the spec's object ref).
public struct ProposalObjectRef: Codable, Sendable, Equatable, Hashable {
    public enum Kind: String, Codable, Sendable {
        case room, zone, scene, serviceGroup, accessory, trigger
        /// Device-local webhook configuration — not a HomeKit object; the
        /// revalidation "still exists" check skips it (existence was already
        /// validated at stage time against the executor's config list).
        case webhook
    }

    public let kind: Kind
    /// Empty for creates — the id does not exist until approval runs.
    public let id: String
    public let name: String?

    public init(kind: Kind, id: String, name: String?) {
        self.kind = kind
        self.id = id
        self.name = name
    }
}

/// One per-object change in a proposal (the spec's `ProposalDiff`): what
/// object, what operation, and the human-readable before/after values.
public struct ProposalDiffEntry: Codable, Sendable, Equatable, Hashable {
    public enum Op: String, Codable, Sendable {
        case create, rename, delete, move, addMembers, removeMembers, update
    }

    public let object: ProposalObjectRef
    public let op: Op
    public let before: String?
    public let after: String?

    public init(object: ProposalObjectRef, op: Op, before: String?, after: String?) {
        self.object = object
        self.op = op
        self.before = before
        self.after = after
    }
}

/// A rendered line of the review card, mirroring the mockup's diff styling:
/// additions green, removals red, warnings amber, context neutral.
public struct ProposalCardLine: Codable, Sendable, Equatable, Hashable {
    public enum Kind: String, Codable, Sendable {
        case add, remove, note, plain
    }

    public let kind: Kind
    public let text: String

    public init(_ kind: Kind, _ text: String) {
        self.kind = kind
        self.text = text
    }
}

/// The staging dry-check outcome (the spec's `ValidationResult`). Invalid
/// proposals are rejected before a human sees a card, so stored proposals
/// always record a passing check.
public struct ProposalValidation: Codable, Sendable, Equatable, Hashable {
    public let passed: Bool
    /// Per-action details when the check failed; empty when it passed.
    public let messages: [String]

    public init(passed: Bool, messages: [String] = []) {
        self.passed = passed
        self.messages = messages
    }

    public static let passed = ProposalValidation(passed: true)
}

/// The read-back verification state of one evidence entry (spec art_nM0AhJg8,
/// W5 — the three-state vocabulary, adopted from HomeClaw's hardening):
/// `verified` (a fresh read matched), `write_failed` (HomeKit errored), and
/// `write_unconfirmed` (HomeKit accepted the write but no confirming read
/// came back in window). Not a rename of the old booleans — it is a state
/// machine in the evidence path: unconfirmed is NEVER success, blocks the
/// "applied" badge in every client that renders proposals, and asks for a
/// fresh read (which the pipeline's reconfirm promotes to `verified`).
public enum ProposalVerification: String, Codable, Sendable, Equatable, Hashable {
    /// The post-execution read-back matched the claim.
    case verified
    /// HomeKit rejected the operation — the write did not take.
    case writeFailed = "write_failed"
    /// HomeKit accepted the write, but the read-back did not (or could not)
    /// confirm it. Needs a fresh read before retry; never renders as
    /// cleanly applied.
    case writeUnconfirmed = "write_unconfirmed"
    /// A forward-only batch aborted before this entry was ever attempted.
    case notRun = "not_run"
}

/// Post-execution read-back (the spec's `Evidence`): what the change claimed,
/// what the home actually showed afterwards, and whether they agree —
/// as an explicit verification state (see `ProposalVerification`).
/// `confirmed` is computed from the re-read graph, never declared — evidence
/// that merely sounds right is not evidence.
public struct ProposalEvidence: Codable, Sendable, Equatable, Hashable {
    public let claim: String
    public let observed: String
    public let verification: ProposalVerification

    /// The entry's read-back agreed — the only state that counts as success.
    public var confirmed: Bool { verification == .verified }
    /// True when a forward-only batch aborted before this entry ever ran.
    public var notRun: Bool { verification == .notRun }

    public init(claim: String, observed: String, verification: ProposalVerification) {
        self.claim = claim
        self.observed = observed
        self.verification = verification
    }

    /// The boolean spelling the collector and UI previews still speak —
    /// a mismatch on a ran entry maps to `writeUnconfirmed` (accepted but
    /// unconfirmed), never to success; `notRun` maps to `.notRun`.
    public init(claim: String, observed: String, confirmed: Bool, notRun: Bool = false) {
        let verification: ProposalVerification =
            notRun ? .notRun : (confirmed ? .verified : .writeUnconfirmed)
        self.init(claim: claim, observed: observed, verification: verification)
    }

    private enum CodingKeys: String, CodingKey {
        case claim, observed, confirmed, notRun, verification
    }

    /// Snapshots written before the verification state existed describe
    /// entries the old booleans already classified — `confirmed` stays in
    /// the file for them, and the decode maps: notRun → .notRun, confirmed
    /// → .verified, everything else → .writeUnconfirmed. (A legacy
    /// unconfirmed entry cannot be told apart from a HomeKit error after
    /// the fact — both blocked the applied badge before, and both still
    /// block it now; the distinction only sharpens for new evidence.)
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        claim = try container.decode(String.self, forKey: .claim)
        observed = try container.decode(String.self, forKey: .observed)
        if let stored = try container.decodeIfPresent(ProposalVerification.self, forKey: .verification) {
            verification = stored
        } else {
            let ran = try container.decode(Bool.self, forKey: .confirmed)
            let neverRan = try container.decodeIfPresent(Bool.self, forKey: .notRun) ?? false
            verification = neverRan ? .notRun : (ran ? .verified : .writeUnconfirmed)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(claim, forKey: .claim)
        try container.encode(observed, forKey: .observed)
        // The booleans ride along so older readers of a newer file keep the
        // same view (and so the file stays diffable against pre-W5 state).
        try container.encode(confirmed, forKey: .confirmed)
        try container.encode(notRun, forKey: .notRun)
        try container.encode(verification, forKey: .verification)
    }
}

/// The proposal envelope every mutating tool stages (the spec's `Proposal`).
///
/// Nothing here mutates HomeKit — it is the review-card payload the agent's
/// request turns into. The store is the only writer of the mutable fields.
public struct Proposal: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let tool: String
    public let title: String
    /// One-line, human-readable summary ("Create scene 'Movie Night' with 3 actions").
    public let summary: String
    /// Destructive proposals (room/scene/group deletion) get the danger
    /// treatment on the card.
    public let isDestructive: Bool
    public let entries: [ProposalDiffEntry]
    /// Rendered review-card lines, including blast-radius notes.
    public internal(set) var card: [ProposalCardLine]
    public let validation: ProposalValidation
    public let createdAt: Date
    public let expiresAt: Date
    public internal(set) var state: ProposalState
    public internal(set) var evidence: [ProposalEvidence]
    public internal(set) var error: String?
    /// Set on a revert proposal: the id of the executed proposal this
    /// proposal's operations undo. Nil for every normally staged proposal.
    public internal(set) var cancellationReason: String? = nil
    public internal(set) var clientName: String? = nil
    public internal(set) var revertsProposalId: String? = nil

    /// True when the proposal executed AND every ran entry's read-back
    /// verified (W5). Unconfirmed evidence never renders as cleanly
    /// applied — clients gate the "applied" badge on this, not on the
    /// state alone. (Entries that never ran — an aborted batch's tail —
    /// don't block it; the failure that stopped them has its own badge.)
    public var isCleanlyApplied: Bool {
        WriteVerification.of(self) == .verified
    }

    public init(
        id: String,
        tool: String,
        title: String,
        summary: String,
        isDestructive: Bool,
        entries: [ProposalDiffEntry],
        card: [ProposalCardLine],
        validation: ProposalValidation,
        createdAt: Date,
        expiresAt: Date
    ) {
        self.id = id
        self.tool = tool
        self.title = title
        self.summary = summary
        self.isDestructive = isDestructive
        self.entries = entries
        self.card = card
        self.validation = validation
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.state = .staged
        self.evidence = []
        self.error = nil
    }
}

/// What planning produced for one agent request: the operations approval
/// would run, plus everything the review card shows. Pure data — producing
/// it has no side effects, and staging it is the store's job.
public struct Plan: Sendable, Equatable {
    public let tool: String
    public let title: String
    public let summary: String
    public let isDestructive: Bool
    public let operations: [HomeKitOperation]
    public let entries: [ProposalDiffEntry]
    public let card: [ProposalCardLine]
    public let validation: ProposalValidation

    public init(
        tool: String,
        title: String,
        summary: String,
        isDestructive: Bool,
        operations: [HomeKitOperation],
        entries: [ProposalDiffEntry],
        card: [ProposalCardLine],
        validation: ProposalValidation = .passed
    ) {
        self.tool = tool
        self.title = title
        self.summary = summary
        self.isDestructive = isDestructive
        self.operations = operations
        self.entries = entries
        self.card = card
        self.validation = validation
    }
}
