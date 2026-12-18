import Foundation
import NilesCore

extension Inbox.Request {
    init(_ proposal: Proposal, canUndo: Bool, canResume: Bool, original: Proposal? = nil) {
        let entries = proposal.entries
        let moves = !entries.isEmpty && entries.allSatisfy { $0.op == .move }
        let verification = WriteVerification.of(proposal)
        let waiting = proposal.state == .staged
        let status: String
        switch proposal.state {
        case .staged: status = "Needs review"
        case .approved: status = "Applying changes…"
        case .denied: status = proposal.cancellationReason == nil ? "Declined" : "Canceled"
        case .expired: status = "Expired"
        case .executed:
            status = verification == .verified ? (proposal.tool == "execute_scene" ? "Sent to Apple Home" : "Applied") : "Couldn’t confirm"
        case .failed:
            let verified = proposal.evidence.filter(\.confirmed).count
            let skipped = proposal.evidence.filter(\.notRun).count
            let failed = proposal.evidence.filter { $0.verification == .writeFailed }.count
            let uncertain = proposal.evidence.count - verified - skipped - failed
            status = proposal.evidence.count > 1
                ? ["\(verified) applied", "\(failed) failed", uncertain > 0 ? "\(uncertain) unconfirmed" : nil,
                   "\(skipped) skipped"].compactMap { $0 }.joined(separator: " · ")
                : "Couldn’t finish"
        }
        var title = Self.userText(proposal.title)
        var action = proposal.isDestructive ? "Confirm Removal" : "Approve"
        var groups: [Inbox.Group] = []
        if moves {
            let byRoom = Dictionary(grouping: entries) { $0.after ?? "New room" }
            title = entries.count == 1 ? "Move \(entries[0].object.name ?? "device")" : "Move \(entries.count) devices"

            groups = byRoom.keys.sorted().map { room in
                Inbox.Group(title: "Move to \(room)", lines: byRoom[room, default: []].map {
                    "\($0.object.name ?? "Device") · \($0.before ?? "Unassigned") → \(room)"
                })
            }
        } else {
            if proposal.tool == ProposalStore.batchToolName && proposal.revertsProposalId == nil {
                let count = proposal.card.compactMap { ProposalCardBanner.fields(of: $0.text) }.count
                let changes = count == 1 ? "1 change" : "\(count) changes"
                title = waiting ? "Review \(changes)" : changes
            }
            var heading = ""
            var lines: [String] = []
            for (index, line) in proposal.card.enumerated() {
                // Older stored cards can contain instructions for retired tools.
                if line.kind == .note && (line.text.contains("execute_scene") ||
                    line.text.hasPrefix("Creating this scene")) { continue }
                if index == 0, proposal.tool == "create_scene", proposal.revertsProposalId == nil,
                   line.kind == .add, proposal.card.dropFirst().contains(where: { $0.kind == .add }) { continue }
                if let banner = ProposalCardBanner.fields(of: line.text) {
                    if !lines.isEmpty { groups.append(.init(title: heading, lines: lines)) }
                    heading = banner.title
                    lines = []
                } else {
                    let prefix = line.kind == .add ? "+ " : line.kind == .remove ? "− " : ""
                    let text = Self.userText(line.text)
                    lines.append(prefix + text)
                }
            }
            if !lines.isEmpty { groups.append(.init(title: heading, lines: lines)) }
        }
        if proposal.revertsProposalId != nil {
            if moves { title = "Restore original rooms" }
            action = "Undo Change"
        }
        else if proposal.tool == "set_trigger_state" { action = "Update Automation" }

        if !proposal.evidence.isEmpty {
            groups.insert(.init(title: "Results", lines: proposal.evidence.map { evidence in
                let mark = switch evidence.verification {
                case .verified: "✓"
                case .writeFailed: "Failed ·"
                case .notRun: "Skipped ·"
                case .writeUnconfirmed: "Unconfirmed ·"
                }
                return "\(mark) \(evidence.notRun ? evidence.claim : evidence.observed)"
            }), at: 0)
        }
        let inverse = original.flatMap { source -> ProposalDiffEntry? in
            guard source.entries.count == 1, source.entries.first?.op == .rename,
                  source.card.count == 1, source.card.first?.kind == .plain else { return nil }
            return source.entries.first
        }
        let first = entries.first ?? inverse
        let kind = first?.object.kind
        let noun: String = switch kind {
        case .room: "Room"
        case .accessory: "Device"
        case .zone: "Zone"
        case .scene: "Scene"
        case .serviceGroup: "Group"
        case .trigger: "Automation"
        default: "Item"
        }
        // A compact diff is sufficient only when it replaces a single plain line.
        // Service renames, warnings and compound requests retain the full review.
        let compactRename = entries.count == 1 && first?.op == .rename &&
            proposal.card.count == 1 && proposal.card.first?.kind == .plain &&
            proposal.revertsProposalId == nil && !proposal.isDestructive
        if compactRename { title = "Rename " + noun }
        if inverse != nil { title = "Undo Rename" }
        self.init(id: proposal.id, title: title, client: proposal.clientName ?? "Local agent",
                  date: proposal.createdAt, expiry: proposal.expiresAt, status: status,
                  pending: waiting, destructive: proposal.isDestructive, action: action, groups: groups,
                  note: proposal.error ?? proposal.cancellationReason, canUndo: canUndo && (verification == .verified || proposal.state == .failed),
                  canResume: canResume, unconfirmed: verification == .writeUnconfirmed)
        symbol = switch kind {
        case .room: "door.left.hand.closed"
        case .accessory: "lightbulb.fill"
        case .zone: "square.stack.3d.up.fill"
        case .scene: "moon.stars.fill"
        case .serviceGroup: "square.grid.2x2.fill"
        case .trigger: "clock.fill"
        default: "house.fill"
        }
        needsAttention = proposal.state == .failed || unconfirmed
        isUndo = proposal.revertsProposalId != nil
        individualOnly = proposal.tool == "set_trigger_state"
        activityTitle = status + " · " + title
        if compactRename, let before = first?.before, let after = first?.after {
            rename = .init(before: before, after: after)
            workingTitle = "Renaming \(noun.lowercased())…"
            activityTitle = proposal.isCleanlyApplied ? "Renamed to \(after)" : "\(status) · Rename \(before)"
        }
        if let inverse, let before = inverse.after, let after = inverse.before {
            rename = .init(before: before, after: after)
            workingTitle = "Restoring name…"
            if proposal.isCleanlyApplied { activityTitle = "Restored " + after }
        }
        if moves, let first {
            moveCount = entries.count
            tracksMoves = proposal.revertsProposalId == nil
            workingTitle = moveCount == 1 ? "Moving device…" : "Moving devices…"
            if entries.allSatisfy({ $0.before == first.before && $0.after == first.after }) {
                route = "\(first.before ?? "Unassigned") → \(first.after ?? "New room")"
            }
            if proposal.isCleanlyApplied {
                let target = entries.allSatisfy { $0.after == first.after } ? first.after.map { " to " + $0 } ?? "" : ""
                activityTitle = "Moved " + (moveCount == 1 ? first.object.name ?? "device" : "\(moveCount) devices") + target
            }
        }
        if canResume, let index = proposal.evidence.firstIndex(where: { $0.verification == .writeFailed }) {
            remaining = proposal.evidence.count - index
        }
    }

    private static func userText(_ line: String) -> String {
        line.replacingOccurrences(of: "⚠ ", with: "")
            .replacingOccurrences(of: "Created disabled — arming it takes a separate set_trigger_state approval.",
                                  with: "You’ll review a separate request to turn this automation on.")
            .replacingOccurrences(of: "Created without a scene — HomeKit cannot arm it; recreate with a scene to enable it later.",
                                  with: "This automation has no scene to run. It will stay off.")
            .replacingOccurrences(of: "Arming this automation lets Apple Home run it even when Niles is closed.",
                                  with: "Apple Home will run this automation even when Niles is closed.")
            .replacingOccurrences(of: "event trigger", with: "automation")
            .replacingOccurrences(of: "Event trigger", with: "Automation")
            .replacingOccurrences(of: "timer trigger", with: "schedule")
            .replacingOccurrences(of: "Timer trigger", with: "Schedule")
            .replacingOccurrences(of: "created DISABLED", with: "starts off")
    }
}
