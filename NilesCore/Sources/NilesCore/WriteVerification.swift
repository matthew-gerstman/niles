import Foundation

/// Derive the inbox result from the evidence recorded after a write.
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
}
