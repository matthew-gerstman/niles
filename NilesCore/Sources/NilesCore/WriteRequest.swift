import Foundation

/// The typed form of one write-tool call, parsed from decoded tool
/// arguments (`ToolArgument`).
///
/// Parsing is the tool layer's job (the planner is pure over typed input);
/// failures throw `ProposalStoreError.invalidArguments` with the offending
/// argument or action index named, so agents can fix and retry in-band.
public enum WriteRequest: Sendable, Equatable {
    case createRoom(homeId: String, name: String)
    case renameRoom(roomId: String, name: String)
    case deleteRoom(roomId: String)
    case setZoneRooms(zoneId: String, roomIds: [String])
    case createZone(homeId: String, name: String)
    case renameZone(zoneId: String, name: String)
    case deleteZone(zoneId: String)
    case createScene(homeId: String, name: String, actions: [SceneActionSpec])
    case setSceneActions(sceneId: String, actions: [SceneActionSpec])
    case renameScene(sceneId: String, name: String)
    case deleteScene(sceneId: String, deleteLinkedTriggers: Bool)
    case executeScene(sceneId: String)
    case createServiceGroup(homeId: String, name: String, serviceIds: [String])
    case renameServiceGroup(groupId: String, name: String)
    case setServiceGroupMembers(groupId: String, serviceIds: [String])
    case deleteServiceGroup(groupId: String)
    case createTimerTrigger(
        homeId: String, name: String, fireDate: Date, recurrence: [String: Int]?, sceneId: String?
    )
    case createEventTrigger(
        homeId: String, name: String, events: [TriggerEventSpec], endEvents: [TriggerEventSpec],
        executeOnce: Bool, sceneId: String?
    )
    case updateEventTrigger(
        triggerId: String, events: [TriggerEventSpec], endEvents: [TriggerEventSpec]?,
        recurrences: [[String: Int]]?, executeOnce: Bool?, sceneId: String?
    )
    case setTriggerState(triggerId: String, enabled: Bool, fireDate: Date?, recurrence: [String: Int]?)
    case deleteTrigger(triggerId: String)
    case renameAccessory(accessoryId: String, name: String)
    case identifyAccessory(accessoryId: String)
    case assignAccessoryToRoom(accessoryId: String, roomId: String)
    case unblockAccessory(accessoryId: String)
    case removeAccessory(accessoryId: String)
    /// Rename one service of an accessory (`HMService.updateName`) — the
    /// W2 tool. Exactly one selector spelling (service or serviceIndex)
    /// names the gang; the parse refuses both or neither.
    case renameService(accessoryId: String, service: String?, serviceIndex: Int?, name: String)
    /// A direct characteristic write, staged as a device-immediate proposal.
    case writeCharacteristic(
        accessoryId: String, service: String?, serviceIndex: Int?, characteristic: String, value: HomeKitValue
    )
    /// Set (or re-set) a user-defined device alias (W5) — staged like any
    /// write; the proposal shows the alias and its target.
    case setAlias(accessoryId: String, serviceId: String?, alias: String)
    /// Re-point an existing alias's text by alias id.
    case updateAlias(aliasId: String, alias: String)
    /// Remove one alias by id.
    case removeAlias(aliasId: String)
    /// The paired revert of an executed proposal, staged by the store itself
    /// (`create(.undo, proposalId)`). Planning cannot build it — the
    /// RevertPlan lives in store state — so `ProposalStore.stage` intercepts
    /// kind-undo calls before planning. This case exists so the unified
    /// create verb resolves and parses; it is only ever planned when it
    /// arrives as a batch member, where the planner refuses it outright
    /// (an undo's conflict check must run against the live home alone).
    case undoProposal(proposalId: String)
    /// Read-only planning step of `migrate_actions` (W3): list every scene
    /// action and trigger event referencing the accessory. Stages nothing —
    /// the plan rides the tool result, never the pipeline.
    case planAccessoryMigration(accessoryId: String)
    /// Staged apply of `migrate_actions` (W3): rewrite every reference to
    /// the old accessory — scene actions and trigger events — to the new
    /// one. The review card carries the full before/after list; undo
    /// reverts the rewrite.
    case applyAccessoryMigration(accessoryId: String, replacementId: String)

