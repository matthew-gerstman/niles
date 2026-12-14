import Foundation

/// The menubar popover's decision-bearing states — the spec mock's three
/// faces of the queue (spec art_nM0AhJg8, W6): queued, empty, and partial
/// failure from Approve All. Pure derivation so the rendering rules are
/// directly testable (the menubar app target ships without tests by the
/// same policy as the phone app; the logic lives here where the suite can
/// pin it).
public enum MenubarQueueState: Equatable, Sendable {

    /// Queue clear — nothing staged.
    case empty

    /// Staged proposals waiting, destructive count included for the
    /// danger treatment. Every row renders what will run before anything
    /// does — the popover never shows a bare count.
    case queued(stagedCount: Int, destructiveCount: Int)

    /// The last bulk approval stopped at a failed step: the failed
    /// proposals are named with their HomeKit error, the verified count
    /// says how far the run got. Already-applied steps stay undoable —
    /// restoring them is the popover's Undo-all affordance over the
    /// store's per-item, conflict-checked revert.
    case partialFailure(failed: [MenubarBulkFailure], verifiedCount: Int)

    /// Derives the popover's state from the staged count and the outcome
    /// of the last bulk run. A partial failure outranks the queued
    /// display — the failure is the thing the human must see — until a
    /// new staged proposal arrives or the user acts on it (the queue
    /// store clears the outcome then).
    public static func of(
        stagedCount: Int, destructiveCount: Int, lastBulkOutcome: MenubarBulkOutcome?
    ) -> MenubarQueueState {
        if let outcome = lastBulkOutcome, outcome.isPartialFailure {
            return .partialFailure(failed: outcome.failed, verifiedCount: outcome.verifiedCount)
        }
        if stagedCount > 0 {
            return .queued(stagedCount: stagedCount, destructiveCount: destructiveCount)
        }
        return .empty
    }
}

/// One failed step of a bulk apply, named the way the spec mock does —
/// "Dim Kitchen — write_failed" with the HomeKit error beside it.
public struct MenubarBulkFailure: Equatable, Sendable {
    public let proposalId: String
    public let title: String
    /// The HomeKit failure text, verbatim from the proposal's error record.
    public let errorMessage: String

    public init(proposalId: String, title: String, errorMessage: String) {
        self.proposalId = proposalId
        self.title = title
        self.errorMessage = errorMessage
    }
}

/// What one bulk run (`approveAll` / `denyAll`) produced: the applied and
/// failed steps with their verification states, derived from the store's
/// returned envelopes — the app-layer row type drops a failed proposal's
/// error text, and the failure must be named, not paraphrased.
public struct MenubarBulkOutcome: Equatable, Sendable {

    public struct Step: Equatable, Sendable {
        public let proposalId: String
        public let title: String
        public let verification: WriteVerification?

        public init(proposalId: String, title: String, verification: WriteVerification?) {
            self.proposalId = proposalId
            self.title = title
            self.verification = verification
        }
    }

    /// The steps that executed. Only `.verified` steps may render the
    /// "applied" badge — an unconfirmed step renders its verification
    /// state instead (W5's rule, enforced through `WriteVerification`).
    public let applied: [Step]
    /// The steps HomeKit rejected, in run order.
    public let failed: [MenubarBulkFailure]

    public var isPartialFailure: Bool { !failed.isEmpty }
    public var verifiedCount: Int {
        applied.filter { $0.verification == .verified }.count
    }
    /// Applied steps whose write was accepted but never confirmed — the
    /// ones the applied badge must NOT render.
    public var unconfirmedCount: Int {
        applied.filter { $0.verification == .writeUnconfirmed }.count
    }
    /// The executed proposals a restoring Undo-all would revert, in run
    /// order. The queue store's per-item undo re-checks conflicts, so a
    /// diverged home refuses there.
    public var appliedIds: [String] {
        applied.map { $0.proposalId }
    }

    /// Builds the outcome from one bulk run's returned envelopes, in run
    /// order. Empty results (nothing was staged) yield an outcome with no
    /// steps — never a partial failure.
    public init(bulkResults: [Proposal]) {
        var applied: [Step] = []
        var failed: [MenubarBulkFailure] = []
        for proposal in bulkResults {
            switch proposal.state {
            case .executed:
                applied.append(Step(
                    proposalId: proposal.id,
                    title: proposal.title,
                    verification: WriteVerification.of(proposal)
                ))
            case .failed:
                failed.append(MenubarBulkFailure(
                    proposalId: proposal.id,
                    title: proposal.title,
                    errorMessage: proposal.error ?? "HomeKit reported an unknown failure."
                ))
            default:
                // A bulk run's steps are all approved-then-terminal;
                // nothing else can appear here.
                continue
            }
        }
        self.applied = applied
        self.failed = failed
    }
}
