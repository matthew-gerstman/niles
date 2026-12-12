#if os(macOS) || targetEnvironment(macCatalyst)
import SwiftUI
import NilesCore

/// The menubar popover: the approval queue (spec art_nM0AhJg8, W6). Pure
/// approval surface — it renders proposals the CRUD core already validated
/// and routes every decision through the same pipeline the phone uses.
/// The three decision-bearing states (queued, empty, partial failure) are
/// the pure `MenubarQueueState` derivation, tested in NilesCoreTests; this
/// view only renders what it says.
///
/// Every row shows exactly what will run BEFORE anything does (the diff
/// bullets), the Approve All button runs the store's sequential apply with
/// per-proposal evidence, and the partial-failure banner names the failed
/// step and offers Undo-all over the already-applied ones.
struct MenubarQueueView: View {
    let store: LiveNilesStore

    var body: some View {
        let queue = store.queue
        let state = MenubarQueueState.of(
            stagedCount: queue.pendingProposals.count,
            destructiveCount: queue.pendingProposals.filter { $0.isDestructive }.count,
            lastBulkOutcome: queue.lastBulkOutcome
        )
        return VStack(alignment: .leading, spacing: 12) {
            header(state: state)
            content(state)
            servingRow
        }
        .padding(12)
        .frame(width: 320)
    }

    // MARK: - Header

    @ViewBuilder
    private func header(state: MenubarQueueState) -> some View {
        HStack {
            Text("Niles").font(.headline)
            Spacer()
            switch state {
            case .queued(let count, _):
                Text(countText(count)).font(.caption).foregroundStyle(.secondary)
            case .partialFailure:
                Text("⚠ partial failure").font(.caption).foregroundStyle(.red)
            case .empty:
                Text("◦0").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func countText(_ count: Int) -> String {
        "◦\(count) staged"
    }

    // MARK: - The three states

    @ViewBuilder
    private func content(_ state: MenubarQueueState) -> some View {
        switch state {
        case .empty:
            // No blank panel: the empty state says so and points back at
            // the menubar icon — agents may stage while you watch.
            VStack(alignment: .leading, spacing: 4) {
                Text("Queue clear — nothing staged")
                    .font(.subheadline)
                Text("Agents may stage while you watch; the house glyph in the menu bar shows the count.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case .queued(_, let destructiveCount):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button("Approve All") { store.queue.approveAll() }
                        .disabled(store.queue.isApprovingAll)
                    Button("Deny All", role: .destructive) { store.queue.denyAll() }
                        .disabled(store.queue.isApprovingAll)
                }
                Text(expiresNote)
                    .font(.caption2).foregroundStyle(.secondary)
                ForEach(store.queue.pendingProposals) { proposal in
                    MenubarProposalRow(
                        proposal: proposal,
                        queue: store.queue
                    )
                }
                if destructiveCount > 0 {
                    Text(destructiveNote(destructiveCount))
                        .font(.caption).foregroundStyle(.red)
                }
            }

        case .partialFailure(let failed, let verifiedCount):
            VStack(alignment: .leading, spacing: 8) {
                // Approve All stopped at the failed step: it is named with
                // its HomeKit error, and everything that applied stays
                // undoable — restoring it is the pipeline's conflict-checked
                // revert, never a rewind.
                ForEach(failed, id: \.proposalId) { failure in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(failedTitle(failure))
                            .font(.subheadline).foregroundStyle(.red)
                        Text(failure.errorMessage)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(verifiedSummary(verifiedCount))
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Undo all") {
                        for id in store.queue.lastBulkOutcome?.appliedIds ?? [] {
                            store.queue.undo(id)
                        }
                        store.queue.clearBulkOutcome()
                    }
                }
                ForEach(failed, id: \.proposalId) { failure in
                    // The failed proposal is terminal — the store dropped
                    // its operations, so re-staging it is the agent's job.
                    // The row names the failure rather than faking a retry.
                    Text(restageNote(failure))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Text builders (string interpolation lives here, keyed paths
    // never leave this file)

    private func failedTitle(_ failure: MenubarBulkFailure) -> String {
        failure.title + " — write_failed"
    }

    private func restageNote(_ failure: MenubarBulkFailure) -> String {
        "Ask your agent to re-stage “" + failure.title + "”."
    }

    private func verifiedSummary(_ count: Int) -> String {
        let noun = count == 1 ? "step" : "steps"
        return "\(count) \(noun) applied and verified."
    }

    private func destructiveNote(_ count: Int) -> String {
        let noun = count == 1 ? "change" : "changes"
        return "\(count) destructive \(noun) — review before approving."
    }

    /// The expiry note the mock pins: approvals run read-back per op, and
    /// staged proposals expire.
    private var expiresNote: String {
        "expires in 24h · approving runs read-back per op"
    }

    // MARK: - Serving

    /// The Mac instance's serving consent surface — the same persisted
    /// answer the phone's first-open sheet writes; the toggle doubles as
    /// the kill switch, as on the phone.
    @ViewBuilder
    private var servingRow: some View {
        Toggle("Serving on the local network", isOn: Binding(
            get: { store.dashboard.serverIsRunning },
            set: { store.dashboard.setServerRunning($0) }
        ))
        .toggleStyle(.switch)
        .font(.caption)
    }
}

/// One proposal row: what will run (bullets), its verification badge, and
/// its per-proposal decisions.
struct MenubarProposalRow: View {
    let proposal: NilesProposal
    let queue: LiveQueueStore

    var body: some View {
        let inFlight = queue.decisionsInFlight[proposal.id]
        let verification = WriteVerification.of(proposal)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(proposal.title).font(.subheadline)
                Spacer()
                // The applied badge ONLY renders for a confirmed
                // read-back — write_unconfirmed blocks it (W5's rule).
                if let verification, verification.showsAppliedBadge {
                    Text("applied ✓").font(.caption2).foregroundStyle(.green)
                } else if verification == .writeFailed {
                    Text("write_failed").font(.caption2).foregroundStyle(.red)
                } else if verification == .writeUnconfirmed {
                    Text("write_unconfirmed").font(.caption2).foregroundStyle(.orange)
                }
            }
            // Exactly what will run, before anything does.
            let bullets = ProposalQueueSummary.bullets(
                from: proposal.orderedChanges.map { $0.text }
            )
            ForEach(Array(bullets.lines.enumerated()), id: \.offset) { _, line in
                Text("• " + line).font(.caption).foregroundStyle(.secondary)
            }
            if bullets.overflowCount > 0 {
                Text("+" + String(bullets.overflowCount) + " more")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if proposal.isDestructive {
                Text("Destructive").font(.caption2).foregroundStyle(.red)
            }
            if let staleReason = proposal.staleReason {
                Text(staleReason).font(.caption2).foregroundStyle(.orange)
            }
            if let failure = queue.decisionFailures[proposal.id] {
                Text(failure).font(.caption2).foregroundStyle(.red)
            }
            HStack(spacing: 8) {
                if proposal.isPending {
                    Button("Approve") { queue.approve(proposal.id) }
                        .disabled(inFlight != nil)
                    Button("Deny", role: .destructive) { queue.deny(proposal.id) }
                        .disabled(inFlight != nil)
                } else if queue.undoStates[proposal.id] == .idle {
                    Button("Undo") { queue.undo(proposal.id) }
                }
                if inFlight != nil {
                    Text(inFlight == .approving ? "Approving…" : "Denying…")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .font(.caption)
        }
        .padding(.vertical, 2)
    }
}
#endif
