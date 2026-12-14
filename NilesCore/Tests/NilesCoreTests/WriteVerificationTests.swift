import Foundation
import Testing
@testable import NilesCore

/// The three-state write verification vocabulary (spec art_nM0AhJg8, W5/W6):
/// `verified` / `write_failed` / `write_unconfirmed`, and the rule that only
/// a confirmed read-back earns the "applied" badge. An unconfirmed write
/// displayed as success is the named failure these tests exist to prevent.
@Suite struct WriteVerificationTests {

    private func evidence(_ confirmed: Bool, notRun: Bool = false) -> ProposalEvidence {
        ProposalEvidence(
            claim: "Room “Office” exists",
            observed: confirmed ? "Room “Office” contains 1 accessory" : "Room not found after execution",
            confirmed: confirmed, notRun: notRun
        )
    }

    // MARK: - States that earn no badge at all

    @Test func stagedProposalEarnsNoBadge() {
        #expect(
            WriteVerification.of(state: .staged, evidence: []) == nil
        )
    }

    @Test func approvedProposalEarnsNoBadge() {
        #expect(
            WriteVerification.of(state: .approved, evidence: []) == nil
        )
    }

    @Test func deniedProposalEarnsNoBadge() {
        #expect(
            WriteVerification.of(state: .denied, evidence: []) == nil
        )
    }

    @Test func expiredProposalEarnsNoBadge() {
        #expect(
            WriteVerification.of(state: .expired, evidence: []) == nil
        )
    }

    // MARK: - The three states

    @Test func failedProposalIsWriteFailed() {
        #expect(
            WriteVerification.of(state: .failed, evidence: [evidence(false)]) == .writeFailed
        )
    }

    @Test func executedWithAllEvidenceConfirmedIsVerified() {
        #expect(
            WriteVerification.of(state: .executed, evidence: [evidence(true), evidence(true)])
                == .verified
        )
        #expect(WriteVerification.verified.showsAppliedBadge)
    }

    @Test func executedWithUnconfirmedEvidenceIsWriteUnconfirmed() {
        #expect(
            WriteVerification.of(state: .executed, evidence: [evidence(true), evidence(false)])
                == .writeUnconfirmed
        )
    }

    @Test func executedWithNotRunEvidenceIsWriteUnconfirmed() {
        // A forward-only abort left the last entry never attempted — the
        // write is not confirmed, and it is not a failure of the write
        // either: it never ran. Unconfirmed, never success.
        #expect(
            WriteVerification.of(state: .executed, evidence: [evidence(true), evidence(false, notRun: true)])
                == .writeUnconfirmed
        )
    }

    @Test func executedWithEmptyEvidenceIsWriteUnconfirmed() {
        // The read-back itself failed — the honest observation is that
        // nothing was confirmed, never that the write applied.
        #expect(
            WriteVerification.of(state: .executed, evidence: []) == .writeUnconfirmed
        )
    }

    // MARK: - The applied-badge gate

    @Test func onlyVerifiedShowsAppliedBadge() {
        #expect(WriteVerification.verified.showsAppliedBadge)
        #expect(!WriteVerification.writeFailed.showsAppliedBadge)
        #expect(!WriteVerification.writeUnconfirmed.showsAppliedBadge)
    }

    @Test func unconfirmedWriteNeverReadsAsApplied() {
        // The acceptance bar's named failure, asserted directly: an
        // executed proposal whose read-back did not confirm must not
        // render as cleanly applied.
        let proposal = WriteVerification.of(
            state: .executed, evidence: [evidence(false)]
        )
        #expect(proposal == .writeUnconfirmed)
        #expect(proposal?.showsAppliedBadge == false)
    }
}
