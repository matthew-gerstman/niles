import Foundation

/// In-memory `HomeKitService` for unit tests and SwiftUI previews.
///
/// Tests must never touch `HMHomeManager` — the fake is the only home data
/// source they see. Seed it with a `HomeGraph`; when a test needs the world
/// to change mid-test, swap the graph with `setGraph(_:)`.
///
/// As `HomeKitWriting`, the fake also executes the proposal pipeline's
/// operation vocabulary against its graph with HomeKit's observable
/// semantics: deleted rooms hand their accessories to a "Default Room",
/// duplicate names are rejected, and created objects get generated ids.
public actor FakeHomeKitService: HomeKitWriting {
    public private(set) var graph: HomeGraph

    /// The executor's webhook configurations — device-local state the fake
    /// mirrors, so staging tests read back through the same protocol the
    /// device executor uses.
    private var webhookConfigs: [WebhookConfiguration] = []

    /// Test seam: the next `count` perform calls throw `error` instead
    /// of executing — deterministic partial-failure fixtures for the bulk
    /// paths (Approve All stops at the failing proposal; earlier steps stay
    /// applied). Never set by production code.
    private var pendingFailure: (remaining: Int, error: HomeKitWriteError)?

    public func failNextPerforms(_ count: Int, with error: HomeKitWriteError) {
        pendingFailure = (remaining: count, error: error)
    }

    public init(graph: HomeGraph = HomeGraph()) {
        self.graph = graph
    }

    public func snapshot() async throws -> HomeGraph {
        graph
    }

    public func webhookConfigurations() async -> [WebhookConfiguration] {
        webhookConfigs
    }

    public func setGraph(_ newGraph: HomeGraph) {
        graph = newGraph
    }

    // MARK: - HomeKitWriting

    public func perform(_ operation: HomeKitOperation) async throws -> String? {
        if let failure = pendingFailure, failure.remaining > 0 {
            pendingFailure?.remaining -= 1
            throw failure.error
        }
        switch operation {
        case .addRoom(let homeId, let name):
            let h = try indexOfHome(id: homeId)
            guard !graph.homes[h].rooms.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw HomeKitWriteError.duplicateName("Home already has a room named “\(name)”.")
            }
            let id = nextId(prefix: "room", existing: graph.homes[h].rooms.map(\.id))
            graph.homes[h].rooms.append(HomeGraph.Room(id: id, name: name))
            return id

        case .renameRoom(_, let roomId, let to):
            let (h, r) = try indexOfRoom(id: roomId)
            graph.homes[h].rooms[r].name = to
            return nil

        case .removeRoom(_, let roomId):
            let (h, r) = try indexOfRoom(id: roomId)
            // HomeKit's observable behavior: the deleted room's accessories
            // are reassigned to the default room.
            let displaced = graph.homes[h].rooms[r].accessories
            graph.homes[h].rooms.remove(at: r)
            guard !displaced.isEmpty else { return nil }
            if let d = graph.homes[h].rooms.firstIndex(where: { $0.name == "Default Room" }) {
                graph.homes[h].rooms[d].accessories.append(contentsOf: displaced)
            } else {
                let id = nextId(prefix: "room", existing: graph.homes[h].rooms.map(\.id))
                graph.homes[h].rooms.append(HomeGraph.Room(id: id, name: "Default Room", accessories: displaced))
            }
            return nil

        case .setZoneRooms(_, let zoneId, let addRoomIds, let removeRoomIds):
            let (h, z) = try indexOfZone(id: zoneId)
            for roomId in removeRoomIds {
                guard let index = graph.homes[h].zones[z].roomIds.firstIndex(of: roomId) else {
                    throw HomeKitWriteError.objectMissing("Zone “\(graph.homes[h].zones[z].name)” does not contain room \(roomId).")
                }
                graph.homes[h].zones[z].roomIds.remove(at: index)
            }
            for roomId in addRoomIds {
                guard room(id: roomId, inGraph: graph) != nil else {
                    throw HomeKitWriteError.objectMissing("No room \(roomId) to add to zone “\(graph.homes[h].zones[z].name)”.")
                }
                guard !graph.homes[h].zones[z].roomIds.contains(roomId) else { continue }
                graph.homes[h].zones[z].roomIds.append(roomId)
            }
            return nil

        case .createZone(let homeId, let name):
            let h = try indexOfHome(id: homeId)
            guard !graph.homes[h].zones.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw HomeKitWriteError.duplicateName("Home already has a zone named “\(name)”.")
            }
            let id = nextId(prefix: "zone", existing: graph.homes[h].zones.map(\.id))
            graph.homes[h].zones.append(HomeGraph.Zone(id: id, name: name))
            return id

        case .renameZone(_, let zoneId, let to):
            let (h, z) = try indexOfZone(id: zoneId)
            // Zone names are unique within a home; the new name cannot
            // collide with another zone — this one included.
            if graph.homes[h].zones.contains(where: { $0.id != zoneId && $0.name.caseInsensitiveCompare(to) == .orderedSame }) {
                throw HomeKitWriteError.duplicateName("Home already has a zone named “\(to)”.")
            }
            graph.homes[h].zones[z].name = to
            return nil

        case .removeZone(_, let zoneId):
            let (h, z) = try indexOfZone(id: zoneId)
            // HomeKit's observable behavior: rooms survive untouched — a
            // zone is only a grouping over them.
            graph.homes[h].zones.remove(at: z)
            return nil

        case .addActionSet(_, let name, let actions):
            let h = try indexOfHome(havingSceneNamed: name)
            let id = nextId(prefix: "scene", existing: graph.homes[h].scenes.map(\.id))
            let rendered = actions.map { action(from: $0) }
            graph.homes[h].scenes.append(HomeGraph.Scene(id: id, name: name, type: "AppleScene", actions: rendered))
            return id

        case .setSceneActions(_, let sceneId, let add, let remove):
            let (h, s) = try indexOfScene(id: sceneId)
            // Both directions key through the same canonical identity staging
            // computed, so the fake removes exactly the rows the plan meant.
            let home = graph.homes[h]
            graph.homes[h].scenes[s].actions.removeAll { action in
                remove.contains(SceneActionKey(action: action, resolvingIn: home))
            }
            let current = graph.homes[h].scenes[s].actions.map {
                SceneActionKey(action: $0, resolvingIn: home)
            }
            for spec in add where !current.contains(SceneActionKey(spec: spec, resolvingIn: home)) {
                graph.homes[h].scenes[s].actions.append(action(from: spec))
            }
            return nil

        case .renameActionSet(_, let sceneId, let to):
            let (h, s) = try indexOfScene(id: sceneId)
            // Duplicate scene names are rejected the way HomeKit's are,
            // across all homes — the renamed scene cannot collide with another.
            if graph.homes.contains(where: {
                $0.scenes.contains { $0.id != sceneId && $0.name.caseInsensitiveCompare(to) == .orderedSame }
            }) {
                throw HomeKitWriteError.duplicateName("Home already has a scene named “\(to)”.")
            }
            graph.homes[h].scenes[s].name = to
            return nil

        case .removeActionSet(_, let sceneId):
            let (h, s) = try indexOfScene(id: sceneId)
            graph.homes[h].scenes.remove(at: s)
            // HomeKit detaches a removed action set from every trigger;
            // the fake mirrors that observable behavior.
            for t in graph.homes[h].triggers.indices {
                graph.homes[h].triggers[t].linkedSceneIds.removeAll { $0 == sceneId }
            }
            return nil

        case .executeActionSet(_, let sceneId):
            let (h, s) = try indexOfScene(id: sceneId)
            guard !graph.homes[h].scenes[s].actions.isEmpty else {
                throw HomeKitWriteError.invalidOperation(
                    "Scene “\(graph.homes[h].scenes[s].name)” has no actions — HomeKit refuses to execute an empty scene."
                )
            }
            // HomeKit stamps lastExecutionDate when a scene runs; the fake
            // mirrors that observable effect so read-back can see the run.
            graph.homes[h].scenes[s].lastExecutionDate = Date()
            return nil

        case .addServiceGroup(_, let name, let serviceIds):
            let h = try indexOfHome(havingServiceGroupNamed: name)
            let id = nextId(prefix: "group", existing: graph.homes[h].serviceGroups.map(\.id))
            var group = HomeGraph.ServiceGroup(id: id, name: name)
            for serviceId in serviceIds {
                guard let ref = knownService(id: serviceId) else {
                    throw HomeKitWriteError.objectMissing("No service \(serviceId) to add to service group \(id).")
                }
                group.services.append(ref)
            }
            graph.homes[h].serviceGroups.append(group)
            return id

        case .setServiceGroupMembers(_, let groupId, let addServiceIds, let removeServiceIds):
            let (h, g) = try indexOfServiceGroup(id: groupId)
            for serviceId in removeServiceIds {
                guard let index = graph.homes[h].serviceGroups[g].services.firstIndex(where: { $0.id == serviceId }) else {
                    throw HomeKitWriteError.objectMissing(
                        "Group “\(graph.homes[h].serviceGroups[g].name)” does not contain service \(serviceId)."
                    )
                }
                graph.homes[h].serviceGroups[g].services.remove(at: index)
            }
            for serviceId in addServiceIds {
                guard let ref = knownService(id: serviceId) else {
                    throw HomeKitWriteError.invalidOperation("No service \(serviceId) in any group of this home.")
                }
                guard !graph.homes[h].serviceGroups[g].services.contains(where: { $0.id == serviceId }) else { continue }
                graph.homes[h].serviceGroups[g].services.append(ref)
            }
            return nil

        case .renameServiceGroup(_, let groupId, let to):
            let (h, g) = try indexOfServiceGroup(id: groupId)
            // Group names are unique within a home; the new name cannot
            // collide with another group — this one included.
            if graph.homes[h].serviceGroups.contains(where: { $0.id != groupId && $0.name.caseInsensitiveCompare(to) == .orderedSame }) {
                throw HomeKitWriteError.duplicateName("Home already has a service group named “\(to)”.")
            }
            graph.homes[h].serviceGroups[g].name = to
            return nil

        case .removeServiceGroup(_, let groupId):
            let (h, g) = try indexOfServiceGroup(id: groupId)
            graph.homes[h].serviceGroups.remove(at: g)
            return nil

        case .addTimerTrigger(let homeId, let name, let fireDate, let recurrence, let sceneId):
            let h = try indexOfHome(id: homeId)
            let id = nextId(prefix: "trigger", existing: graph.homes[h].triggers.map(\.id))
            // Locked rule: triggers are born disabled, whatever the plan said.
            graph.homes[h].triggers.append(
                HomeGraph.Trigger(
                    id: id, name: name, isEnabled: false,
                    linkedSceneIds: sceneId.map { [$0] } ?? [],
                    detail: .timer(fireDate: fireDate, recurrence: recurrence)
                )
            )
            return id

        case .addEventTrigger(let homeId, let name, let events, let endEvents, let executeOnce, let sceneId):
            // The graph now carries the full write-path coverage: end
            // events and execute-once round-trip so reads show what writes
            // staged (the trigger round-trip fixture test enforces this).
            let h = try indexOfHome(id: homeId)
            let id = nextId(prefix: "trigger", existing: graph.homes[h].triggers.map(\.id))
            graph.homes[h].triggers.append(
                HomeGraph.Trigger(
                    id: id, name: name, isEnabled: false,
                    linkedSceneIds: sceneId.map { [$0] } ?? [],
                    detail: .event(HomeGraph.Trigger.Detail.EventDetail.reading(
                        events: events.map(eventRef(from:)),
                        endEvents: endEvents.isEmpty ? nil : endEvents.map(eventRef(from:)),
                        executeOnce: executeOnce,
                        predicate: Self.predicateDescription(events)
                    ))
                )
            )
            return id

        case .updateEventTrigger(_, let triggerId, let events, let endEvents, _, let executeOnce, let sceneId):
            let (h, t) = try indexOfTrigger(id: triggerId)
            guard case .event(let current) = graph.homes[h].triggers[t].detail else {
                throw HomeKitWriteError.invalidOperation(
                    "Trigger \(graph.homes[h].triggers[t].name) is not an event trigger; it has no events to edit."
                )
            }
            if let sceneId {
                _ = try indexOfScene(id: sceneId)
            }
            // Declarative replacement, mirroring the device executor: events
            // swap wholesale and the predicate follows them. Optional end
            // events and execute-once keep their prior value when absent
            // (nil), exactly like the device executor's update calls. The
            // create/arm firewall: isEnabled is never touched here.
            let nextEndEvents: [HomeGraph.EventRef]?
            if let endEvents {
                nextEndEvents = endEvents.isEmpty ? nil : endEvents.map(eventRef(from:))
            } else {
                nextEndEvents = current.endEvents
            }
            graph.homes[h].triggers[t].detail = .event(HomeGraph.Trigger.Detail.EventDetail.reading(
                events: events.map(eventRef(from:)),
                endEvents: nextEndEvents,
                executeOnce: executeOnce ?? current.executeOnce,
                predicate: Self.predicateDescription(events)
            ))
            if let sceneId {
                graph.homes[h].triggers[t].linkedSceneIds = [sceneId]
            }
            return nil

        case .setTriggerEnabled(_, let triggerId, let enabled):
            let (h, t) = try indexOfTrigger(id: triggerId)
            // Device law mirrored: HomeKit refuses to enable a trigger with
            // no registered action sets (HMError "No registered action sets
            // for trigger") — an automation that runs nothing cannot arm.
            // Disabling is always allowed.
            if enabled, graph.homes[h].triggers[t].linkedSceneIds.isEmpty {
                throw HomeKitWriteError.invalidOperation(
                    "Trigger “\(graph.homes[h].triggers[t].name)” has no action sets — HomeKit cannot enable an automation that runs nothing."
                )
            }
            graph.homes[h].triggers[t].isEnabled = enabled
            return nil

        case .updateTimerTrigger(_, let triggerId, let fireDate, let recurrence):
            let (h, t) = try indexOfTrigger(id: triggerId)
            guard case .timer = graph.homes[h].triggers[t].detail else {
                throw HomeKitWriteError.invalidOperation(
                    "Trigger “\(graph.homes[h].triggers[t].name)” is not a timer trigger; it has no fire date."
                )
            }
            graph.homes[h].triggers[t].detail = .timer(fireDate: fireDate, recurrence: recurrence)
            return nil

        case .removeTrigger(_, let triggerId):
            let (h, t) = try indexOfTrigger(id: triggerId)
            graph.homes[h].triggers.remove(at: t)
            return nil

        case .renameAccessory(_, let accessoryId, let to):
            let (h, r, a) = try indexOfAccessory(id: accessoryId)
            graph.homes[h].rooms[r].accessories[a].name = to
            return nil

        case .identifyAccessory(_, let accessoryId):
            let (h, r, a) = try indexOfAccessory(id: accessoryId)
            // Mirror the live adapter: an accessory without an Identify
            // characteristic cannot be identified (HMError).
            if graph.homes[h].rooms[r].accessories[a].supportsIdentify == false {
                throw HomeKitWriteError.invalidOperation(
                    "Accessory “\(graph.homes[h].rooms[r].accessories[a].name)” does not support identify."
                )
            }
            // Identify flashes or beeps the physical device — nothing in the
            // graph changes; the evidence read-back confirms presence.
            return nil

        case .assignAccessoryToRoom(_, let accessoryId, let roomId):
            let (h, r, a) = try indexOfAccessory(id: accessoryId)
            guard graph.homes[h].rooms.contains(where: { $0.id == roomId }), roomId != graph.homes[h].rooms[r].id else {
                throw HomeKitWriteError.objectMissing("No room \(roomId).")
            }
            let accessory = graph.homes[h].rooms[r].accessories.remove(at: a)
            let target = graph.homes[h].rooms.firstIndex(where: { $0.id == roomId })!
            graph.homes[h].rooms[target].accessories.append(accessory)
            return nil

        case .unblockAccessory(_, let accessoryId):
            // Blocked state is not modeled in the graph; existence is the
            // only observable check, matching the resolver.
            _ = try indexOfAccessory(id: accessoryId)
            return nil

        case .renameService(_, let target, let to):
            let (h, r, a) = try indexOfAccessory(id: target.accessoryId)
            let services = graph.homes[h].rooms[r].accessories[a].services
            guard let s = services.firstIndex(where: { $0.id == target.service }) else {
                throw HomeKitWriteError.objectMissing(
                    "No service \(target.service) on “\(graph.homes[h].rooms[r].accessories[a].name)”."
                )
            }
            // The device resolver's name check runs at resolution; the fake
            // re-runs it here so a same-shaped proposal fails identically.
            if let why = DeviceWriteResolver.nameViolation(to) {
                throw HomeKitWriteError.invalidOperation(
                    "Service on “\(graph.homes[h].rooms[r].accessories[a].name)” cannot be renamed to “\(to)”: \(why)."
                )
            }
            graph.homes[h].rooms[r].accessories[a].services[s].name = to
            return nil

        case .removeAccessory(_, let accessoryId):
            let (h, r, a) = try indexOfAccessory(id: accessoryId)
            _ = graph.homes[h].rooms[r].accessories.remove(at: a)
            // HomeKit detaches everything the accessory participated in;
            // the fake mirrors that observable behavior. ServiceRefs carry
            // the accessory id, so detach by attribution like scenes/events.
            for g in graph.homes[h].serviceGroups.indices {
                graph.homes[h].serviceGroups[g].services.removeAll { $0.accessoryId == accessoryId }
            }
            for s in graph.homes[h].scenes.indices {
                graph.homes[h].scenes[s].actions.removeAll { $0.accessoryId == accessoryId }
            }
            for t in graph.homes[h].triggers.indices {
                if case .event(let current) = graph.homes[h].triggers[t].detail {
                    let remaining = current.events.filter { $0.accessoryId != accessoryId }
                    graph.homes[h].triggers[t].detail = .event(HomeGraph.Trigger.Detail.EventDetail(
                        events: remaining,
                        predicate: current.predicate,
                        endEvents: current.endEvents,
                        executeOnce: current.executeOnce,
                        presence: current.presence,
                        readable: current.readable
                    ))
                }
            }
            return nil

        case .writeCharacteristic(_, let spec):
            let (h, r, a, s, c) = try indexOfCharacteristic(
                accessoryId: spec.accessoryId, service: spec.service,
                serviceIndex: spec.serviceIndex, characteristic: spec.characteristic
            )
            let ref = graph.homes[h].rooms[r].accessories[a].services[s].characteristics[c]
            // The same value check the device executor runs at resolution —
            // the fake mirrors HomeKit's rejection of values that do not
            // fit the declared metadata.
            let kind = DeviceHomeView.ValueKind(format: ref.metadata?.format)
            if let why = DeviceWriteResolver.valueViolation(spec.value, kind: kind, metadata: ref.metadata) {
                throw HomeKitWriteError.invalidOperation(
                    "Characteristic \(spec.characteristic) rejects \(spec.value.rendered): \(why)."
                )
            }
            // HomeKit updates the characteristic's stored value on write —
            // the fake mirrors that observable: the next read sees the
            // written value, which the evidence read-back confirms.
            graph.homes[h].rooms[r].accessories[a].services[s].characteristics[c].valueDescription = spec.value.rendered
            return nil

        case .configureWebhook(let configuration):
            // Device-local, not HomeKit: the fake mirrors the executor's
            // upsert so staging tests read configurations back through the
            // same protocol the device uses.
            webhookConfigs.removeAll { $0.id == configuration.id }
            webhookConfigs.append(configuration)
            return nil

        case .removeWebhook(let webhookId):
            webhookConfigs.removeAll { $0.id == webhookId }
            return nil

        case .setAlias(let accessoryId, let serviceId, let alias):
            // Aliases are Niles-local graph metadata, not HomeKit state —
            // the fake mutates its graph's alias layer directly. The target
            // must exist (the planner checks at stage time; execution
            // re-checks against drift). Same target keeps its id.
            guard graph.homes.flatMap(\.rooms).flatMap(\.accessories).contains(where: { $0.id == accessoryId })
            else {
                throw HomeKitWriteError.objectMissing("No accessory \(accessoryId) to alias.")
            }
            if let index = graph.aliases.firstIndex(where: { $0.accessoryId == accessoryId && $0.serviceId == serviceId }) {
                let kept = graph.aliases[index]
                graph.aliases[index] = DeviceAlias(
                    id: kept.id, alias: alias, accessoryId: accessoryId,
                    serviceId: serviceId, createdAt: kept.createdAt
                )
                return kept.id
            }
            let id = nextId(prefix: "alias", existing: graph.aliases.map(\.id))
            graph.aliases.append(
                DeviceAlias(id: id, alias: alias, accessoryId: accessoryId, serviceId: serviceId, createdAt: Date())
            )
            return id

        case .removeAlias(let aliasId):
            guard let index = graph.aliases.firstIndex(where: { $0.id == aliasId }) else {
                throw HomeKitWriteError.objectMissing("No alias \(aliasId) to remove.")
            }
            graph.aliases.remove(at: index)
            return nil
        }
    }

    /// The characteristic a direct write targets, resolved with the shared
    /// name-or-UUID rule (accessory -> service -> characteristic); the
    /// indexes route the graph mutation. The W2 selector narrows first:
    /// a `serviceIndex` spelling pins the service by Label Index before
    /// the characteristic is matched, so an index-only write lands on the
    /// named gang, not whichever service matched first.
    private func indexOfCharacteristic(
        accessoryId: String, service wanted: String?, serviceIndex: Int?, characteristic name: String
    ) throws -> (home: Int, room: Int, accessory: Int, service: Int, characteristic: Int) {
        let (h, r, a) = try indexOfAccessory(id: accessoryId)
        let accessory = graph.homes[h].rooms[r].accessories[a]
        var services = accessory.services.enumerated().filter { _, service in
            guard let wanted else { return true }
            return service.name.caseInsensitiveCompare(wanted) == .orderedSame
                || service.serviceType.map { $0.caseInsensitiveCompare(wanted) == .orderedSame } == true
        }
        if let serviceIndex {
            services = services.filter { _, service in service.serviceIndex == serviceIndex }
            guard !services.isEmpty else {
                throw HomeKitWriteError.objectMissing(
                    "Accessory “\(accessory.name)” has no service with service_index \(serviceIndex)."
                )
            }
        }
        for (s, service) in services {
            for (c, ref) in service.characteristics.enumerated()
            where ref.type.caseInsensitiveCompare(name) == .orderedSame
                || ref.name.map { $0.caseInsensitiveCompare(name) == .orderedSame } == true {
                return (h, r, a, s, c)
            }
        }
        throw HomeKitWriteError.objectMissing(
            "Accessory “\(accessory.name)” has no characteristic \(name)."
        )
    }

    // MARK: - Graph mutation internals

    /// The graph is a value type — mutations always go through
    /// `graph.homes[index]` subscripts, never through struct copies.

    /// Service-ref lookup across the whole home: group members first, then
    /// every accessory's own services.
    private func knownService(id: String) -> HomeGraph.ServiceRef? {
        // Group members carry full ServiceRefs; a service on a standalone
        // accessory is equally valid as a group member, so fall back to the
        // accessory's own services.
        if let ref = graph.homes.flatMap(\.serviceGroups).flatMap(\.services).first(where: { $0.id == id }) {
            return ref
        }
        for accessory in graph.homes.flatMap(\.rooms).flatMap(\.accessories) {
            if let service = accessory.services.first(where: { $0.id == id }) {
                return HomeGraph.ServiceRef(
                    id: service.id, name: service.name, serviceType: service.serviceType,
                    accessoryId: accessory.id, accessoryName: accessory.name
                )
            }
        }
        return nil
    }

    /// Graph projection of a proposed event, mirroring the real adapter's
    /// read shape (HMCharacteristicEvent / HMPresenceEvent /
    /// HMSignificantTimeEvent / HMDurationEvent). The selector
    /// read-back (serviceIndex) resolves the watched gang the same way
    /// the device adapter does.
    private func eventRef(from spec: TriggerEventSpec) -> HomeGraph.EventRef {
        switch spec {
        case .characteristic(let accessoryId, let characteristic, let value, let op):
            let service = graph.homes.flatMap(\.rooms).flatMap(\.accessories)
                .first { $0.id == accessoryId }?.services.first {
                    $0.characteristics.contains {
                        $0.type.caseInsensitiveCompare(characteristic) == .orderedSame
                            || $0.name.map { $0.caseInsensitiveCompare(characteristic) == .orderedSame } == true
                    }
                }
            return HomeGraph.EventRef(
                type: "characteristic",
                characteristicType: characteristic,
                valueDescription: value?.rendered,
                accessoryId: accessoryId,
                op: op.map { $0.rawValue },
                serviceIndex: service?.serviceIndex
            )
        case .presence(let atHome):
            return HomeGraph.EventRef(
                type: "presence",
                characteristicType: nil,
                valueDescription: atHome ? "atHome" : "away"
            )
        case .significantTime(let significantEvent, let offsetMinutes):
            return HomeGraph.EventRef(
                type: "significantTime",
                characteristicType: nil,
                valueDescription: significantEvent.rawValue,
                offsetMinutes: offsetMinutes
            )
        case .duration(let seconds):
            return HomeGraph.EventRef(
                type: "duration",
                characteristicType: nil,
                valueDescription: String(describing: seconds)
            )
        case .programmableSwitch(let accessoryId, let service, let serviceIndex, let press):
            // The W2 read-back for button events: pin the resolved gang
            // (serviceId, serviceIndex) on the row so a restated event
            // re-addresses the same button.
            let accessory = graph.homes.flatMap(\.rooms).flatMap(\.accessories)
                .first { $0.id == accessoryId }
            let services = accessory?.services ?? []
            var resolvedService: HomeGraph.AccessoryService?
            if let serviceIndex {
                resolvedService = services.first { $0.serviceIndex == serviceIndex }
            } else if let service {
                resolvedService = services.first { Self.matches($0, selector: service) }
            } else {
                resolvedService = services.first { Self.carriesSwitchEvent($0) }
            }
            return HomeGraph.EventRef(
                type: TriggerEventSpec.programmableSwitchKind,
                characteristicType: TriggerEventSpec.programmableSwitchEventType,
                valueDescription: TriggerEventSpec.programmableSwitchValue(press),
                accessoryId: accessoryId,
                op: nil,
                offsetMinutes: nil,
                serviceIndex: resolvedService?.serviceIndex
            )
        }
    }

    /// The W2 selector rule on a switch-event service: a selector matches
    /// id, name, or service type case-insensitively; with no selector the
    /// one service carrying `programmable_switch_event` is targeted.
    private static func matches(
        _ service: HomeGraph.AccessoryService, selector: String
    ) -> Bool {
        func isSame(_ candidate: String?) -> Bool {
            guard let candidate else { return false }
            return candidate.caseInsensitiveCompare(selector) == .orderedSame
        }
        return isSame(service.id)
            || isSame(service.name)
            || isSame(service.serviceType)
    }

    private static func carriesSwitchEvent(_ service: HomeGraph.AccessoryService) -> Bool {
        service.characteristics.contains { characteristic in
            characteristic.type.caseInsensitiveCompare(
                TriggerEventSpec.programmableSwitchEventType
            ) == .orderedSame
        }
    }


    /// The predicate the real adapter derives from the events: exact-match
    /// characteristic events run unpredicated (their value rides the
    /// event); explicit non-equal operators contribute comparison clauses,
    /// ANDed — the canonical one-wire-form description
    /// (`TriggerPredicateDescription`); presence events imply
    /// `predicateForEvaluatingTrigger(withPresence:)` (one predicate, never
    /// a compound over the event list). The fake records the
    /// human-readable equivalent, so the structured read's `readable` flag
    /// behaves the same as the device's.
    private static func predicateDescription(_ events: [TriggerEventSpec]) -> String? {
        guard !events.contains(where: \.isPresence) else {
            let atHome = events.contains { event in
                if case .presence(let atHome) = event { return atHome }
                return false
            }
            return "presence == \(atHome ? "atHome" : "notAtHome")"
        }
        return TriggerPredicateDescription.description(for: events)
    }

    private func action(from spec: SceneActionSpec) -> HomeGraph.SceneAction {
        let accessory = graph.homes
            .flatMap(\.rooms)
            .flatMap(\.accessories)
            .first { $0.id == spec.accessoryId }
        // Read-back selector fields: pin the resolved service's id and
        // Label Index into the row, so a scene JSON round-trip can
        // re-address the same gang (W2).
        let resolvedService: HomeGraph.AccessoryService?
        if let index = spec.serviceIndex {
            resolvedService = accessory?.services.first { $0.serviceIndex == index }
        } else if let wanted = spec.service {
            resolvedService = accessory?.services.first {
                $0.id.caseInsensitiveCompare(wanted) == .orderedSame
                    || $0.name.caseInsensitiveCompare(wanted) == .orderedSame
                    || $0.serviceType.map { $0.caseInsensitiveCompare(wanted) == .orderedSame } == true
            }
        } else {
            resolvedService = accessory?.services.first {
                $0.characteristics.contains {
                    $0.type.caseInsensitiveCompare(spec.characteristic) == .orderedSame
                        || $0.name.map { $0.caseInsensitiveCompare(spec.characteristic) == .orderedSame } == true
                }
            }
        }
        return HomeGraph.SceneAction(
            accessoryId: spec.accessoryId,
            accessoryName: accessory?.name,
            service: spec.service,
            serviceId: resolvedService?.id,
            serviceIndex: resolvedService?.serviceIndex,
            characteristic: spec.characteristic,
            characteristicName: nil,
            valueDescription: spec.value.rendered
        )
    }

    private func nextId(prefix: String, existing: [String]) -> String {
        let used = Set(existing)
        var n = 1
        while used.contains("\(prefix)-\(n)") { n += 1 }
        return "\(prefix)-\(n)"
    }

    private func indexOfHome(id: String) throws -> Int {
        guard let index = graph.homes.firstIndex(where: { $0.id == id }) else {
            throw HomeKitWriteError.objectMissing("No home \(id).")
        }
        return index
    }

    /// Scenes are per-home; a create lands in the first home. Duplicate
    /// names are rejected the way HomeKit's are, across all homes.
    private func indexOfHome(havingSceneNamed name: String) throws -> Int {
        if graph.homes.contains(
            where: { $0.scenes.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame } }
        ) {
            throw HomeKitWriteError.duplicateName("Home already has a scene named “\(name)”.")
        }
        guard let index = graph.homes.indices.first else {
            throw HomeKitWriteError.objectMissing("No home exists to hold scene “\(name)”.")
        }
        return index
    }

    private func indexOfHome(havingServiceGroupNamed name: String) throws -> Int {
        if graph.homes.contains(
            where: { $0.serviceGroups.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame } }
        ) {
            throw HomeKitWriteError.duplicateName("Home already has a service group named “\(name)”.")
        }
        guard let index = graph.homes.indices.first else {
            throw HomeKitWriteError.objectMissing("No home exists to hold service group “\(name)”.")
        }
        return index
    }

    private func indexOfRoom(id: String) throws -> (home: Int, room: Int) {
        for h in graph.homes.indices {
            if let r = graph.homes[h].rooms.firstIndex(where: { $0.id == id }) {
                return (h, r)
            }
        }
        throw HomeKitWriteError.objectMissing("No room \(id).")
    }

    private func indexOfZone(id: String) throws -> (home: Int, zone: Int) {
        for h in graph.homes.indices {
            if let z = graph.homes[h].zones.firstIndex(where: { $0.id == id }) {
                return (h, z)
            }
        }
        throw HomeKitWriteError.objectMissing("No zone \(id).")
    }

    private func indexOfScene(id: String) throws -> (home: Int, scene: Int) {
        for h in graph.homes.indices {
            if let s = graph.homes[h].scenes.firstIndex(where: { $0.id == id }) {
                return (h, s)
            }
        }
        throw HomeKitWriteError.objectMissing("No scene \(id).")
    }

    private func indexOfServiceGroup(id: String) throws -> (home: Int, group: Int) {
        for h in graph.homes.indices {
            if let g = graph.homes[h].serviceGroups.firstIndex(where: { $0.id == id }) {
                return (h, g)
            }
        }
        throw HomeKitWriteError.objectMissing("No service group \(id).")
    }

    private func indexOfTrigger(id: String) throws -> (home: Int, trigger: Int) {
        for h in graph.homes.indices {
            if let t = graph.homes[h].triggers.firstIndex(where: { $0.id == id }) {
                return (h, t)
            }
        }
        throw HomeKitWriteError.objectMissing("No trigger \(id).")
    }

    private func indexOfAccessory(id: String) throws -> (home: Int, room: Int, accessory: Int) {
        for h in graph.homes.indices {
            for r in graph.homes[h].rooms.indices {
                if let a = graph.homes[h].rooms[r].accessories.firstIndex(where: { $0.id == id }) {
                    return (h, r, a)
                }
            }
        }
        throw HomeKitWriteError.objectMissing("No accessory \(id).")
    }

    private func room(id: String, inGraph graph: HomeGraph) -> HomeGraph.Room? {
        graph.homes.flatMap(\.rooms).first { $0.id == id }
    }
}
