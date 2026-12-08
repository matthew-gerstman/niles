import SwiftUI
import NilesCore

/// The review surface: proposal cards in a horizontal shelf, and the focused
/// card's diff and evidence expanded in the detail pane below. The verdict
/// affordances follow the iOS sheet's rule exactly — staged shows Approve
/// (prominent green) and Deny (destructive red); an executed proposal that
/// still offers Undo shows that single affordance; anything else shows no
/// verdict button at all. Every action routes through the existing
/// `LiveQueueStore` calls — no new pipeline code.
struct TVQueueShelf: View {
    @State var store: LiveNilesStore
    /// Screenshot hook: `-UIProposalDetail <id|tool>` — preselect this
    /// proposal in the detail pane, resolved with the iOS root's fallback
    /// chain (exact id, then tool with evidence, then any with evidence,
    /// then tool alone).
    var initialSelection: String?
    @Environment(\.dismiss) private var dismiss

    /// Reviewable rows: staged proposals first (queue order), then executed
    /// ones that still offer Undo, then failures. A failed proposal stays
    /// reviewable so its refusal renders in plain language — on tvOS a
    /// structural write is refused at execution with recorded evidence, and
    /// the card must say what happened, never pretend it executed. Decided
    /// (approved/denied/expired) rows are history, not decisions.
    private var reviewable: [NilesProposal] {
        store.queue.pendingProposals
            + store.queue.proposals.filter { executed in
                LiveQueueStore.undoAvailable(for: executed, proposals: store.queue.proposals)
            }
            + store.queue.proposals.filter { $0.state == .failed }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 28) {
                shelfHeader
                if reviewable.isEmpty {
                    emptyState
                } else {
                    shelf
                    detailPane
                }
            }
            .padding(60)
        }
    }

    private var shelfHeader: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Queue")
                    .font(.largeTitle.bold())
                Text(reviewable.isEmpty
                    ? "Nothing is waiting for a decision"
                    : "\(store.queue.pendingProposals.count) staged · \(reviewable.count - store.queue.pendingProposals.count) undoable")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Done") { dismiss() }
            .labelStyle(.titleAndIcon)
        }
    }

    /// The horizontal card shelf. Focus IS selection: the focused card's
    /// diff and evidence render in the pane below. Each card is a focus
    /// target bound to `focusedId`; moving focus to a card selects it, and
    /// the tap gesture keeps mouse/simulator QA working.
    private var shelf: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 28) {
                ForEach(reviewable) { proposal in
                    TVProposalCard(proposal: proposal, isSelected: selection == proposal.id)
                        .focusable()
                        .focused($focusedId, equals: proposal.id)
                        .onTapGesture { selectedId = proposal.id }
                }
            }
            .padding(.vertical, 8)
        }
        // Focus IS selection: following focus onto a card selects it. Focus
        // leaving the cards (down to a detail-pane button) leaves the
        // selection in place — nil here means "elsewhere", not "nothing".
        .onChange(of: focusedId) { _, focused in
            guard let focused else { return }
            selectedId = focused
        }
        // Seed the focus engine: on first content (or when the queue loads
        // in after appear) the launch-argument target — else the first
        // card — takes focus, which selects it.
        .onAppear { seedFocus() }
        .onChange(of: reviewable.map(\.id)) { _, _ in seedFocus() }
    }

    /// Give the focus engine a starting card once the shelf has content:
    /// the resolved launch-argument jump target, else the first card. Only
    /// when focus is unset — afterwards focus alone drives selection.
    private func seedFocus() {
        guard focusedId == nil, !reviewable.isEmpty else { return }
        focusedId = resolvedSelection ?? reviewable[0].id
    }

    @State private var selectedId: String?
    @FocusState private var focusedId: String?

    /// Resolve the launch-argument jump target once, when the shelf first
    /// renders with content. Nil after consumption — it must not fight later
    /// taps on other cards.
    private var resolvedSelection: String? {
        guard selectedId == nil, let target = initialSelection else { return nil }
        return (reviewable.first { $0.id == target }
            ?? reviewable.first { $0.tool == target && !$0.evidence.isEmpty }
            ?? reviewable.first { !$0.evidence.isEmpty }
            ?? reviewable.first { $0.tool == target })?.id
    }

    /// What the detail pane shows: an explicit selection (tap or focus),
    /// else the launch-argument jump target.
    private var selection: String? {
        selectedId ?? resolvedSelection
    }

    private var selected: NilesProposal? {
        reviewable.first { $0.id == selection }
    }

    private var detailPane: some View {
        Group {
            if let proposal = selected {
                TVProposalDetail(
                    proposal: proposal,
                    undoState: store.queue.undoStates[proposal.id],
                    queue: store.queue
                )
                .id(proposal.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "tray")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(.secondary)
            Text("No staged changes")
                .font(.title2.bold())
            Text("When an agent stages a change for your approval, it appears here.")
                .font(.headline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One proposal card in the shelf: title, agent, and a compact change
/// summary — the queue row's content at shelf scale.
struct TVProposalCard: View {
    let proposal: NilesProposal
    var isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if proposal.isPending {
                    stateChip("Staged", .yellow, .black)
                } else if proposal.state == .failed {
                    stateChip("Failed", .red, .white)
                } else {
                    stateChip("Undo available", .blue, .white)
                }
                if proposal.isDestructive {
                    Label("Destructive", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.red, in: Capsule())
                }
            }
            Text(proposal.title)
                .font(.title3.bold())
                .lineLimit(2, reservesSpace: true)
            Text(proposal.agentName)
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let first = proposal.orderedChanges.first {
                Text(first.text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
            }
        }
        .padding(24)
        .frame(width: 380, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 24)
                .fill(.regularMaterial)
        )
        // Focus navigation aid: the selected card keeps a visible edge even
        // when focus sits in the detail pane's buttons.
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .strokeBorder(isSelected ? Color.white.opacity(0.6) : .clear, lineWidth: 3)
        )
    }

    private func stateChip(_ text: String, _ bg: Color, _ fg: Color) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(bg, in: Capsule())
    }
}

