import SwiftUI
import NilesCore

/// Detail sheet for one proposal: the full diff including context lines, the
/// structured read-back evidence, and the verdict buttons. Destructive
/// proposals show Approve here too — they approve with a standard tap
/// everywhere (user decision Nov 9); severity is carried by the warning
/// glyph and the evidence copy. Executed proposals that still offer Undo
/// carry the Undo action, and a conflicted undo renders its divergences as a
/// native error list — nothing was changed.
///
/// Verdict buttons render only while the proposal is staged: a decided
/// proposal (approved, denied, executed, expired, failed) has no
/// approve/deny affordance at all — not greyed-out ones (user report
/// Nov 13), matching the queue rows' conditional swipes.
struct ProposalDetailSheet: View {
    let proposal: NilesProposal
    var undoState: UndoState?
    var onApprove: () -> Void = {}
    var onDeny: () -> Void = {}
    var onUndo: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    // Screenshot hook: pendings have no evidence rows to scroll to, so the
    // hook expands the sheet instead of scrolling.
    @State private var presentationDetent: PresentationDetent = .medium

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    if !proposal.orderedChanges.isEmpty {
                        // Changes lead the sheet. The tool·agent footer line
                        // from pass 2 is gone (pass 3, user call: slop) —
                        // the changes and the read-back evidence ARE the
                        // content; the summary repeated the title.
                        Section {
                            ProposalChangesView(lines: proposal.orderedChanges)
                                .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                                .listRowBackground(Color.clear)
                        } header: {
                            Text("Changes")
                        }
                    }
                    // (A proposal with no diff lines renders no Changes
                    // section at all — there is nothing to summarize it
                    // with now that the footer is gone.)
                    // Evidence appears only when it exists — a pending
                    // proposal shows no section at all, not a placeholder
                    // promising what will appear (Nov 12 pass 2).
                    if !proposal.evidence.isEmpty {
                        evidenceSection
                    }
                    undoSection
                }
                .navigationTitle("Proposal")
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .bottom) {
                    // Decided proposals get no verdict bar at all — the inset
                    // collapses to zero rather than reserving an empty bar.
                    if proposal.isPending {
                        verdictButtons
                    }
                }
                .task {
                    // Screenshot hook: jump past the summary to the evidence.
                    if LaunchArguments.uiProposalDetailEvidence {
                        try? await Task.sleep(for: .milliseconds(600))
                        if proposal.evidence.isEmpty {
                            withAnimation { presentationDetent = .large }
                        } else {
                            withAnimation { proxy.scrollTo(0, anchor: .center) }
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large], selection: $presentationDetent)
            .modifier(FullPaneSheetWidth())
    }

    // MARK: - Pane width

    /// Fills the sheet's presentation context edge to edge. At automatic
    /// sizing the system sheet renders a form-style ~60% column whenever the
    /// presenting window's size class is regular — observed on the Duo's
    /// unfolded left-pane window (Nov 14), whose reported regular class the
    /// app's own measured-width layout correctly ignores. `.page` restores
    /// the full-pane presentation; on genuinely compact windows (every
    /// iPhone, folded Duo) sheets already fill the pane, so this is a no-op
    /// there. Height still belongs to the detents above.
    private struct FullPaneSheetWidth: ViewModifier {
        @ViewBuilder
        func body(content: Content) -> some View {
            if #available(iOS 18.0, *) {
                content.presentationSizing(.page)
            } else {
                content
            }
        }
    }

    // MARK: - Sections

    /// Read-back evidence as Expected/Found pairs — one ✓/✗ header per
    /// check, then what the change claimed and what the home actually
    /// showed. Rendered only when evidence exists — the call site gates on
    /// that, so a pending proposal shows no section at all.
    @ViewBuilder
    private var evidenceSection: some View {
        Section {
            ForEach(Array(proposal.evidence.enumerated()), id: \.offset) { index, item in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: Self.evidenceSymbol(for: item))
                            .foregroundStyle(Self.evidenceColor(for: item))
                        Text(Self.evidenceLabel(for: item))
                            .font(.subheadline.weight(.semibold))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Expected")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(item.claim)
                            .font(.subheadline)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Found")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(item.observed)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Read-back evidence")
                Text(Self.evidenceCaption)
                    .font(.footnote)
                    .fontWeight(.regular)
                    .foregroundStyle(.secondary)
            }
        } footer: {
            if !proposal.evidence.isEmpty {
                Text(Self.evidenceFooter(for: proposal.evidence))
            }
        }
    }

    /// Undo — offered only when the store says this executed proposal can
    /// still revert. A conflicted undo renders its divergences inline as a
    /// native error list: what execution produced, what the home shows now.
    @ViewBuilder
    private var undoSection: some View {
        if let undoState {
            Section {
                Button {
                    onUndo()
                } label: {
                    HStack {
                        Label("Undo this change", systemImage: "arrow.uturn.backward")
                        if undoState == .inFlight {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(undoState == .inFlight)

                if case .conflict(let divergences) = undoState {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.red)
                        Text("Can't undo — the home changed since this ran. Nothing was changed.")
                            .font(.callout)
                            .foregroundStyle(Color.red)
                    }
                    ForEach(Array(divergences.enumerated()), id: \.offset) { _, divergence in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(Color.red)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(divergence.claim)
                                    .font(.subheadline)
                                Text(divergence.observed)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if undoState == .notRevertable {
                    Text("No revert is available for this change.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Undo")
            }
        }
    }

    // MARK: - Verdicts

    /// Deny (destructive red) and Approve (prominent green, matching the
    /// queue's approve swipe) over a bar material. Rendered only for staged
    /// proposals — see the safeAreaInset call. The explicit tints matter:
    /// the app-wide `.tint(.white)` otherwise starves both standard styles
    /// of their semantic colors, rendering them as washed-out neutral pills
    /// (the same white-tint class as the pairing row's white-on-white
    /// labels). Dismissal itself is the sheet's native drag gesture.
    private var verdictButtons: some View {
        HStack(spacing: 12) {
            Button(role: .destructive) {
                onDeny()
                dismiss()
            } label: {
                Text("Deny")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.red)
            Button {
                onApprove()
                dismiss()
            } label: {
                Text("Approve")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    /// The one-line caption above the evidence list: what a check IS.
    private static let evidenceCaption = "Niles re-reads your home after executing. "
        + "Each check compares what was intended with what your home now shows."

    /// Four evidence states, rendered distinctly (W5): verified (green),
    /// write_failed (red — HomeKit errored), write_unconfirmed (amber —
    /// accepted, but no confirming read yet; never success), and not run
    /// (gray — the batch aborted before the entry was ever attempted).
    private static func evidenceSymbol(for item: ProposalEvidence) -> String {
        switch item.verification {
        case .verified: "checkmark.circle.fill"
        case .writeFailed: "xmark.circle.fill"
        case .writeUnconfirmed: "questionmark.circle.fill"
        case .notRun: "minus.circle.fill"
        }
    }

    private static func evidenceColor(for item: ProposalEvidence) -> Color {
        switch item.verification {
        case .verified: Color.green
        case .writeFailed: Color.red
        case .writeUnconfirmed: Color.orange
        case .notRun: Color.secondary
        }
    }

    private static func evidenceLabel(for item: ProposalEvidence) -> String {
        switch item.verification {
        case .verified: "Verified"
        case .writeFailed: "Write failed"
        case .writeUnconfirmed: "Unconfirmed — needs a fresh read"
        case .notRun: "Not run"
        }
    }

    /// The footer tally. Not-run entries are neither verified checks nor
    /// failed ones — they are called out separately so an aborted batch's
    /// footer doesn't read as "0 of 3 checks confirmed" without saying why.
    private static func evidenceFooter(for evidence: [ProposalEvidence]) -> String {
        let confirmed = evidence.filter(\.confirmed).count
        var footer = "\(confirmed) of \(evidence.count) checks confirmed against the live home."
        let unconfirmed = evidence.filter { $0.verification == .writeUnconfirmed }.count
        if unconfirmed > 0 {
            footer += " \(unconfirmed) unconfirmed — needs a fresh read before retry."
        }
        let notRun = evidence.filter(\.notRun).count
        if notRun > 0 {
            footer += " \(notRun) never ran — the batch aborted before them."
        }
        return footer
    }
}

/// Matthew's design fixture (prop_85e8a149853b): a realistic 4-op batch —
/// scene create, device-immediate brightness write, identify with an
/// unverifiable-support warning, scene rename — in the exact card format
/// `ProposalStoreBatching.merge()` persists, banners included, so the
/// group-header parsing renders it identically.
private let fourOpBatchFixture = NilesProposal(
    id: "prop_85e8a149853b",
    tool: ProposalStore.batchToolName,
    title: "Batch: 4 changes",
    agentName: "obvious design fixture",
    createdAt: Date(timeIntervalSinceNow: -4 * 60),
    isDestructive: false,
    evidence: [],
    diff: [ProposalDiffLine(.add, "Scene “QA Design Round Scene” · created with 1 action")],
    context: [],
    changes: [
        ProposalDiffLine(.note, "— Operation 1 of 4: Create scene “QA Design Round Scene” —"),
        ProposalDiffLine(.add, "Scene “QA Design Round Scene” · created with 1 action"),
        ProposalDiffLine(.add, "Living Room Accent Lights: Power State → 1"),
        ProposalDiffLine(.note, "⚠ To run this scene later, use execute_scene after approval."),
        ProposalDiffLine(.note, "— Operation 2 of 4: Set “Living Room Accent Lights” Brightness to 50 —"),
        ProposalDiffLine(.add, "Living Room Accent Lights: Brightness 73 → 50"),
        ProposalDiffLine(.note, "⚠ Device-immediate — the value applies to the device the moment this is approved."),
        ProposalDiffLine(.note, "— Operation 3 of 4: Identify accessory “Living Room Accent Lights” —"),
        ProposalDiffLine(.add, "Accessory “Living Room Accent Lights” · identified (flash/beep)"),
        ProposalDiffLine(
            .note,
            "⚠ Could not verify identify support — “Living Room Accent Lights”'s capability data "
                + "is unavailable; approval may still fail at execution."
        ),
        ProposalDiffLine(.note, "— Operation 4 of 4: Rename scene “QA E2E Single A” —"),
        ProposalDiffLine(.add, "Scene “QA E2E Single A” → “QA Design Round Renamed”"),
    ]
)

#Preview("Detail — 4-op batch") {
    ProposalDetailSheet(proposal: fourOpBatchFixture)
}

#Preview("Detail — zone move") {
    ProposalDetailSheet(proposal: InMemoryNilesStore().proposals[2])
}

#Preview("Detail — timer trigger") {
    ProposalDetailSheet(proposal: InMemoryNilesStore().proposals[3])
}

#Preview("Detail — destructive delete") {
    ProposalDetailSheet(proposal: InMemoryNilesStore().proposals[4])
}

#Preview("Detail — decided, executed") {
    // The user report this sheet fixes: an executed proposal must render
    // with no verdict bar — evidence and (when available) Undo only.
    ProposalDetailSheet(proposal: InMemoryNilesStore().proposals[0])
}

#Preview("Detail — conflicted undo") {
    ProposalDetailSheet(
        proposal: InMemoryNilesStore().proposals[1],
        undoState: .conflict([
            ProposalEvidence(
                claim: "Room “Studio” exists",
                observed: "No room named “Studio” exists — it was deleted after execution",
                confirmed: false
            ),
        ])
    )
}
