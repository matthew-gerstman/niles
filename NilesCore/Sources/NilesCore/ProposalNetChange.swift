import Foundation

/// Turning a declarative-list update into its net effect.
///
/// Every list-shaped write in Niles replaces the whole list: scene actions,
/// trigger events, service-group members, zone rooms. Diffed naively, a list
/// resubmitted with one value moved reads as "N added, N removed" with every
/// unchanged row listed twice — the reviewer cannot see what the approval does.
///
/// The rule here is one sentence: a row present on both sides under the same
/// identity is the same row, so if its value moved it is ONE change shown
/// before → after, never a removal plus an addition. Identity is supplied by
/// the caller — `SceneActionSubject`, a threshold event's subject, a member id
/// — because only the caller knows what makes two rows the same subject. The
/// two sides are separate types with separate identities because expressions
/// like "this removal can never pair" belong to one side only.
///
/// Pure: no HomeKit, no card, no planner errors. The reviewers of these
/// proposals see exactly what this returns.
enum ProposalNetChange {
    struct Result<Removal, Addition> {
        /// One row on both sides with a different value: the same subject,
        /// moved.
        struct Paired {
            /// The row as it exists now.
            let before: Removal
            /// The row the request asks for.
            let after: Addition
        }

        /// Same identity, different value — one row, shown before → after.
        var changed: [Paired] = []
        /// In the request only.
        var added: [Addition] = []
        /// In the graph only.
        var removed: [Removal] = []

        var isEmpty: Bool { changed.isEmpty && added.isEmpty && removed.isEmpty }
    }

    /// Pair the two sides by a value-free identity, keeping the caller's order.
    /// Each removal claims at most one addition, so a repeated identity can
    /// neither double-pair nor lose a row. Membership lists (zone rooms,
    /// group services) cannot pair — their identity IS their value — and come
    /// back as plain removals and additions, which is what they are.
    static func diff<Removal, Addition, Identity: Hashable>(
        removals: [Removal],
        additions: [Addition],
        removalIdentity: (Removal) -> Identity,
        additionIdentity: (Addition) -> Identity
    ) -> Result<Removal, Addition> {
        var positions: [Identity: [Int]] = [:]
        for (index, addition) in additions.enumerated() {
            positions[additionIdentity(addition), default: []].append(index)
        }
        var claimed = Set<Int>()
        var result = Result<Removal, Addition>()
        for removal in removals {
            let match = positions[removalIdentity(removal)]?.first { !claimed.contains($0) }
            if let match {
                claimed.insert(match)
                result.changed.append(Result.Paired(before: removal, after: additions[match]))
            } else {
                result.removed.append(removal)
            }
        }
        result.added = additions.enumerated()
            .filter { !claimed.contains($0.offset) }
            .map(\.element)
        return result
    }
}

/// The net-effect vocabulary the summary line and the review card share, so
/// the two never describe the same plan differently.
enum ProposalNetSummary {
    /// "1 action changed", "2 actions added", "4 actions unchanged" — in that
    /// order, with empty parts left out. A value edit says "changed"; nothing
    /// here can ever spell a moved value as "1 added, 1 removed".
    static func parts(
        changed: Int, added: Int, removed: Int, unchanged: Int,
        singular: String, plural: String
    ) -> [String] {
        var parts: [String] = []
        if changed > 0 { parts.append(count(changed, singular, plural) + " changed") }
        if added > 0 { parts.append(count(added, singular, plural) + " added") }
        if removed > 0 { parts.append(count(removed, singular, plural) + " removed") }
        if unchanged > 0 { parts.append(count(unchanged, singular, plural) + " unchanged") }
        return parts
    }

    /// "4 existing actions unchanged." — the card line that answers the
    /// "did it delete everything else?" question before it is asked.
    static func unchangedLine(_ unchanged: Int, singular: String, plural: String) -> String {
        "\(count(unchanged, singular, plural)) existing \(unchanged == 1 ? singular : plural) unchanged."
    }

    private static func count(_ value: Int, _ singular: String, _ plural: String) -> String {
        "\(value) \(value == 1 ? singular : plural)"
    }
}
