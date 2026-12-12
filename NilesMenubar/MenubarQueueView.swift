#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation
import NilesCore

/// The menubar queue's SNAPSHOT BUILDER (spec art_nM0AhJg8, W6). Pure
/// approval surface — it reads proposals the CRUD core already validated
/// and emits plain values only, because the AppKit bridge bundle that
/// renders them cannot link NilesCore (macOS vs macabi binaries): the only
/// things that cross are strings, numbers, arrays, and dictionaries.
///
/// Every decision-bearing decision from the original SwiftUI renderer is
/// preserved: the three `MenubarQueueState` states (queued, empty, partial
/// failure — tested in NilesCoreTests), the per-proposal diff bullets shown
/// BEFORE anything runs, and W5's rule that the applied badge is sent only
/// for a confirmed read-back (write_unconfirmed never renders as applied).
///
/// The bridge-side dumb renderer is `BridgeQueueView` in
/// NilesMenubarBridge/StatusItemController.swift; this dictionary schema is
/// the contract between the two.
enum MenubarQueueSnapshot {
    @MainActor
    static func build(store: LiveNilesStore) -> [String: Any] {
        let queue = store.queue
        let state = MenubarQueueState.of(
            stagedCount: queue.pendingProposals.count,
            destructiveCount: queue.pendingProposals.filter { $0.isDestructive }.count,
            lastBulkOutcome: queue.lastBulkOutcome
        )
        var snapshot: [String: Any] = [
            "serving": NSNumber(value: store.dashboard.serverIsRunning),
            // Device-only serving names its endpoint openly: the loopback
            // binding is the trust boundary, so the URL is not a secret —
            // it is the one fact a human or local agent needs to connect.
            "endpointNote": "localhost:\(MenubarEnvironment.port)/mcp · loopback only — this Mac",
        ]
        switch state {
        case .empty:
            snapshot["state"] = "empty"

        case .queued(let count, let destructiveCount):
            snapshot["state"] = "queued"
            snapshot["countText"] = "◦\(count) staged"
            snapshot["expiresNote"] = "expires in 24h · approving runs read-back per op"
            snapshot["bulkEnabled"] = NSNumber(value: !queue.isApprovingAll)
            if destructiveCount > 0 {
                snapshot["destructiveNote"] = destructiveNote(destructiveCount)
            }
            snapshot["rows"] = queue.pendingProposals.map { row($0, queue: queue) }

        case .partialFailure(let failed, let verifiedCount):
            snapshot["state"] = "partialFailure"
            // Approve All stopped at the failed step: it is named with its
            // HomeKit error, and everything that applied stays undoable —
            // restoring it is the pipeline's conflict-checked revert, never
            // a rewind.
            snapshot["failures"] = failed.map { failure in
                [
                    "title": failedTitle(failure),
                    "message": failure.errorMessage,
                    // The failed proposal is terminal — the store dropped its
                    // operations, so re-staging it is the agent's job. The row
                    // names the failure rather than faking a retry.
                    "restageNote": restageNote(failure),
                ]
            }
            snapshot["verifiedSummary"] = verifiedSummary(verifiedCount)
        }
        return snapshot
    }

    // MARK: - Row builder (mirrors the original MenubarProposalRow)

    @MainActor
    private static func row(_ proposal: NilesProposal, queue: LiveQueueStore) -> [String: Any] {
        let inFlight = queue.decisionsInFlight[proposal.id]
        let verification = WriteVerification.of(proposal)
        let bullets = ProposalQueueSummary.bullets(
            from: proposal.orderedChanges.map { $0.text }
        )
        var result: [String: Any] = [
            "id": proposal.id,
            "title": proposal.title,
            "bullets": bullets.lines,
            "overflow": NSNumber(value: bullets.overflowCount),
        ]
        // The applied badge ONLY travels for a confirmed read-back —
        // write_unconfirmed blocks it (W5's rule).
        if let verification, verification.showsAppliedBadge {
            result["badge"] = "applied ✓"
            result["badgeColor"] = "green"
        } else if verification == .writeFailed {
            result["badge"] = "write_failed"
            result["badgeColor"] = "red"
        } else if verification == .writeUnconfirmed {
            result["badge"] = "write_unconfirmed"
            result["badgeColor"] = "orange"
        }
        if proposal.isDestructive {
            result["destructive"] = "Destructive"
        }
        if let staleReason = proposal.staleReason {
            result["staleNote"] = staleReason
        }
        if let failure = queue.decisionFailures[proposal.id] {
            result["failureNote"] = failure
        }
        if proposal.isPending {
            result["actions"] = ["approve", "deny"]
        } else if queue.undoStates[proposal.id] == .idle {
            result["actions"] = ["undo"]
        }
        if let inFlight {
            result["inFlight"] = inFlight == .approving ? "Approving…" : "Denying…"
        }
        return result
    }

    // MARK: - Text builders (string interpolation lives here, keyed paths
    // never leave this file)

    private static func failedTitle(_ failure: MenubarBulkFailure) -> String {
        failure.title + " — write_failed"
    }

    private static func restageNote(_ failure: MenubarBulkFailure) -> String {
        "Ask your agent to re-stage “" + failure.title + "”."
    }

    private static func verifiedSummary(_ count: Int) -> String {
        let noun = count == 1 ? "step" : "steps"
        return "\(count) \(noun) applied and verified."
    }

    private static func destructiveNote(_ count: Int) -> String {
        let noun = count == 1 ? "change" : "changes"
        return "\(count) destructive \(noun) — review before approving."
    }
}
#endif