    public static func parse(tool: String, arguments: [String: ToolArgument]?) throws -> WriteRequest {
        let args = Args(arguments)
        switch tool {
        case "create_room":
            return .createRoom(homeId: try args.string("homeId"), name: try args.string("name"))
        case "rename_room":
            return .renameRoom(roomId: try args.string("roomId"), name: try args.string("name"))
        case "delete_room":
            return .deleteRoom(roomId: try args.string("roomId"))
        case "set_zone_rooms":
            return .setZoneRooms(zoneId: try args.string("zoneId"), roomIds: try args.stringArray("roomIds"))
        case "create_zone":
            return .createZone(homeId: try args.string("homeId"), name: try args.string("name"))
        case "rename_zone":
            return .renameZone(zoneId: try args.string("zoneId"), name: try args.string("name"))
        case "delete_zone":
            return .deleteZone(zoneId: try args.string("zoneId"))
        case "create_scene":
            return .createScene(
                homeId: try args.string("homeId"),
                name: try args.string("name"),
                actions: try args.actionArray("actions")
            )
        case "set_scene_actions":
            return .setSceneActions(sceneId: try args.string("sceneId"), actions: try args.actionArray("actions"))
        case "rename_scene":
            return .renameScene(sceneId: try args.string("sceneId"), name: try args.string("name"))
        case "delete_scene":
            return .deleteScene(
                sceneId: try args.string("sceneId"),
                deleteLinkedTriggers: try args.optionalBool("deleteLinkedTriggers") ?? false
            )
        case "execute_scene":
            return .executeScene(sceneId: try args.string("sceneId"))
        case "create_service_group":
            return .createServiceGroup(
                homeId: try args.string("homeId"),
                name: try args.string("name"),
                serviceIds: try args.optionalStringArray("serviceIds") ?? []
            )
        case "rename_service_group":
            return .renameServiceGroup(groupId: try args.string("groupId"), name: try args.string("name"))
        case "set_service_group_members":
            return .setServiceGroupMembers(
                groupId: try args.string("groupId"),
                serviceIds: try args.stringArray("serviceIds")
            )
        case "delete_service_group":
            return .deleteServiceGroup(groupId: try args.string("groupId"))
        case "create_timer_trigger":
            return .createTimerTrigger(
                homeId: try args.string("homeId"),
                name: try args.string("name"),
                fireDate: try args.isoDate("fireDate"),
                recurrence: try args.optionalRecurrence("recurrence"),
                sceneId: try args.optionalString("sceneId")
            )
        case "create_event_trigger":
            return .createEventTrigger(
                homeId: try args.string("homeId"),
                name: try args.string("name"),
                events: try args.eventArray("events"),
                endEvents: try args.optionalEventArray("endEvents") ?? [],
                executeOnce: try args.optionalBool("executeOnce") ?? false,
                sceneId: try args.optionalString("sceneId")
            )
        case "update_event_trigger":
            return .updateEventTrigger(
                triggerId: try args.string("triggerId"),
                events: try args.eventArray("events"),
                endEvents: try args.optionalEventArray("endEvents"),
                recurrences: try args.optionalRecurrenceArray("recurrences"),
                executeOnce: try args.optionalBool("executeOnce"),
                sceneId: try args.optionalString("sceneId")
            )
        case "set_trigger_state":
            return .setTriggerState(
                triggerId: try args.string("triggerId"),
                enabled: try args.bool("enabled"),
                fireDate: try args.optionalIsoDate("fireDate"),
                recurrence: try args.optionalRecurrence("recurrence")
            )
        case "delete_trigger":
            return .deleteTrigger(triggerId: try args.string("triggerId"))
        case "rename_accessory":
            return .renameAccessory(accessoryId: try args.string("accessoryId"), name: try args.string("name"))
        case "identify_accessory":
            return .identifyAccessory(accessoryId: try args.string("accessoryId"))
        case "assign_accessory_to_room":
            return .assignAccessoryToRoom(
                accessoryId: try args.string("accessoryId"),
                roomId: try args.string("roomId")
            )
        case "unblock_accessory":
            return .unblockAccessory(accessoryId: try args.string("accessoryId"))
        case "remove_accessory":
            return .removeAccessory(accessoryId: try args.string("accessoryId"))
        case "rename_service":
            let service = try args.optionalString("service")
            let serviceIndex = try args.optionalInt("serviceIndex")
            guard (service == nil) != (serviceIndex == nil) else {
                throw ProposalStoreError.invalidArguments(
                    "rename_service takes exactly one service selector — pass “service” (id, name, or type) or “serviceIndex” (1-based ServiceLabelIndex), never both, never neither."
                )
            }
            return .renameService(
                accessoryId: try args.string("accessoryId"),
                service: service,
                serviceIndex: serviceIndex,
                name: try args.string("name")
            )
        case "write_characteristic":
            let service = try args.optionalString("service")
            let serviceIndex = try args.optionalInt("serviceIndex")
            guard service == nil || serviceIndex == nil else {
                throw ProposalStoreError.invalidArguments(
                    "write_characteristic takes one service selector — pass “service” or “serviceIndex”, never both."
                )
            }
            return .writeCharacteristic(
                accessoryId: try args.string("accessoryId"),
                service: service,
                serviceIndex: serviceIndex,
                characteristic: try args.string("characteristic"),
                value: try args.value("value")
            )
        case "undo_proposal":
            return .undoProposal(proposalId: try args.string("proposalId"))
        case "migrate_actions":
            // W3. `apply: false` (or omitted) is the read-only planning
            // step — nothing stages; `apply: true` stages the rewrite as
            // one proposal. One tool, two verbs, the second one staged.
            let accessoryId = try args.string("accessoryId")
            if try args.optionalBool("apply") ?? false {
                return .applyAccessoryMigration(
                    accessoryId: accessoryId, replacementId: try args.string("replacementId")
                )
            }
            return .planAccessoryMigration(accessoryId: accessoryId)
        case "set_alias":
            return .setAlias(
                accessoryId: try args.string("accessoryId"),
                serviceId: try args.optionalString("serviceId"),
                alias: try args.string("alias")
            )
        case "update_alias":
            return .updateAlias(aliasId: try args.string("aliasId"), alias: try args.string("alias"))
        case "remove_alias":
            return .removeAlias(aliasId: try args.string("aliasId"))
        default:
            throw ProposalStoreError.unknownTool(tool)
        }
    }
}

