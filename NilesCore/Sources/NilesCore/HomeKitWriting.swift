import Foundation

/// A characteristic target value, as an agent supplies it in a scene action.
///
/// HomeKit characteristic values are untyped `Any` (NSNumber, NSString, ...).
/// This enum is the typed, Codable surface agents write through; `rendered`
/// matches the read side's `String(describing:)` convention for NSNumber and
/// NSString so a proposed action's key compares equal to the same action read
/// back from the graph (e.g. when `set_scene_actions` computes its diff).
public enum HomeKitValue: Codable, Sendable, Equatable, Hashable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)

    /// The value the way the read side renders HomeKit values. NSNumber
    /// collapses integral doubles ("30.0" -> "30"), so `.double(30)` and
    /// `.int(30)` render identically and diff keys match.
    public var rendered: String {
        switch self {
        case .bool(let value): value ? "1" : "0"
        case .int(let value): String(describing: value)
        case .double(let value): String(describing: NSNumber(value: value))
        case .string(let value): value
        }
    }
}

/// The comparable form of a rendered characteristic value.
///
/// HomeKit values are untyped, so the same target can be written "30", "30.0"
/// or "0.30000000000000004" depending on who rendered it. Identity compares
/// numbers by magnitude and everything else exactly as rendered — the tolerance
/// is between two spellings of one value, never between two values.
enum HomeKitValueRendering {
    static func comparable(_ rendered: String?) -> String? {
        guard let rendered else { return nil }
        guard let number = Double(rendered.trimmingCharacters(in: .whitespaces)) else {
            return rendered
        }
        return "n:\(String(format: "%.17g", number))"
    }
}

/// One characteristic-write action an agent proposes — for a scene action or
/// a direct write.
///
/// `service` matches the read side's `HomeGraph.SceneAction.service`: a
/// service name or service type, whichever the agent saw in `get_scenes` or
/// `get_service_groups`. The executor resolves it to an `HMService`.
public struct SceneActionSpec: Codable, Sendable, Equatable, Hashable {
    public let accessoryId: String
    public let service: String?
    /// The W2 selector: 1-based ServiceLabelIndex. When present it wins
    /// over `service` — the two are never both set (the parse refuses).
    public let serviceIndex: Int?
    public let characteristic: String
    public let value: HomeKitValue

    public init(
        accessoryId: String, service: String?, serviceIndex: Int? = nil,
        characteristic: String, value: HomeKitValue
    ) {
        self.accessoryId = accessoryId
        self.service = service
        self.serviceIndex = serviceIndex
        self.characteristic = characteristic
        self.value = value
    }
}

/// The target of a `rename_service` write: one service of one accessory,
/// addressed by the W2 selector convention. Exactly one selector spelling
/// is set — the parse refuses both (or neither).
public struct ServiceRefSpec: Codable, Sendable, Equatable, Hashable {
    public let accessoryId: String
    /// Service id, name, or type — the vocabulary the existing `service`
    /// argument documents.
    public let service: String?
    /// 1-based ServiceLabelIndex.
    public let serviceIndex: Int?

    public init(accessoryId: String, service: String?, serviceIndex: Int?) {
        self.accessoryId = accessoryId
        self.service = service
        self.serviceIndex = serviceIndex
    }
}

/// The identity of a scene action for diffing: same accessory, service,
/// characteristic, and target value is the same action, whatever name the
/// read side rendered for it.
///
/// Service identity is canonicalized through `serviceId ?? service`
/// (W2): a read-back row carries the resolved service id, and a restated
/// action resolves its selector spelling to the same id, so re-stating a
/// scene's actions with `serviceIndex` is a no-op diff instead of a
/// remove-plus-add that would silently move the write between gangs.
/// Graphs (and staged operations) captured before ids were carried decode
/// with `serviceId == nil` and fall back to the service spelling.
public struct SceneActionKey: Codable, Hashable, Sendable {
    public let accessoryId: String?
    public let service: String?
    /// The resolved service id when known — the canonical service identity.
    public let serviceId: String?
    public let serviceIndex: Int?
    public let characteristic: String
    public let valueDescription: String

    public init(spec: SceneActionSpec) {
        self.init(
            accessoryId: spec.accessoryId,
            service: spec.service,
            serviceId: nil,
            serviceIndex: spec.serviceIndex,
            characteristic: spec.characteristic,
            valueDescription: spec.value.rendered
        )
    }

    /// The spec's spellings resolved against the graph — the form the diff
    /// (and the read-back confirmation and the undo) keys on, so a restated
    /// action matches the row it already produced.
    ///
    /// A row read from the graph carries the accessory id, the resolved
    /// service id, and the characteristic's type UUID, with the human names
    /// beside them. An agent restating what it read may send either spelling —
    /// the card shows names, the payload carries both. Both sides resolve
    /// here, so a restatement is a no-op diff instead of a remove-plus-add
    /// that reports every action as deleted and re-created.
    public init(spec: SceneActionSpec, resolvingIn home: HomeGraph.Home) {
        let accessory = home.accessory(spelled: spec.accessoryId)
        let service = Self.resolveService(
            in: accessory, service: spec.service,
            serviceIndex: spec.serviceIndex, characteristic: spec.characteristic
        )
        self.init(
            accessoryId: accessory?.id ?? spec.accessoryId,
            service: spec.service,
            serviceId: service?.id,
            serviceIndex: spec.serviceIndex,
            characteristic: Self.canonicalCharacteristic(
                spec.characteristic, in: service, on: accessory
            ),
            valueDescription: spec.value.rendered
        )
    }

