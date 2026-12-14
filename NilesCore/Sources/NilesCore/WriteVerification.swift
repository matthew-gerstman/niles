import Foundation

/// The three-state write verification vocabulary (spec art_nM0AhJg8, W5/W6):
/// what a proposal's read-back evidence actually says about the write.
///
/// A pure derivation over the state and evidence the pipeline already
/// records. It is the gate every proposal-rendering surface (the iPhone
/// queue, the W6 menubar popover) uses to decide whether a proposal may
/// render as cleanly applied:
///
/// - `verified` — a fresh read matched. The one state the "applied" badge
///   may render.
/// - `write_failed` — HomeKit errored during execution. Never success.
/// - `write_unconfirmed` — the write was accepted but the read-back never
///   confirmed it: a failed or never-run evidence entry, or no evidence at
///   all. Never success either — it needs a fresh read before retry, and
///   it BLOCKS the "applied" badge in every client that renders proposals.
///
/// When the fuller per-evidence vocabulary lands (W5), this derivation is
/// the single seam to widen; every client gates on `showsAppliedBadge`
/// rather than re-deriving from booleans.
public enum WriteVerification: Equatable, Sendable {

    case verified
    case writeFailed
    case writeUnconfirmed

    /// Whether this state earns the "applied" badge. Only a confirmed
    /// read-back is success — an unconfirmed write displayed as applied is
    /// the acceptance bar's named failure.
    public var showsAppliedBadge: Bool {
        self == .verified
    }

    /// Nil when no write was attempted (staged, still deciding) or the
    /// proposal ended without touching the home (denied, expired) — there
    /// is nothing to verify.
    public static func of(
        state: ProposalState, evidence: [ProposalEvidence]
    ) -> WriteVerification? {
        switch state {
        case .staged, .approved, .denied, .expired:
            return nil
        case .failed:
            return .writeFailed
        case .executed:
            // Executed with an empty evidence list means the read-back
            // itself failed (the executor's own honesty rule) — unconfirmed,
            // never success.
            let confirmed = !evidence.isEmpty && evidence.allSatisfy(\.confirmed)
            return confirmed ? .verified : .writeUnconfirmed
        }
    }

    /// The store's envelope form — what `approveAll()` returns and what the
    /// menubar's bulk outcome carries per step.
    public static func of(_ proposal: Proposal) -> WriteVerification? {
        of(state: proposal.state, evidence: proposal.evidence)
    }

    /// The app-layer row form — what the queue stores render.
    public static func of(_ proposal: NilesProposal) -> WriteVerification? {
        of(state: proposal.state, evidence: proposal.evidence)
    }
}