/// Argument accessors with precise, agent-readable failure messages.
private struct Args {
    let raw: [String: ToolArgument]?

    init(_ raw: [String: ToolArgument]?) {
        self.raw = raw
    }

    func string(_ name: String) throws -> String {
        guard let value = raw?[name] else {
            throw ProposalStoreError.invalidArguments("Missing required argument “\(name)”.")
        }
        guard let string = value.stringValue else {
            throw ProposalStoreError.invalidArguments("Argument “\(name)” must be a string.")
        }
        return string
    }

    func stringArray(_ name: String) throws -> [String] {
        guard let value = raw?[name] else {
            throw ProposalStoreError.invalidArguments("Missing required argument “\(name)”.")
        }
        guard let array = value.arrayValue else {
            throw ProposalStoreError.invalidArguments("Argument “\(name)” must be an array of strings.")
        }
        return try array.enumerated().map { index, element in
            guard let string = element.stringValue else {
                throw ProposalStoreError.invalidArguments(
                    "Argument “\(name)”: element \(index) must be a string."
                )
            }
            return string
        }
    }

    func optionalStringArray(_ name: String) throws -> [String]? {
        guard let value = raw?[name] else { return nil }
        guard let array = value.arrayValue else {
            throw ProposalStoreError.invalidArguments("Argument “\(name)” must be an array of strings.")
        }
        return try array.enumerated().map { index, element in
            guard let string = element.stringValue else {
                throw ProposalStoreError.invalidArguments(
                    "Argument “\(name)”: element \(index) must be a string."
                )
            }
            return string
        }
    }