    /// The same resolution for an action read from the graph: a row captured
    /// before ids were read carries the accessory's name and no id, so the
    /// name resolves to the id a restatement of that row would carry.
    public init(action: HomeGraph.SceneAction, resolvingIn home: HomeGraph.Home) {
        // The id when the row has one; otherwise the name, which is all a
        // capture taken before ids were read can offer.
        let accessory: HomeGraph.Accessory?
        if let byId = home.accessory(spelled: action.accessoryId) {
            accessory = byId
        } else {
            accessory = home.accessory(spelled: action.accessoryName)
        }
        let service = Self.resolveService(
            in: accessory, service: action.serviceId ?? action.service,
            serviceIndex: action.serviceIndex, characteristic: action.characteristic
        )
        let serviceId: String?
        if let stored = action.serviceId {
            serviceId = stored
        } else {
            serviceId = service?.id
        }
        self.init(
            accessoryId: accessory?.id ?? action.accessoryId,
            service: action.service,
            serviceId: serviceId,
            serviceIndex: action.serviceIndex,
            characteristic: Self.canonicalCharacteristic(
                action.characteristic, in: service, on: accessory
            ),
            valueDescription: action.valueDescription
        )
    }

    /// The service a selector names, in the selector convention's order:
    /// ServiceLabelIndex, then an id/name/type spelling, then the service
    /// carrying the characteristic. The same order `ServiceSelectorRule`
    /// applies for execution — one identity rule for staging, evidence and undo.
    static func resolveService(
        in accessory: HomeGraph.Accessory?, service: String?, serviceIndex: Int?,
        characteristic: String
    ) -> HomeGraph.AccessoryService? {
        guard let accessory else { return nil }
        let exact = service.flatMap { id in accessory.services.first { $0.id == id } }
        if let exact { return exact }
        let selected = accessory.selectedService(characteristic, service: service, index: serviceIndex)
        return accessory.services.first { $0.id == selected?.id }
    }

    /// The characteristic's canonical spelling: the graph's type UUID for the
    /// name-or-type the caller used, scoped to the resolved service so two
    /// gangs' characteristics can never collapse into one. An unknown spelling
    /// keeps its own text — the diff then reports a genuine difference rather
    /// than inventing a match.
    static func canonicalCharacteristic(
        _ spelling: String, in service: HomeGraph.AccessoryService?, on accessory: HomeGraph.Accessory?
    ) -> String {
        let candidates: [HomeGraph.CharacteristicRef]
        if let service {
            candidates = service.characteristics
        } else if let accessory {
            candidates = accessory.services.flatMap(\.characteristics)
        } else {
            candidates = []
        }
        let match = candidates.first {
            ServiceSelectorRule.matches(type: $0.type, name: $0.name, wanted: spelling)
        }
        return match?.type ?? spelling
    }

    public init(action: HomeGraph.SceneAction) {
        self.init(
            accessoryId: action.accessoryId,
            service: action.service,
            serviceId: action.serviceId,
            serviceIndex: action.serviceIndex,
            characteristic: action.characteristic,
            valueDescription: action.valueDescription
        )
    }

    public init(
        accessoryId: String?, service: String?, serviceId: String? = nil, serviceIndex: Int? = nil,
        characteristic: String, valueDescription: String
    ) {
        self.accessoryId = accessoryId
        self.service = service
        self.serviceId = serviceId
        self.serviceIndex = serviceIndex
        self.characteristic = characteristic
        self.valueDescription = valueDescription
    }

    private enum CodingKeys: String, CodingKey {
        case accessoryId, service, serviceId, serviceIndex, characteristic, valueDescription
    }

    /// Staged operations serialized before the selector fields existed
    /// must still decode.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accessoryId = try container.decodeIfPresent(String.self, forKey: .accessoryId)
        service = try container.decodeIfPresent(String.self, forKey: .service)
        serviceId = try container.decodeIfPresent(String.self, forKey: .serviceId)
        serviceIndex = try container.decodeIfPresent(Int.self, forKey: .serviceIndex)
        characteristic = try container.decode(String.self, forKey: .characteristic)
        valueDescription = try container.decode(String.self, forKey: .valueDescription)
    }

    /// The canonical service identity: the resolved id when known, the
    /// spelling otherwise.
    var comparableService: String? { (serviceId ?? service)?.lowercased() }

    /// Accessories and characteristics compare without regard to case: the
    /// read renders "Brightness", an agent may write "brightness", and both
    /// name the same characteristic. Ids are unaffected by lowercasing, and
    /// resolving them against the graph keeps distinct accessories apart —
    /// the tolerance here never merges two targets, only two spellings of one.
    var comparableAccessory: String? { accessoryId?.lowercased() }
    var comparableCharacteristic: String { characteristic.lowercased() }

    /// The target value as it compares: numbers by magnitude, so "30" and
    /// "30.0" are the same target; anything else exactly as rendered.
    var comparableValue: String {
        HomeKitValueRendering.comparable(valueDescription) ?? valueDescription
    }

    public static func == (lhs: SceneActionKey, rhs: SceneActionKey) -> Bool {
        lhs.comparableAccessory == rhs.comparableAccessory
            && lhs.comparableService == rhs.comparableService
            && lhs.comparableCharacteristic == rhs.comparableCharacteristic
            && lhs.comparableValue == rhs.comparableValue
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(comparableAccessory)
        hasher.combine(comparableService)
        hasher.combine(comparableCharacteristic)
        hasher.combine(comparableValue)
    }
}