/// The detail pane under the shelf: the full diff (card order), the
/// read-back evidence, the verdict row, and Undo — the iOS sheet's content
/// and rules, in focus idiom. A decided proposal (approved, denied, executed,
/// expired, failed) renders no approve/deny affordance at all — not greyed-
/// out ones — matching the iOS sheet.
struct TVProposalDetail: View {
    let proposal: NilesProposal
    var undoState: UndoState?
    var queue: LiveQueueStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if proposal.state == .failed {
                    failureHeader
                }
                changesSection
                // A failed decision or undo reads before the evidence — the
                // conflict is the thing to read first, never buried under
                // read-back rows (the pane scrolls; the TV cannot assume a
                // user will).
                failureSection
                if !proposal.evidence.isEmpty {
                    evidenceSection
                }
                verdictRow
            }
            .padding(.vertical, 8)
        }
    }

    /// A failed proposal's header: the executor refused (on tvOS, structural
    /// mutations are platform-unsupported and refused with recorded
    /// evidence) or the home read failed. Plain language first; the recorded
    /// error line follows in the change list. Nothing was applied.
    private var failureHeader: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 4) {
                Text("This change could not be applied — nothing was changed.")
                    .font(.title3.weight(.semibold))
                Text("The reason is recorded below with the change it blocked.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Changes

    @ViewBuilder private var changesSection: some View {
        if !proposal.orderedChanges.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Changes")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(proposal.orderedChanges) { line in
                    TVDiffLine(line: line)
                }
            }
        }
    }

    // MARK: - Evidence

    private var evidenceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Read-back evidence")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(TVEvidenceCopy.caption)
                .font(.footnote)
                .foregroundStyle(.secondary)
            ForEach(Array(proposal.evidence.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: TVEvidenceCopy.symbol(for: item))
                        .foregroundStyle(TVEvidenceCopy.color(for: item))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(TVEvidenceCopy.label(for: item))
                            .font(.subheadline.weight(.semibold))
                        Text(item.claim)
                            .font(.subheadline)
                        Text(item.observed)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Text(TVEvidenceCopy.footer(for: proposal.evidence))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Failures

    /// The row-level failure from the most recent decision or undo attempt —
    /// plain language, nothing applied either way. Cleared by the next
    /// attempt, like the iOS row's note.
    @ViewBuilder private var failureSection: some View {
        if let decisionFailure = queue.decisionFailures[proposal.id] {
            failureNote(text: decisionFailure)
        }
        if let undoFailure = queue.undoFailures[proposal.id] {
            failureNote(text: undoFailure.message, divergences: undoFailure.divergences)
        }
    }

    @ViewBuilder private func failureNote(text: String, divergences: [ProposalEvidence] = []) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 6) {
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.red)
                ForEach(Array(divergences.enumerated()), id: \.offset) { _, divergence in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(divergence.claim)
                            .font(.subheadline)
                            .foregroundStyle(.red)
                        Text(divergence.observed)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - Verdicts

    /// Staged: Deny (destructive red) and Approve (prominent green) over the
    /// existing store calls; the explicit tints matter — the app-wide white
    /// tint otherwise starves the semantic colors. Executed + undoable: the
    /// single Undo affordance. Anything else: nothing.
    @ViewBuilder private var verdictRow: some View {
        if proposal.isPending {
            let inFlight = queue.decisionsInFlight[proposal.id]
            HStack(spacing: 20) {
                Button {
                    queue.deny(proposal.id)
                } label: {
                    Text("Deny")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.card)
                .tint(.red)
                .disabled(inFlight != nil)

                Button {
                    queue.approve(proposal.id)
                } label: {
                    Text("Approve")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.card)
                .tint(.green)
                .disabled(inFlight != nil)
            }
            if inFlight != nil {
                Text(inFlight == .approving ? "Approving…" : "Denying…")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
        } else if let undoState, undoState != .notRevertable {
            undoButton(state: undoState)
        }
    }

    @ViewBuilder private func undoButton(state: UndoState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                queue.undo(proposal.id)
            } label: {
                Label("Undo this change", systemImage: "arrow.uturn.backward")
                    .font(.headline)
            }
            .buttonStyle(.card)
            .disabled(state == .inFlight)
            if state == .inFlight {
                Text("Undoing…")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            if state == .notRevertable {
                Text("No revert is available for this change.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            // A conflicted undo renders its divergences in the failure
            // section above (the typed undoFailure carries them) — nothing
            // was changed either way.
        }
    }
}

// MARK: - Shared rendering

/// One diff line, colored by kind — add (green), remove (red), note (amber),
/// plain (neutral).
struct TVDiffLine: View {
    let line: ProposalDiffLine

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: Self.symbol(for: line.kind))
                .foregroundStyle(Self.color(for: line.kind))
                .font(.footnote)
                .padding(.top, 3)
            Text(line.text)
                .font(.body)
        }
    }

    static func symbol(for kind: ProposalDiffLine.Kind) -> String {
        switch kind {
        case .add: "plus.circle.fill"
        case .remove: "minus.circle.fill"
        case .note: "exclamationmark.triangle.fill"
        case .plain: "circle"
        }
    }

    static func color(for kind: ProposalDiffLine.Kind) -> Color {
        switch kind {
        case .add: .green
        case .remove: .red
        case .note: .yellow
        case .plain: .secondary
        }
    }
}

/// Evidence copy, shared between the detail pane and any future tvOS
/// surface — the iOS sheet's wording, pinned here. Three evidence states
/// render distinctly: confirmed (green), not confirmed (red), not run (gray).
enum TVEvidenceCopy {
    static let caption = "Niles re-reads your home after executing. "
        + "Each check compares what was intended with what your home now shows."

    static func symbol(for item: ProposalEvidence) -> String {
        item.notRun ? "minus.circle.fill" : (item.confirmed ? "checkmark.circle.fill" : "xmark.circle.fill")
    }

    static func color(for item: ProposalEvidence) -> Color {
        item.notRun ? Color.secondary : (item.confirmed ? Color.green : Color.red)
    }

    static func label(for item: ProposalEvidence) -> String {
        item.notRun ? "Not run" : (item.confirmed ? "Confirmed" : "Not confirmed")
    }

    static func footer(for evidence: [ProposalEvidence]) -> String {
        let confirmed = evidence.filter(\.confirmed).count
        var footer = "\(confirmed) of \(evidence.count) checks confirmed against the live home."
        let notRun = evidence.filter(\.notRun).count
        if notRun > 0 {
            footer += " \(notRun) never ran — the batch aborted before them."
        }
        return footer
    }
}