    func optionalString(_ name: String) throws -> String? {
        guard let rawValue = raw?[name] else { return nil }
        guard let string = rawValue.stringValue else {
            throw ProposalStoreError.invalidArguments("Argument “\(name)” must be a string.")
        }
        return string.isEmpty ? nil : string
    }

    /// An optional 1-based service index — the W2 selector spelling.
    func optionalInt(_ name: String) throws -> Int? {
        guard let value = raw?[name], value != .null else { return nil }
        guard let int = value.intValue else {
            throw ProposalStoreError.invalidArguments(
                "Argument “\(name)” must be an integer (1-based ServiceLabelIndex)."
            )
        }
        guard int >= 1 else {
            throw ProposalStoreError.invalidArguments(
                "Argument “\(name)” must be 1-based — index 0 does not exist in HomeKit."
            )
        }
        return int
    }

    /// The same rule for an index inside a decoded action/event object.
    private func optionalInt(_ raw: ToolArgument?, name: String) throws -> Int? {
        guard let raw, raw != .null else { return nil }
        guard let int = raw.intValue else {
            throw ProposalStoreError.invalidArguments(
                "Argument “\(name)” must be an integer (1-based ServiceLabelIndex)."
            )
        }
        guard int >= 1 else {
            throw ProposalStoreError.invalidArguments(
                "Argument “\(name)” must be 1-based — index 0 does not exist in HomeKit."
            )
        }
        return int
    }

    /// A HomeKit value argument — a number, string, or boolean.
    func value(_ name: String) throws -> HomeKitValue {
        guard let parsed = Self.homeKitValue(raw?[name]) else {
            throw ProposalStoreError.invalidArguments("Argument “\(name)” must be a number, string, or boolean.")
        }
        return parsed
    }

    /// An optional boolean flag; absent means false.
    func optionalBool(_ name: String) throws -> Bool? {
        guard let value = raw?[name] else { return nil }
        guard case .bool(let bool) = value else {
            throw ProposalStoreError.invalidArguments("Argument “\(name)” must be a boolean.")
        }
        return bool
    }

    func bool(_ name: String) throws -> Bool {
        guard let value = raw?[name] else {
            throw ProposalStoreError.invalidArguments("Missing required argument “\(name)”.")
        }
        guard case .bool(let bool) = value else {
            throw ProposalStoreError.invalidArguments("Argument “\(name)” must be a boolean.")
        }
        return bool
    }

    /// An ISO-8601 timestamp, e.g. `2026-11-09T07:30:00Z`.
    func isoDate(_ name: String) throws -> Date {
        guard let date = try optionalIsoDate(name) else {
            throw ProposalStoreError.invalidArguments("Missing required argument “\(name)”.")
        }
        return date
    }

    func optionalIsoDate(_ name: String) throws -> Date? {
        guard let string = try optionalString(name) else { return nil }
        guard let date = ISOTimestamps.parse(string) else {
            throw ProposalStoreError.invalidArguments(
                "Argument “\(name)” must be ISO-8601, e.g. \(Self.isoExample)."
            )
        }
        return date
    }

    /// An optional DateComponents dictionary, e.g. `{"hour": 7, "minute": 30}` —
    /// the same shape `get_triggers` renders. Component names are HomeKit's
    /// date components; unknown names are rejected so agents fix the request
    /// instead of staging a recurrence that silently never matches.
    func optionalRecurrence(_ name: String) throws -> [String: Int]? {
        guard let value = raw?[name] else { return nil }
        return try recurrence(value, at: name)
    }

    /// One date-components object, e.g. `{"hour": 7, "minute": 30}` — the
    /// same shape `get_triggers` renders. Component names are HomeKit's date
    /// components; unknown names are rejected so agents fix the request
    /// instead of staging a recurrence that silently never matches.
    private func recurrence(_ value: ToolArgument, at name: String) throws -> [String: Int] {
        guard let object = value.objectValue else {
            throw ProposalStoreError.invalidArguments(
                "Argument “\(name)” must be an object of date components, e.g. {\"hour\": 7, \"minute\": 30}."
            )
        }
        var components: [String: Int] = [:]
        for (key, rawValue) in object {
            guard Self.recurrenceKeys.contains(key) else {
                throw ProposalStoreError.invalidArguments(
                    "Argument “\(name)”: unknown component “\(key)”. Valid components: \(Self.recurrenceKeys.sorted().joined(separator: ", "))."
                )
            }
            guard case .int(let int) = rawValue else {
                throw ProposalStoreError.invalidArguments(
                    "Argument “\(name)”: component “\(key)” must be a number."
                )
            }
            components[key] = int
        }
        return components
    }