/// A scene action's identity WITHOUT its target value: same accessory, same
/// service gang, same characteristic. This is what lets a removal and an
/// addition on the same subject read as one value edit.
///
/// Deliberately a separate type from `SceneActionKey`, and deliberately not a
/// loosening of its equality: the value is exactly what makes two keys differ,
/// so `SceneActionKey` must keep it.
public struct SceneActionSubject: Hashable, Sendable {
    public let accessoryId: String?
    public let service: String?
    public let characteristic: String

    public init(_ key: SceneActionKey) {
        accessoryId = key.comparableAccessory
        service = key.comparableService
        characteristic = key.comparableCharacteristic
    }
}

/// A comparison operator a characteristic trigger event can express — the
/// HomeClaw hardening vocabulary (spec art_nM0AhJg8, W1). The raw value is
/// the canonical symbol the read side serializes and the agent surface
/// documents; word spellings are accepted on the way in (`TriggerOperator
/// init(spelling:)`) so an agent's "lt" means the same condition as "<".
///
/// An omitted operator means `==` — every pre-W1 event round-trips
/// unchanged — and an unknown spelling is an error, never a fallback.
public enum TriggerOperator: String, Codable, Sendable, Equatable, CaseIterable {
    case equal = "=="
    case notEqual = "!="
    case lessThan = "<"
    case lessThanOrEqual = "<="
    case greaterThan = ">"
    case greaterThanOrEqual = ">="

    /// The operator from an agent-supplied spelling. Symbols are canonical;
    /// the common word forms are accepted so an agent need not guess the
    /// symbol. Anything else — including near-misses like "ltt" — is nil,
    /// which callers refuse (unknown operators error, never fall back).
    public init?(spelling: String) {
        switch spelling.lowercased() {
        case "==", "eq", "equals": self = .equal
        case "!=", "ne", "notEquals": self = .notEqual
        case "<", "lt", "lessThan": self = .lessThan
        case "<=", "le", "lessThanOrEqual": self = .lessThanOrEqual
        case ">", "gt", "greaterThan": self = .greaterThan
        case ">=", "ge", "greaterThanOrEqual": self = .greaterThanOrEqual
        default: return nil
        }
    }

    /// Whether the operator orders values (<, <=, >, >=). Ordered operators
    /// are refused for non-numeric characteristics — a predicate that can
    /// never match is a staging error, not a silent no-op.
    public var isOrdered: Bool {
        switch self {
        case .lessThan, .lessThanOrEqual, .greaterThan, .greaterThanOrEqual: true
        case .equal, .notEqual: false
        }
    }

    /// The words a review card uses: "is below 30", "reaches 30".
    var words: String {
        switch self {
        case .equal: "reaches"
        case .notEqual: "is not"
        case .lessThan: "is below"
        case .lessThanOrEqual: "is at most"
        case .greaterThan: "is above"
        case .greaterThanOrEqual: "is at least"
        }
    }

    /// The HomeKit comparison predicate operator the case maps to — the
    /// factory `HMEventTrigger.predicateForEvaluatingTrigger(
    /// _:relatedBy:toValue:)` takes.
    var comparisonOperator: NSComparisonPredicate.Operator {
        switch self {
        case .equal: .equalTo
        case .notEqual: .notEqualTo
        case .lessThan: .lessThan
        case .lessThanOrEqual: .lessThanOrEqualTo
        case .greaterThan: .greaterThan
        case .greaterThanOrEqual: .greaterThanOrEqualTo
        }
    }

    /// Why this operator cannot apply to the operand, or nil when the
    /// condition is well-formed. `format` is the characteristic metadata
    /// format ("bool", "int", "float", "string", ...); nil stays permissive,
    /// like other capability data. The HomeClaw hardening rules, verbatim:
    /// any-change events take no operator; ordered comparisons refuse
    /// non-numeric operands — never a predicate that can never match.
    static func violation(op: TriggerOperator?, value: HomeKitValue?, format: String?) -> String? {
        switch (op, value) {
        case (nil, _):
            return nil
        case (.some, nil):
            return "watches for any change — an operator needs a value to compare against"
        case (.some(let theOp), .some):
            guard theOp.isOrdered else { return nil }
            switch format {
            case "string":
                return "holds strings — \(theOp.rawValue) needs a numeric characteristic"
            case "bool":
                return "is a boolean — \(theOp.rawValue) needs a numeric characteristic"
            default:
                return nil
            }
        }
    }
}

/// The press an event trigger watches on a stateful programmable switch —
/// the W3 button vocabulary (spec art_nM0AhJg8, W3). The raw value is the
/// canonical spelling the agent surface documents. Fast-mode buttons
/// (the switch reports its press in the event value) and multi-event-mode
/// buttons (one service per gang, addressed by `serviceIndex`) both map to
/// this same kind — the selector convention disambiguates the gang.
public enum SwitchPressKind: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case single
    case double
    case long

    /// How the press reads on a review card and in evidence.
    public var words: String {
        switch self {
        case .single: "single-press"
        case .double: "double-press"
        case .long: "long-press"
        }
    }

    /// The `programmable_switch_event` trigger value the press maps to —
    /// HomeKit's event-value convention (0 single, 1 double, 2 long).
    public var eventValue: Int {
        switch self {
        case .single: 0
        case .double: 1
        case .long: 2
        }
    }
}

/// The significant time a trigger event can be anchored to — HomeKit's
/// `HMSignificantEvent` sunrise/sunset pair. Other cases (midnight and
/// friends) stay unwritten: Niles stages only what its cards can describe.
public enum SignificantTimeEventKind: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case sunrise
    case sunset
}

