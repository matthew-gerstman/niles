import Foundation
import HomeKit

extension HomeManagerHomeKitService {
    static func trigger(from trigger: HMTrigger) -> Trigger {
        Trigger(
            id: trigger.uniqueIdentifier.uuidString,
            name: trigger.name,
            isEnabled: trigger.isEnabled,
            linkedSceneIds: trigger.actionSets.map { $0.uniqueIdentifier.uuidString },
            triggerActivationState: (trigger as? HMEventTrigger).map { Int($0.triggerActivationState.rawValue) },
            detail: Self.detail(from: trigger)
        )
    }

    private static func detail(from trigger: HMTrigger) -> Trigger.Detail {
        if let timer = trigger as? HMTimerTrigger {
            return .timer(
                fireDate: timer.fireDate,
                recurrence: Self.recurrenceValues(from: timer.recurrence)
            )
        }
        if let eventTrigger = trigger as? HMEventTrigger {
            let endEvents = eventTrigger.endEvents
            let refs = eventTrigger.events.map(Self.eventRef(from:))
            // Threshold predicates: decompose HomeKit's comparison
            // predicate into the canonical clauses Niles writes, paired
            // with the any-change characteristic events that carry them.
            // A predicate that decomposes cleanly serializes as the
            // canonical description (readable); anything else keeps the
            // raw description as evidence (readable == false) — never a
            // guess that the parts are covered.
            let (description, eventRefs) = Self.readableThresholdDescription(
                predicate: eventTrigger.predicate, eventRefs: refs
            )
            return .event(
                Trigger.Detail.EventDetail.reading(
                    events: eventRefs,
                    endEvents: endEvents.isEmpty ? nil : endEvents.map(Self.eventRef(from:)),
                    recurrences: (eventTrigger.recurrences ?? []).map { Self.recurrenceValues(from: $0) },
                    executeOnce: eventTrigger.executeOnce,
                    predicate: description
                )
            )
        }
        return .unknown(kind: String(describing: type(of: trigger)))
    }

    /// Non-zero date components as a JSON-friendly dictionary, e.g.
    /// `{"hour": 7, "minute": 30}`. Nil and zero components are dropped.
    static func recurrenceValues(from components: DateComponents?) -> [String: Int] {
        guard let components else { return [:] }
        var values: [String: Int] = [:]
        let namedComponents: [(String, Int?)] = [
            ("year", components.year),
            ("month", components.month),
            ("weekday", components.weekday),
            ("day", components.day),
            ("hour", components.hour),
            ("minute", components.minute),
            ("second", components.second),
        ]
        for (name, value) in namedComponents where value.map({ $0 != 0 }) == true {
            values[name] = value
        }
        return values
    }

    private static func eventRef(from event: HMEvent) -> EventRef {
        var ref = eventDetails(from: event)
        ref.eventId = event.uniqueIdentifier.uuidString
        if let presence = event as? HMPresenceEvent {
            ref.presenceUsers = switch presence.presenceUserType {
            case .currentUser: "currentUser"
            case .homeUsers: "homeUsers"
            default: "customUsers"
            }
        }
        if let event = event as? HMCharacteristicEvent<NSNumber> {
            ref.serviceId = event.characteristic.service?.uniqueIdentifier.uuidString
        }
        return ref
    }

    private static func eventDetails(from event: HMEvent) -> EventRef {
        // Presence events: HomeKit evaluates them itself, so the structured
        // read carries the event type it was created with.
        if let presenceEvent = event as? HMPresenceEvent {
            return EventRef(
                type: "presence",
                characteristicType: nil,
                valueDescription: Self.presenceEventTypeDescription(presenceEvent.presenceEventType)
            )
        }
        // Significant-time events (sunrise/sunset with an offset).
        if let significant = event as? HMSignificantTimeEvent {
            return EventRef(
                type: "significantTime",
                characteristicType: nil,
                valueDescription: Self.significantEventDescription(significant.significantEvent),
                accessoryId: nil,
                op: nil,
                offsetMinutes: significant.offset?.minute
            )
        }
        // Duration events (auto-revert end events).
        if let duration = event as? HMDurationEvent {
            return EventRef(
                type: "duration",
                characteristicType: nil,
                valueDescription: String(describing: Int(duration.duration)),
                accessoryId: nil
            )
        }
        // `HMCharacteristicEvent` is generic over its target value type and
        // has no public non-generic base, so match the concrete
        // specializations HomeKit actually produces. A number-specialized
        // event on `programmable_switch_event` (W3) reads as a button press.
        if let numberEvent = event as? HMCharacteristicEvent<NSNumber> {
            if numberEvent.characteristic.characteristicType == TriggerEventSpec.programmableSwitchEventType,
                let raw = numberEvent.triggerValue?.intValue,
                let press = TriggerEventSpec.press(forEventValue: raw)
            {
                return EventRef(
                    type: TriggerEventSpec.programmableSwitchKind,
                    characteristicType: TriggerEventSpec.programmableSwitchEventType,
                    valueDescription: TriggerEventSpec.programmableSwitchValue(press),
                    accessoryId: numberEvent.characteristic.service?.accessory?.uniqueIdentifier.uuidString,
                    op: nil,
                    offsetMinutes: nil,
                    // The W2 selector read-back: which gang the event watches.
                    serviceIndex: numberEvent.characteristic.service.map(Self.labelIndex(of:)) ?? nil
                )
            }
            return eventRef(characteristic: numberEvent.characteristic, value: numberEvent.triggerValue)
        }
        if let stringEvent = event as? HMCharacteristicEvent<NSString> {
            return eventRef(characteristic: stringEvent.characteristic, value: stringEvent.triggerValue)
        }
        if let nullEvent = event as? HMCharacteristicEvent<NSNull> {
            return eventRef(characteristic: nullEvent.characteristic, value: nullEvent.triggerValue)
        }
        return EventRef(
            type: String(describing: type(of: event)),
            characteristicType: nil,
            valueDescription: nil
        )
    }