    /// An optional array of day-of-week recurrences for event triggers —
    /// e.g. `[\{"weekday": 1\}]`. Shape validation happens here; the
    /// weekday-only rule is enforced where the write is resolved (event
    /// triggers recur weekly, not daily).
    func optionalRecurrenceArray(_ name: String) throws -> [[String: Int]]? {
        guard let value = raw?[name] else { return nil }
        guard let array = value.arrayValue else {
            throw ProposalStoreError.invalidArguments(
                "Argument “\(name)” must be an array of date components, e.g. [{\"weekday\": 1}]."
            )
        }
        return try array.enumerated().map { index, element in
            try recurrence(element, at: "\(name)[\(index)]")
        }
    }

    /// An optional array of trigger events; absent means "leave unchanged".
    func optionalEventArray(_ name: String) throws -> [TriggerEventSpec]? {
        guard raw?[name] != nil else { return nil }
        return try eventArray(name)
    }

    func eventArray(_ name: String) throws -> [TriggerEventSpec] {
        guard let value = raw?[name] else {
            throw ProposalStoreError.invalidArguments("Missing required argument “\(name)”.")
        }
        guard let array = value.arrayValue else {
            throw ProposalStoreError.invalidArguments(
                "Argument “\(name)” must be an array of {accessoryId, characteristic, value?} or {presence} objects."
            )
        }
        return try array.enumerated().map { index, element in try event(element, at: index, in: name) }
    }

    private func event(_ element: ToolArgument, at index: Int, in name: String) throws -> TriggerEventSpec {
        let prefix = "Event \(index + 1): "
        guard let object = element.objectValue else {
            throw ProposalStoreError.invalidArguments(
                prefix + "must be an object with accessoryId and characteristic, or with presence."
            )
        }
        // Duration (auto-revert) events: {durationSeconds: N} — end events
        // only; the planner refuses a duration in `events` by name.
        if let seconds = object["durationSeconds"]?.intValue {
            return .duration(seconds: seconds)
        }
        if let significant = object["significantTime"]?.stringValue {
            let kind = SignificantTimeEventKind(
                rawValue: significant.lowercased().trimmingCharacters(in: .whitespaces)
            )
            guard let kind else {
                throw ProposalStoreError.invalidArguments(
                    prefix + "significantTime must be “sunrise” or “sunset”."
                )
            }
            let offset = object["offsetMinutes"]?.intValue
            return .significantTime(significantEvent: kind, offsetMinutes: offset)
        }
        if let presence = object["presence"]?.stringValue {
            switch presence {
            case "atHome": return .presence(atHome: true)
            case "away": return .presence(atHome: false)
            default:
                throw ProposalStoreError.invalidArguments(
                    prefix + "presence must be “atHome” or “away”."
                )
            }
        }
        // Button press (W3): {accessoryId, press, service?|serviceIndex?} —
        // the same selector spellings scene actions take, same
        // both-or-neither refusal.
        if let pressSpelling = object["press"]?.stringValue {
            guard let press = SwitchPressKind(
                rawValue: pressSpelling.lowercased().trimmingCharacters(in: .whitespaces)
            ) else {
                throw ProposalStoreError.invalidArguments(
                    prefix + "press must be “single”, “double”, or “long”."
                )
            }
            let service = object["service"]?.stringValue
            let serviceIndex = try optionalInt(object["serviceIndex"], name: prefix + "serviceIndex")
            guard service == nil || serviceIndex == nil else {
                throw ProposalStoreError.invalidArguments(
                    prefix + "pass one service selector — “service” or “serviceIndex”, never both."
                )
            }
            guard let accessoryId = object["accessoryId"]?.stringValue else {
                throw ProposalStoreError.invalidArguments(
                    prefix + "accessoryId is required with press."
                )
            }
            return .programmableSwitch(
                accessoryId: accessoryId, service: service, serviceIndex: serviceIndex, press: press
            )
        }
        guard let accessoryId = object["accessoryId"]?.stringValue else {
            throw ProposalStoreError.invalidArguments(
                prefix + "accessoryId is required (string), or pass presence instead."
            )
        }
        guard let characteristic = object["characteristic"]?.stringValue else {
            throw ProposalStoreError.invalidArguments(prefix + "characteristic is required (string).")
        }
        let value: HomeKitValue?
        if let rawValue = object["value"] {
            switch rawValue {
            case .bool(let bool): value = .bool(bool)
            case .int(let int): value = .int(int)
            case .double(let double): value = .double(double)
            case .string(let string): value = .string(string)
            case .null, .array, .object:
                throw ProposalStoreError.invalidArguments(
                    prefix + "value must be a number, string, or boolean."
                )
            }
        } else {
            value = nil
        }
        // Operator: omitted means == (every pre-W1 event round-trips);
        // an unknown spelling — including a near-miss like "ltt" — is an
        // error, never a fallback to equality.
        let op: TriggerOperator?
        if let spelling = object["operator"]?.stringValue {
            guard let parsed = TriggerOperator(spelling: spelling) else {
                throw ProposalStoreError.invalidArguments(
                    prefix + "unknown operator “\(spelling)” — valid operators: ==, !=, <, <=, >, >= (or eq, ne, lt, le, gt, ge)."
                )
            }
            op = parsed
        } else {
            op = nil
        }
        return .characteristic(accessoryId: accessoryId, characteristic: characteristic, value: value, op: op)
    }