/// One event an agent proposes for an event trigger (the spec's `HMEvent`
/// model). A trigger is one kind of event per member: presence never mixes
/// with the others; significant-time and duration events mix with
/// characteristic events ("at sunset, when brightness is below 30").
/// Codable is provided by the extension below (tolerant of the pre-W1
/// coded form, which lacked `op`).
public enum TriggerEventSpec: Sendable, Equatable, Hashable {
    /// A characteristic reaching a condition. `value` nil means the event
    /// fires on any change of the characteristic — which has no operand, so
    /// `op` must be nil too. `op` nil means exact-match (`==`) on `value`,
    /// the pre-W1 behavior every existing proposal round-trips unchanged.
    case characteristic(accessoryId: String, characteristic: String, value: HomeKitValue?, op: TriggerOperator? = nil,
                        service: String? = nil, serviceIndex: Int? = nil)
    /// Presence evaluated by HomeKit itself (`HMPresenceEvent`): someone is
    /// at home, or everyone is away. Never asks the app for location access.
    case presence(atHome: Bool)
    case transition(PresenceChange)
    /// Fires at a significant time (sunrise/sunset), optionally offset in
    /// minutes (negative = before). Maps to `HMSignificantTimeEvent` — the
    /// HomeKit mechanism for "30 minutes after sunset". Main events only.
    case significantTime(significantEvent: SignificantTimeEventKind, offsetMinutes: Int? = nil)
    /// An auto-revert: fires N seconds after the trigger runs, ending the
    /// effect. Maps to `HMDurationEvent` — the HomeKit mechanism behind
    /// HomeClaw's auto-revert duration. End events only.
    case duration(seconds: Int = 0)
    /// A stateful programmable switch press (W3): one gang of an Aqara-style
    /// button or a doorbell input, addressed by the W2 selectors — the same
    /// `service`/`serviceIndex` spellings scene actions take. Maps to
    /// `HMCharacteristicEvent<NSNumber>` on `programmable_switch_event`
    /// (value 0 single, 1 double, 2 long) — the event HomeClaw's button
    /// programming writes. Mixes with significant-time and duration events
    /// the way characteristic events do.
    case programmableSwitch(
        accessoryId: String, service: String?, serviceIndex: Int?, press: SwitchPressKind
    )

    /// Whether this event fires when users arrive (vs. leave).
    public var presenceAtHome: Bool? {
        switch self {
        case .characteristic: nil
        case .transition(let change): change.arrives
        case .presence(let atHome): atHome
        case .significantTime: nil
        case .duration: nil
        case .programmableSwitch: nil
        }
    }

    /// The pressed button's service spec — selector-addressed like a scene
    /// action's — or nil for the other event kinds.
    public var programmableSwitchSpec: (accessoryId: String, service: String?, serviceIndex: Int?, press: SwitchPressKind)? {
        switch self {
        case .programmableSwitch(
            let accessoryId, let service, let serviceIndex, let press
        ):
            (accessoryId, service, serviceIndex, press)
        default: nil
        }
    }

    /// True for presence events — the kind that never mixes with the others.
    var isPresence: Bool {
        presenceAtHome != nil
    }
}