    /// Threshold-predicate read-back (W1): decomposes the comparison
    /// predicate into canonical clauses and stamps each contributing
    /// any-change characteristic event with its operator, so the structured
    /// read round-trips a Niles-written threshold trigger. A predicate that
    /// does not decompose cleanly (foreign, non-comparison, clause/event
    /// shape mismatch) keeps the raw description as evidence — never a
    /// guess that the parts are covered.
    ///
    /// Exact-match events (nil predicate, values on the events) pass
    /// through untouched, so pre-W1 reads are byte-identical.
    static func readableThresholdDescription(
        predicate: NSPredicate?, eventRefs: [EventRef]
    ) -> (String?, [EventRef]) {
        guard let predicate else { return (nil, eventRefs) }
        let predicates: [NSComparisonPredicate]
        if let compound = predicate as? NSCompoundPredicate, compound.compoundPredicateType == .and {
            predicates = compound.subpredicates.compactMap { $0 as? NSComparisonPredicate }
            guard predicates.count == compound.subpredicates.count else {
                return (predicate.description, eventRefs)
            }
        } else if let comparison = predicate as? NSComparisonPredicate {
            predicates = [comparison]
        } else {
            return (predicate.description, eventRefs)
        }
        // The shape `events(_:in:)` builds: one any-change characteristic
        // event per comparison clause, in event order. Exact-match events
        // (values on the event, no clause) and significant-time events may
        // sit alongside them in a mixed trigger — they pass through
        // untouched.
        let thresholdPositions = eventRefs.indices.filter {
            eventRefs[$0].type == "characteristic" && eventRefs[$0].op == nil
                && eventRefs[$0].valueDescription == nil
        }
        guard predicates.count == thresholdPositions.count, !predicates.isEmpty else {
            return (predicate.description, eventRefs)
        }
        var stamped = eventRefs
        var clauses: [String] = []
        for (comparison, position) in zip(predicates, thresholdPositions) {
            guard let op = Self.operator(for: comparison.predicateOperatorType),
                let constant = comparison.rightExpression.constantValue,
                let characteristic = stamped[position].characteristicType
            else { return (predicate.description, eventRefs) }
            let rendered = String(describing: constant)
            stamped[position].op = op.rawValue
            stamped[position].valueDescription = rendered
            clauses.append("\(characteristic) \(op.rawValue) \(rendered)")
        }
        return (clauses.joined(separator: " AND "), stamped)
    }

    /// The trigger-operator vocabulary a comparison predicate's operator
    /// maps to, or nil when HomeKit used an operator Niles does not write.
    /// Patterns are `NSPredicateOperatorType` cases; returns are
    /// `TriggerOperator` cases.
    static func `operator`(for comparisonOperator: NSComparisonPredicate.Operator) -> TriggerOperator? {
        switch comparisonOperator {
        case .equalTo: .equal
        case .notEqualTo: .notEqual
        case .lessThan: .lessThan
        case .lessThanOrEqualTo: .lessThanOrEqual
        case .greaterThan: .greaterThan
        case .greaterThanOrEqualTo: .greaterThanOrEqual
        default: nil
        }
    }

    /// `HMPresenceEventType` rendered as its JSON-friendly name. Unknown
    /// future cases render as their debug name rather than a lie.
    static func presenceEventTypeDescription(_ type: HMPresenceEventType) -> String {
        switch type {
        case .everyEntry: return "everyEntry"
        case .everyExit: return "everyExit"
        case .firstEntry: return "firstEntry"
        case .lastExit: return "lastExit"
        case .atHome: return "atHome"
        case .notAtHome: return "notAtHome"
        @unknown default: return String(describing: type)
        }
    }

    /// `HMSignificantEvent` rendered as its JSON-friendly name. Niles writes
    /// only sunrise/sunset; other cases render as their debug name.
    static func significantEventDescription(_ event: HMSignificantEvent) -> String {
        switch event {
        case .sunrise: return "sunrise"
        case .sunset: return "sunset"
        default: return String(describing: event)
        }
    }

    private static func eventRef(characteristic: HMCharacteristic, value: Any?) -> EventRef {
        EventRef(
            type: "characteristic",
            characteristicType: characteristic.characteristicType,
            valueDescription: value.map(String.init(describing:)),
            accessoryId: characteristic.service?.accessory?.uniqueIdentifier.uuidString,
            // The W2 selector read-back: which gang the event watches.
            serviceIndex: characteristic.service.map(Self.labelIndex(of:)) ?? nil,
            serviceId: characteristic.service?.uniqueIdentifier.uuidString
        )
    }
}
