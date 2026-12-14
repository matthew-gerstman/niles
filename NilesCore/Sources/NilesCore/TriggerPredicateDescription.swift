import Foundation

/// Canonical serialization of W1 trigger predicates — the ONE wire form for
/// threshold conditions, shared by the fake (tests), the device executor's
/// read-back, and the readability rule.
///
/// Niles's predicate model (spec art_nM0AhJg8, W1): an exact-match
/// characteristic event needs no predicate — the event's own trigger value
/// is the match, the pre-W1 behavior. Only events with an explicit,
/// non-equal operator contribute a comparison clause, and multiple
/// conditions AND (`NSCompoundPredicate`). Presence keeps its own known
/// form and never mixes with the others.
///
/// The canonical clause is `<characteristic> <symbol> <value>` —
/// `Brightness < 30` — joined with `" AND "`. The device executor builds
/// the same structure with HomeKit's predicate factory
/// (`predicateForEvaluatingTrigger(_:relatedBy:toValue:)`); HomeKit renders
/// its own `description`, which may not match this form. Read-back
/// therefore runs the reader below: a description that parses as fully
/// explained by the structured events reads as readable; anything else
/// falls back to `readable == false` with the raw string as evidence —
/// never a guess that parts are covered.
public enum TriggerPredicateDescription {
    /// The canonical predicate description for proposed events, or nil when
    /// no event carries a comparison clause (exact-match triggers run
    /// unpredicated, as they always have).
    public static func description(for events: [TriggerEventSpec]) -> String? {
        let clauses = Self.clauses(for: events)
        guard !clauses.isEmpty else { return nil }
        return clauses.joined(separator: " AND ")
    }

    /// One clause per characteristic event with an explicit non-equal
    /// operator, in event order.
    static func clauses(for events: [TriggerEventSpec]) -> [String] {
        events.compactMap { event in
            guard case .characteristic(_, let characteristic, let value?, let op?, _, _) = event,
                op != .equal
            else { return nil }
            return "\(characteristic) \(op.rawValue) \(value.rendered)"
        }
    }

    /// True when a predicate description is fully explained by the
    /// structured event read: either the known presence form over events
    /// that actually include presence, or a (possibly compound) list of
    /// comparison clauses that each match one characteristic event in the
    /// read — same characteristic, operator, and value. Anything else (a
    /// foreign predicate, a clause for an event the read cannot show) is
    /// unreadable.
    public static func isExplained(description: String, events: [HomeGraph.EventRef]) -> Bool {
        let lowered = description.lowercased()
        // The presence form keeps its pre-W1 recognition — it must be
        // explained by presence events in the read (and stays conservative
        // about compounds: those mean parts outside the read).
        if lowered.contains("presence") {
            guard events.contains(where: { $0.type == HomeGraph.Trigger.Detail.EventDetail.presenceKind })
            else { return false }
            return !lowered.contains(" and ") && !lowered.contains(" or ")
                && !lowered.contains("&&") && !lowered.contains("||")
        }
        guard lowered.contains(" and ") || description.contains(" AND ") else {
            return isKnownClause(description, events: events)
        }
        // Split on the canonical join; a mixed-rendering compound (HomeKit's
        // own casing) that still splits into known clauses reads as known.
        let parts = description.components(separatedBy: " AND ").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count > 1 {
            return parts.allSatisfy { isKnownClause($0, events: events) }
        }
        return false
    }

    /// True when one clause matches a structured characteristic event
    /// exactly: `<characteristic> <symbol> <value>` with the operator an
    /// explicit non-equal one and the value rendered the read side's way.
    private static func isKnownClause(_ clause: String, events: [HomeGraph.EventRef]) -> Bool {
        for event in events where event.type == "characteristic" {
            guard let opRaw = event.op, let op = TriggerOperator(rawValue: opRaw), op != .equal,
                let characteristic = event.characteristicType, let value = event.valueDescription
            else { continue }
            for candidate in [op.rawValue, TriggerOperatorWords.spelling(of: op)] {
                if clause == "\(characteristic) \(candidate) \(value)" {
                    return true
                }
            }
        }
        return false
    }
}

/// Word spellings an agent may use for operators, mirrored between the
/// parser (`TriggerOperator.init(spelling:)`) and the clause reader.
enum TriggerOperatorWords {
    static func spelling(of op: TriggerOperator) -> String {
        switch op {
        case .equal: "eq"
        case .notEqual: "ne"
        case .lessThan: "lt"
        case .lessThanOrEqual: "le"
        case .greaterThan: "gt"
        case .greaterThanOrEqual: "ge"
        }
    }
}