// Custom Codable: staged proposals persist their operations, so the
// characteristic case's coding must accept the pre-W1 three-value form
// (no `op`) — a proposal staged before this change must still decode and
// revalidate at launch. The shapes follow Swift's synthesized enum
// conventions (SE-0295, the same ones `HomeGraph.Trigger.Detail`
// documents from observed captures): each case nests under its case name,
// labeled payloads keyed by their labels, unlabeled ones by `_0, _1, …`.
extension TriggerEventSpec: Codable {
    private enum CodingKeys: String, CodingKey {
        case characteristic, presence, transition, significantTime, duration, programmableSwitch
    }
    private enum CharacteristicKeys: String, CodingKey {
        case accessoryId, characteristic, value, op, service, serviceIndex
    }
    private enum PresenceKeys: String, CodingKey { case atHome }
    private enum SignificantTimeKeys: String, CodingKey {
        case significantEvent, offsetMinutes
    }
    private enum ProgrammableSwitchKeys: String, CodingKey {
        case accessoryId, service, serviceIndex, press
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .characteristic(let accessoryId, let characteristic, let value, let op, let service, let index):
            var nested = container.nestedContainer(keyedBy: CharacteristicKeys.self, forKey: .characteristic)
            try nested.encode(accessoryId, forKey: .accessoryId)
            try nested.encode(characteristic, forKey: .characteristic)
            try nested.encode(value, forKey: .value)
            try nested.encodeIfPresent(op, forKey: .op)
            try nested.encodeIfPresent(service, forKey: .service)
            try nested.encodeIfPresent(index, forKey: .serviceIndex)
        case .transition(let change):
            try container.encode(change, forKey: .transition)
        case .presence(let atHome):
            // Single labeled payload: the synthesized form encodes the
            // value directly under the case name (the `{"unknown": "kind"}`
            // convention `HomeGraph.Trigger.Detail` documents).
            try container.encode(atHome, forKey: .presence)
        case .significantTime(let significantEvent, let offsetMinutes):
            var nested = container.nestedContainer(keyedBy: SignificantTimeKeys.self, forKey: .significantTime)
            try nested.encode(significantEvent, forKey: .significantEvent)
            try nested.encodeIfPresent(offsetMinutes, forKey: .offsetMinutes)
        case .duration(let seconds):
            try container.encode(seconds, forKey: .duration)
        case .programmableSwitch(let accessoryId, let service, let serviceIndex, let press):
            var nested = container.nestedContainer(keyedBy: ProgrammableSwitchKeys.self, forKey: .programmableSwitch)
            try nested.encode(accessoryId, forKey: .accessoryId)
            try nested.encodeIfPresent(service, forKey: .service)
            try nested.encodeIfPresent(serviceIndex, forKey: .serviceIndex)
            try nested.encode(press, forKey: .press)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let nested = try? container.nestedContainer(keyedBy: CharacteristicKeys.self, forKey: .characteristic) {
            self = .characteristic(
                accessoryId: try nested.decode(String.self, forKey: .accessoryId),
                characteristic: try nested.decode(String.self, forKey: .characteristic),
                value: try nested.decodeIfPresent(HomeKitValue.self, forKey: .value),
                op: try nested.decodeIfPresent(TriggerOperator.self, forKey: .op),
                service: try nested.decodeIfPresent(String.self, forKey: .service),
                serviceIndex: try nested.decodeIfPresent(Int.self, forKey: .serviceIndex)
            )
            return
        }
        // Single labeled payloads: the direct form first (pre-W1 data),
        // the nested labeled form second (defensive).
        if container.contains(.transition) {
            self = .transition(try container.decode(PresenceChange.self, forKey: .transition))
            return
        }
        if let atHome = try? container.decode(Bool.self, forKey: .presence) {
            self = .presence(atHome: atHome)
            return
        }
        if let nested = try? container.nestedContainer(keyedBy: PresenceKeys.self, forKey: .presence) {
            self = .presence(atHome: try nested.decode(Bool.self, forKey: .atHome))
            return
        }
        if let nested = try? container.nestedContainer(keyedBy: SignificantTimeKeys.self, forKey: .significantTime) {
            self = .significantTime(
                significantEvent: try nested.decode(SignificantTimeEventKind.self, forKey: .significantEvent),
                offsetMinutes: try nested.decodeIfPresent(Int.self, forKey: .offsetMinutes)
            )
            return
        }
        if let seconds = try? container.decode(Int.self, forKey: .duration) {
            self = .duration(seconds: seconds)
            return
        }
        if let nested = try? container.nestedContainer(keyedBy: ProgrammableSwitchKeys.self, forKey: .programmableSwitch) {
            guard let press = try? nested.decode(SwitchPressKind.self, forKey: .press) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .programmableSwitch, in: container,
                    debugDescription: "Unrecognized programmable-switch press kind."
                )
            }
            self = .programmableSwitch(
                accessoryId: try nested.decode(String.self, forKey: .accessoryId),
                service: try nested.decodeIfPresent(String.self, forKey: .service),
                serviceIndex: try nested.decodeIfPresent(Int.self, forKey: .serviceIndex),
                press: press
            )
            return
        }
        throw DecodingError.dataCorruptedError(
            forKey: .characteristic, in: container,
            debugDescription: "Unrecognized trigger event encoding."
        )
    }
}

/// One executable HomeKit mutation — the whole vocabulary an approval can
/// run. Declarative tools stage minimal operations; the executor (the fake in
/// tests, `HomeManagerHomeKitService` on device) applies them. Membership
/// operations carry the already-diffed add/remove lists so approval never
/// re-derives intent from a stale graph.
///
/// Trigger operations enforce the spec's locked rule: creation always adds a
/// DISABLED trigger, and arming one is its own `setTriggerEnabled` operation
/// — a separate proposal the human approves separately.
public enum HomeKitOperation: Codable, Sendable, Equatable, Hashable {
    /// Saved scene actions describe future behavior. Only top-level operations
    /// that issue a device command are excluded from configuration reviews.
    var controlsDevice: Bool {
        switch self {
        case .writeCharacteristic, .executeActionSet, .identifyAccessory, .unblockAccessory: true
        default: false
        }
    }