    private static let recurrenceKeys: Set<String> = [
        "year", "month", "weekday", "day", "hour", "minute", "second",
    ]

    private static let isoExample = "2026-11-09T07:30:00Z"

    func actionArray(_ name: String) throws -> [SceneActionSpec] {
        guard let value = raw?[name] else {
            throw ProposalStoreError.invalidArguments("Missing required argument “\(name)”.")
        }
        guard let array = value.arrayValue else {
            throw ProposalStoreError.invalidArguments(
                "Argument “\(name)” must be an array of {accessoryId, service, characteristic, value} objects."
            )
        }
        return try array.enumerated().map { index, element in try action(element, at: index) }
    }

    private func action(_ element: ToolArgument, at index: Int) throws -> SceneActionSpec {
        let prefix = "Action \(index + 1): "
        guard let object = element.objectValue else {
            throw ProposalStoreError.invalidArguments(
                prefix + "must be an object with accessoryId, characteristic, and value."
            )
        }
        guard let accessoryId = object["accessoryId"]?.stringValue else {
            throw ProposalStoreError.invalidArguments(prefix + "accessoryId is required (string).")
        }
        guard let characteristic = object["characteristic"]?.stringValue else {
            throw ProposalStoreError.invalidArguments(prefix + "characteristic is required (string).")
        }
        let service = object["service"]?.stringValue
        let serviceIndex = try optionalInt(
            object["serviceIndex"], name: prefix + "serviceIndex"
        )
        guard service == nil || serviceIndex == nil else {
            throw ProposalStoreError.invalidArguments(
                prefix + "pass one service selector — “service” or “serviceIndex”, never both."
            )
        }
        guard let value = Self.homeKitValue(object["value"]) else {
            throw ProposalStoreError.invalidArguments(prefix + "value must be a number, string, or boolean.")
        }
        return SceneActionSpec(
            accessoryId: accessoryId,
            service: service,
            serviceIndex: serviceIndex,
            characteristic: characteristic,
            value: value
        )
    }

    /// The typed value behind a scalar argument — nil for anything a
    /// characteristic cannot take (null, array, object).
    private static func homeKitValue(_ raw: ToolArgument?) -> HomeKitValue? {
        switch raw {
        case .bool(let bool): .bool(bool)
        case .int(let int): .int(int)
        case .double(let double): .double(double)
        case .string(let string): .string(string)
        case .none, .null, .array, .object: nil
        }
    }
}