    case addRoom(homeId: String, name: String)
    case renameRoom(homeId: String, roomId: String, to: String)
    case removeRoom(homeId: String, roomId: String)
    case setZoneRooms(homeId: String, zoneId: String, addRoomIds: [String], removeRoomIds: [String])
    case createZone(homeId: String, name: String)
    case renameZone(homeId: String, zoneId: String, to: String)
    case removeZone(homeId: String, zoneId: String)
    case addActionSet(homeId: String, name: String, actions: [SceneActionSpec])
    case setSceneActions(homeId: String, sceneId: String, add: [SceneActionSpec], remove: [SceneActionKey])
    case renameActionSet(homeId: String, sceneId: String, to: String)
    case removeActionSet(homeId: String, sceneId: String)
    case executeActionSet(homeId: String, sceneId: String)
    case addServiceGroup(homeId: String, name: String, serviceIds: [String])
    case renameServiceGroup(homeId: String, groupId: String, to: String)
    case setServiceGroupMembers(
        homeId: String, groupId: String, addServiceIds: [String], removeServiceIds: [String]
    )
    case removeServiceGroup(homeId: String, groupId: String)
    /// Rename one service of an accessory (`HMService.updateName`) — the
    /// W2 tool. The target travels as a `ServiceRefSpec` (selector
    /// convention); resolution pins it to the service id before the write
    /// runs, and the revert swaps the names back.
    case setDisplayType(homeId: String, accessoryId: String, serviceId: String, type: String?)
    case renameService(homeId: String, target: ServiceRefSpec, to: String)
    case addTimerTrigger(
        homeId: String, name: String, fireDate: Date, recurrence: [String: Int], sceneId: String?
    )
    /// `endEvents` restore the prior state after a duration; `executeOnce`
    /// has HomeKit disable the trigger after its first fire.
    case addEventTrigger(
        homeId: String, name: String, events: [TriggerEventSpec], endEvents: [TriggerEventSpec],
        executeOnce: Bool, sceneId: String?
    )
    case setTriggerEnabled(homeId: String, triggerId: String, enabled: Bool)
    case updateTimerTrigger(homeId: String, triggerId: String, fireDate: Date, recurrence: [String: Int])
    /// Edit an event trigger's contents. The event list is declarative (a
    /// full replacement, like `set_scene_actions`); predicate follows the
    /// events — presence events imply the presence predicate, characteristic
    /// events run none. `endEvents`, `recurrences`, and `executeOnce` are
    /// optional: nil leaves the current value untouched. `sceneId` re-points
    /// the trigger's scene when passed, and leaves the links alone when nil.
    /// The create/arm firewall holds: nothing here changes `isEnabled`.
    case updateEventTrigger(
        homeId: String, triggerId: String, events: [TriggerEventSpec], endEvents: [TriggerEventSpec]?,
        recurrences: [[String: Int]]?, executeOnce: Bool?, sceneId: String?
    )
    case renameTrigger(homeId: String, triggerId: String, to: String)
    case removeTrigger(homeId: String, triggerId: String)
    case renameAccessory(homeId: String, accessoryId: String, to: String)
    case identifyAccessory(homeId: String, accessoryId: String)
    case assignAccessoryToRoom(homeId: String, accessoryId: String, roomId: String)
    case unblockAccessory(homeId: String, accessoryId: String)
    case removeAccessory(homeId: String, accessoryId: String)
    /// A direct characteristic write — the value applies to the device the
    /// moment the proposal executes. The spec travels in the scene-action
    /// shape (accessory, optional service, characteristic, value) because it
    /// is the same object; resolution re-derives the live characteristic.
    case writeCharacteristic(homeId: String, action: SceneActionSpec)
    /// Save (create or replace) one webhook configuration — device-local,
    /// not a HomeKit mutation, but part of the approval vocabulary so the
    /// staged-write pipeline stays the only path an approval can run. The
    /// configuration carries no token (see `WebhookConfiguration`).
    case configureWebhook(WebhookConfiguration)
    /// Delete one webhook configuration (and, at the app layer, its token).
    case removeWebhook(webhookId: String)
}

/// Read access plus the mutation vocabulary proposals execute.
///
/// Conformed by `FakeHomeKitService` (unit tests and previews) and
/// `HomeManagerHomeKitService` (the real shared home database). Operations
/// are not transactional — HomeKit has no rollback — so an executor applies
/// them in order and the caller records what actually applied.
///
/// Codable so staged proposals persist with the operations approval would
/// run — the execution detail survives a relaunch with its envelope.
public protocol HomeKitWriting: HomeKitService {
    /// Applies one operation, returning the created object's id when the
    /// operation creates one (a new room, scene, or service group).
    ///
    /// Throws when HomeKit rejects the operation — including when the graph
    /// changed between staging and approval so the staged reference no longer
    /// resolves. The proposal store records the failure on the proposal.
    func perform(_ operation: HomeKitOperation) async throws -> String?

    /// The webhook configurations this executor holds — device-local state,
    /// not HomeKit. Staging validates webhook updates and deletes against
    /// this list, and the evidence read-back confirms approved configuration
    /// writes against it.
    func webhookConfigurations() async -> [WebhookConfiguration]
}

/// Why an executor refused or failed an operation. Executors throw this; the
/// proposal store records the message on the proposal for agent and human.
public enum HomeKitWriteError: Error, Equatable, Sendable {
    /// The staged reference (room, zone, scene, group, home) no longer resolves.
    case objectMissing(String)
    /// HomeKit rejects duplicate names for rooms, scenes, and groups.
    case duplicateName(String)
    /// The operation is malformed (e.g. an unknown service in a group diff).
    case invalidOperation(String)

    public var message: String {
        switch self {
        case .objectMissing(let detail): detail
        case .duplicateName(let detail): detail
        case .invalidOperation(let detail): detail
        }
    }
}

extension HomeKitWriteError: CustomStringConvertible {
    /// Evidence and logs carry the sentence, not the enum case —
    /// `String(describing:)` on the bare enum prints
    /// `invalidOperation("…")` around the words a human needs.
    public var description: String { message }
}

extension HomeGraph.Accessory {
    /// The write side's shared graph lookup: one characteristic of this
    /// accessory, optionally within a named service, matched by type UUID or
    /// friendly name — the same rule the device-side resolver runs, so
    /// staging, evidence, and execution agree on the target.
    public func characteristic(_ name: String, service: String?) -> HomeGraph.CharacteristicRef? {
        let services = service.map { wanted in
            self.services.filter {
                $0.id.caseInsensitiveCompare(wanted) == .orderedSame
                    || $0.name.caseInsensitiveCompare(wanted) == .orderedSame
                    || $0.serviceType.map { $0.caseInsensitiveCompare(wanted) == .orderedSame } == true
            }
        } ?? self.services
        for candidate in services {
            if let ref = candidate.characteristics.first(where: {
                ServiceSelectorRule.matches(type: $0.type, name: $0.name, wanted: name)
            }) {
                return ref
            }
        }
        return nil
    }
}

extension HomeGraph.Home {
    /// The accessory a spelling names: its id, or its name when exactly one
    /// accessory carries it. HomeKit does not require accessory names to be
    /// unique, so an ambiguous name resolves to nothing and the caller keeps
    /// the spelling it was given — never a guess between two devices.
    func accessory(spelled: String?) -> HomeGraph.Accessory? {
        guard let spelled, !spelled.isEmpty else { return nil }
        let accessories = rooms.flatMap(\.accessories)
        if let byId = accessories.first(where: { $0.id.caseInsensitiveCompare(spelled) == .orderedSame }) {
            return byId
        }
        let byName = accessories.filter { $0.name.caseInsensitiveCompare(spelled) == .orderedSame }
        return byName.count == 1 ? byName[0] : nil
    }
}

// MARK: - Canonical trigger-event identity

/// The canonical identity of a trigger event — the same event however the
/// characteristic was spelled (friendly name or type UUID). The ONE matching
/// rule for staging diffs and evidence read-back on event-trigger edits, per
/// the locked "one shared view, one matching rule" decision: a proposal the
/// card shows as changed is what execution and the read-back both see.
struct CanonicalTriggerEvent: Equatable, Hashable, Sendable {
    var isPresence: Bool
    /// Presence events only: which way presence goes, when the graph
    /// recorded it (live presence refs lose the direction; nil = unknown).
    var atHome: Bool?
    var accessoryId: String?
    var serviceID: String?
    var characteristicType: String?
    var valueDescription: String?
    /// The comparison operator, exactly as staged (`nil` = exact match) —
    /// part of the event's identity, so an edit that changes an event's
    /// operator is a change the card shows.
    var `op`: TriggerOperator?

    init(
        isPresence: Bool, atHome: Bool?, accessoryId: String?, serviceID: String? = nil,
        characteristicType: String?, valueDescription: String?,
        op: TriggerOperator? = nil
    ) {
        self.serviceID = serviceID
        self.isPresence = isPresence
        self.atHome = atHome
        self.accessoryId = accessoryId
        self.characteristicType = characteristicType
        self.valueDescription = valueDescription
        self.op = op
    }

    /// The event's identity without its watched value. Two events that agree
    /// on every one of these are the same watch — so a value that moved is a
    /// value edit on the card, not a removed event and an added one.
    ///
    /// Presence, significant-time, duration and switch presses carry their
    /// meaning in the value itself; those never pair, and they are not meant
    /// to: a different sunset offset is a different automation.
    var subject: CanonicalTriggerEventSubject {
        CanonicalTriggerEventSubject(
            isPresence: isPresence,
            atHome: atHome,
            accessoryId: accessoryId?.lowercased(),
            serviceID: serviceID,
            characteristicType: characteristicType?.lowercased(),
            op: op
        )
    }

    /// The identity a value edit pairs on — a characteristic threshold event
    /// only. Every other kind carries its meaning in the value (a presence
    /// direction, a sunset offset, a switch press), so a differing value there
    /// is a different automation and stays a removal plus an addition.
    var thresholdSubject: CanonicalTriggerEventSubject? {
        guard !isPresence,
            let characteristicType,
            characteristicType != TriggerEventSpec.significantTimeKind,
            characteristicType != TriggerEventSpec.durationKind,
            characteristicType != TriggerEventSpec.programmableSwitchKind
        else { return nil }
        return subject
    }

    /// The watched value as it compares — see `HomeKitValueRendering`. The
    /// read renders a re-read value "30.0" where the spec said "30"; that is
    /// the same watch, and must not read as an edit.
    private var comparableValue: String? {
        HomeKitValueRendering.comparable(valueDescription)
    }

    static func == (lhs: CanonicalTriggerEvent, rhs: CanonicalTriggerEvent) -> Bool {
        lhs.isPresence == rhs.isPresence && lhs.serviceID == rhs.serviceID
            && lhs.atHome == rhs.atHome
            && lhs.accessoryId?.lowercased() == rhs.accessoryId?.lowercased()
            && lhs.characteristicType?.lowercased() == rhs.characteristicType?.lowercased()
            && lhs.comparableValue == rhs.comparableValue
            && lhs.op == rhs.op
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(serviceID)
        hasher.combine(isPresence)
        hasher.combine(atHome)
        hasher.combine(accessoryId?.lowercased())
        hasher.combine(characteristicType?.lowercased())
        hasher.combine(comparableValue)
        hasher.combine(`op`)
    }
}

/// A trigger event's identity without its watched value — see
/// `CanonicalTriggerEvent.subject`.
struct CanonicalTriggerEventSubject: Hashable, Sendable {
    var isPresence: Bool
    var atHome: Bool?
    var accessoryId: String?
    var serviceID: String?
    var characteristicType: String?
    var op: TriggerOperator?
}

extension TriggerEventSpec {
    /// Canonical form of a proposed event, with the characteristic's spelling
    /// resolved to the graph's canonical type via the shared name-or-UUID rule.
    func canonicalKey(in home: HomeGraph.Home) -> CanonicalTriggerEvent {
        switch self {
        case .characteristic(let accessoryId, let characteristic, let value, let op, let service, let index):
            // The accessory spelling resolves the same way a scene action's
            // does — id or unique name — so a restated event keys on the
            // accessory the graph knows, not on how it was written down.
            let accessory = home.accessory(spelled: accessoryId)
            let serviceID = accessory?.selectedService(characteristic, service: service, index: index)?.id
            let canonicalType = accessory?.characteristic(characteristic, service: serviceID)?.type
            return CanonicalTriggerEvent(
                isPresence: false,
                atHome: nil,
                accessoryId: accessory?.id ?? accessoryId, serviceID: serviceID,
                characteristicType: canonicalType ?? characteristic,
                valueDescription: value?.rendered,
                // Equality is omission — the one identity for `==`, matching
                // the read side's canonicalization.
                op: op == .equal ? nil : op
            )
        case .transition(let change): return change.key
        case .presence(let atHome):
            return CanonicalTriggerEvent(
                isPresence: true, atHome: atHome,
                accessoryId: nil, characteristicType: nil, valueDescription: nil
            )
        case .significantTime(let significantEvent, let offsetMinutes):
            return CanonicalTriggerEvent(
                isPresence: false, atHome: nil,
                accessoryId: nil, characteristicType: Self.significantTimeKind,
                valueDescription: Self.significantTimeValue(significantEvent, offsetMinutes)
            )
        case .duration(let seconds):
            return CanonicalTriggerEvent(
                isPresence: false, atHome: nil,
                accessoryId: nil, characteristicType: Self.durationKind,
                valueDescription: String(describing: seconds)
            )
        case .programmableSwitch(let accessoryId, let service, let index, let press):
            let accessory = home.accessory(spelled: accessoryId)
            return CanonicalTriggerEvent(
                isPresence: false, atHome: nil,
                accessoryId: accessory?.id ?? accessoryId,
                serviceID: accessory?.selectedService(Self.programmableSwitchEventType, service: service, index: index)?.id,
                characteristicType: Self.programmableSwitchKind,
                valueDescription: Self.programmableSwitchValue(press)
            )
        }
    }

    /// The canonical characteristicType marker for a significant-time event.
    static let significantTimeKind = "significantTime"
    /// The canonical characteristicType marker for a duration event.
    static let durationKind = "duration"
    /// The canonical characteristicType marker for a programmable-switch
    /// press (W3).
    static let programmableSwitchKind = "programmableSwitch"
    /// The HomeKit characteristic type a stateful programmable switch
    /// reports presses on (`programmable_switch_event`, 0x0073 — the
    /// event HomeClaw's button programming writes).
    static let programmableSwitchEventType = "00000073-0000-1000-8000-0026BB765291"
    /// The event-value rendering per press kind — `HMCharacteristicEvent
    /// <NSNumber>` trigger values on `programmable_switch_event` (0 =
    /// single, 1 = double, 2 = long).
    static func programmableSwitchValue(_ press: SwitchPressKind) -> String {
        switch press {
        case .single: "0"
        case .double: "1"
        case .long: "2"
        }
    }

    /// The press kind an event value maps back to, or nil when the value is
    /// not one Niles writes — an unknown rendering on the read side stays
    /// what it is, never a guessed press.
    static func press(forEventValue raw: Int) -> SwitchPressKind? {
        switch raw {
        case 0: .single
        case 1: .double
        case 2: .long
        default: nil
        }
    }

    private static func significantTimeValue(
        _ event: SignificantTimeEventKind, _ offsetMinutes: Int?
    ) -> String {
        // The same rendering the graph's EventRef canonicalKey produces:
        // "sunset 30m" / "sunset -30m" / "sunset".
        guard let offsetMinutes else { return event.rawValue }
        return "\(event.rawValue) \(offsetMinutes)m"
    }
}

extension HomeGraph.EventRef {
    /// Canonical form of an event read from the graph. The stored
    /// characteristic spelling may be a friendly name (the fake) or a type
    /// UUID (live data); canonicalize it through the same lookup so both
    /// sides of a diff compare equal.
    func canonicalKey(in home: HomeGraph.Home) -> CanonicalTriggerEvent {
        if let presenceChange { return presenceChange.key }
        if type.lowercased().contains("presence") {
            return CanonicalTriggerEvent(
                isPresence: true,
                atHome: valueDescription.map { $0.caseInsensitiveCompare("atHome") == .orderedSame },
                accessoryId: nil, characteristicType: nil, valueDescription: nil
            )
        }
        if type == TriggerEventSpec.significantTimeKind {
            return CanonicalTriggerEvent(
                isPresence: false, atHome: nil,
                accessoryId: nil,
                characteristicType: TriggerEventSpec.significantTimeKind,
                valueDescription: [valueDescription, offsetMinutes.map { "\($0)m" }]
                    .compactMap { $0 }.joined(separator: " ")
            )
        }
        if type == TriggerEventSpec.durationKind {
            return CanonicalTriggerEvent(
                isPresence: false, atHome: nil,
                accessoryId: nil,
                characteristicType: TriggerEventSpec.durationKind,
                valueDescription: valueDescription
            )
        }
        if type == TriggerEventSpec.programmableSwitchKind {
            // The read-back carries the accessory and press value; the
            // service index is read, not matched — identity is accessory +
            // press, the same shape the spec side keys.
            return CanonicalTriggerEvent(
                isPresence: false, atHome: nil,
                accessoryId: home.accessory(spelled: accessoryId)?.id ?? accessoryId,
                serviceID: serviceId ?? home.accessory(spelled: accessoryId)?.selectedService(
                    TriggerEventSpec.programmableSwitchEventType, service: nil, index: serviceIndex)?.id,
                characteristicType: TriggerEventSpec.programmableSwitchKind,
                valueDescription: valueDescription
            )
        }
        let accessory = home.accessory(spelled: accessoryId)
        let serviceID = serviceId ?? characteristicType.flatMap {
            accessory?.selectedService($0, service: nil, index: serviceIndex)?.id
        }
        let canonicalType = characteristicType.flatMap { accessory?.characteristic($0, service: serviceID)?.type }
        return CanonicalTriggerEvent(
            isPresence: false, atHome: nil,
            accessoryId: accessory?.id ?? accessoryId, serviceID: serviceID,
            characteristicType: canonicalType ?? characteristicType,
            valueDescription: valueDescription,
            op: op.flatMap(TriggerOperator.init(rawValue:)) == .equal ? nil : op.flatMap(TriggerOperator.init(rawValue:))
        )
    }
}
