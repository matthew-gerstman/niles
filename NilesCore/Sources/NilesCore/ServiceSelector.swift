import Foundation

/// A service as seen by both the planner and the device resolver. A selector
/// must resolve to exactly one channel. An omitted selector is allowed only
/// when a single service carries the requested characteristic.
public struct ServiceCandidate: Sendable, Equatable {
    public struct Characteristic: Sendable, Equatable {
        /// The HomeKit characteristic type string (a UUID in live data).
        public var type: String
        /// The friendly name when known (e.g. "Brightness").
        public var name: String?

        public init(type: String, name: String?) {
            self.type = type
            self.name = name
        }
    }

    public var id: String
    /// The service's current name — frequently identical across the gangs
    /// of one accessory (the Syracuse dimmer carries twelve services all
    /// named "Hue dimmer switch"), which is exactly why the index spelling
    /// exists.
    public var name: String?
    public var serviceType: String
    /// The service's Label Index characteristic value (1-based), or nil
    /// when the service exposes none — such a service is not
    /// index-addressable.
    public var serviceIndex: Int?
    public var characteristics: [Characteristic]

    public init(
        id: String, name: String?, serviceType: String,
        serviceIndex: Int?, characteristics: [Characteristic]
    ) {
        self.id = id
        self.name = name
        self.serviceType = serviceType
        self.serviceIndex = serviceIndex
        self.characteristics = characteristics
    }

    /// The shared matching rule for a wanted characteristic: type UUID or
    /// friendly name, case-insensitive — the same rule
    /// `DeviceWriteResolver.characteristicMatches` runs.
    public func carries(_ wanted: String) -> Bool {
        characteristics.contains {
            ServiceSelectorRule.matches(type: $0.type, name: $0.name, wanted: wanted)
        }
    }

    /// The shared matching rule for a wanted service spelled as id, name,
    /// or type — the vocabulary the existing `service` argument documents.
    public func matches(_ wanted: String) -> Bool {
        id.caseInsensitiveCompare(wanted) == .orderedSame
            || name.map { $0.caseInsensitiveCompare(wanted) == .orderedSame } == true
            || serviceType.caseInsensitiveCompare(wanted) == .orderedSame
    }

    /// How the candidate reads in errors and warnings — name when it has
    /// one, the type when it does not, always with its index when indexed.
    public var label: String {
        let base = name ?? serviceType
        return serviceIndex.map { "\(base) (service_index \($0))" } ?? base
    }
}

/// The outcome of applying the selector rule to one target.
public enum ServiceSelection: Sendable, Equatable {
    /// One service resolved. Keep the optional payload for source compatibility.
    case resolved(ServiceCandidate, ambiguityCandidates: [ServiceCandidate]?)
    /// A selector was given but several services match it and carry the
    /// characteristic — refuse, listing every candidate. Never a silent
    /// first match: a collapsed gang is the failure W2 exists to prevent.
    case ambiguous([ServiceCandidate])
    /// The selector names a service that does not exist (an index no
    /// service carries, an unknown name/id/type) — the message lists what
    /// is available.
    case missing(String)
    /// The resolved service does not carry the wanted characteristic.
    case unsupported(String)
}

public enum ServiceSelectorRule {
    /// HomeKit localizes "Power State". Agents also use the standard HAP name "On".
    static func matches(type: String, name: String?, wanted: String) -> Bool {
        type.caseInsensitiveCompare(wanted) == .orderedSame ||
        name?.caseInsensitiveCompare(wanted) == .orderedSame ||
        (wanted.caseInsensitiveCompare("On") == .orderedSame &&
         type.caseInsensitiveCompare("00000025-0000-1000-8000-0026BB765291") == .orderedSame)
    }

    /// HomeKit's ServiceLabelIndex characteristic type — where a gang's
    /// 1-based index lives (confirmed on the Syracuse home's Hue dimmer:
    /// twelve identically-named stateless-programmable-switch services
    /// carrying Label Index values 1–4).
    public static let labelIndexType = "000000CB-0000-1000-8000-0026BB765291"

    /// Candidates from the home graph's projection of an accessory's
    /// services — the planner's (and fake's) view at staging.
    public static func candidates(from accessory: HomeGraph.Accessory) -> [ServiceCandidate] {
        accessory.services.map { service in
            ServiceCandidate(
                id: service.id,
                name: service.name,
                serviceType: service.serviceType ?? "unknown",
                serviceIndex: service.serviceIndex,
                characteristics: service.characteristics.map {
                    .init(type: $0.type, name: $0.name)
                }
            )
        }
    }

    /// Candidates from the device view's projection — the executor's view
    /// at resolution time, built fresh from the live manager. Internal:
    /// `DeviceHomeView` is internal to the module, so this overload
    /// cannot be, and no external caller needs it.
    static func candidates(from accessory: DeviceHomeView.Accessory) -> [ServiceCandidate] {
        accessory.services.map { service in
            ServiceCandidate(
                id: service.id,
                name: service.name,
                serviceType: service.serviceType,
                serviceIndex: service.serviceIndex,
                characteristics: service.characteristics.map {
                    .init(type: $0.type, name: $0.name)
                }
            )
        }
    }

    /// Both selector spellings at once is a malformed request — refuse
    /// rather than guess which wins.
    public static func select(
        service: String?, serviceIndex: Int?, characteristic: String,
        in services: [ServiceCandidate]
    ) -> ServiceSelection {
        switch (service, serviceIndex) {
        case (.some, .some):
            return .missing(
                "Pass one service selector, not both — service (id, name, or type) or service_index (1-based ServiceLabelIndex)."
            )
        case (.none, .some(let wanted)):
            let matches = services.filter { $0.serviceIndex == wanted }
            guard !matches.isEmpty else {
                return .missing(Self.indexMiss(wanted, services: services))
            }
            guard matches.count == 1 else {
                // Duplicate label indices on one accessory are a fixture of
                // the accessory's own labeling — refuse rather than pick.
                return .ambiguous(matches)
            }
            let resolved = matches[0]
            guard resolved.carries(characteristic) else {
                return .unsupported(
                    "Service \(resolved.label) does not support \(characteristic)."
                )
            }
            return .resolved(resolved, ambiguityCandidates: nil)
        case (.some(let wanted), .none):
            let matching = services.filter { $0.matches(wanted) }
            guard !matching.isEmpty else {
                return .missing(
                    "No service “\(wanted)” on this accessory. Services: "
                        + Self.labels(services) + "."
                )
            }
            let carrying = matching.filter { $0.carries(characteristic) }
            switch carrying.count {
            case 1:
                return .resolved(carrying[0], ambiguityCandidates: nil)
            case 0:
                return .unsupported(
                    "No service matching “\(wanted)” carries \(characteristic)."
                )
            default:
                return .ambiguous(carrying)
            }
        case (.none, .none):
            let carrying = services.filter { $0.carries(characteristic) }
            switch carrying.count {
            case 0:
                return .unsupported(
                    "No service on this accessory carries \(characteristic)."
                )
            case 1:
                return .resolved(carrying[0], ambiguityCandidates: nil)
            default:
                return .ambiguous(carrying)
            }
        }
    }

    private static func labels(_ services: [ServiceCandidate]) -> String {
        services.map(\.label).joined(separator: ", ")
    }

    private static func indexMiss(_ wanted: Int, services: [ServiceCandidate]) -> String {
        let indices = services.compactMap(\.serviceIndex).sorted()
        guard !indices.isEmpty else {
            return "No service with service_index \(wanted) — none of this accessory's services exposes a Label Index, so none is index-addressable."
        }
        return "No service with service_index \(wanted). Available indices: "
            + indices.map(String.init).joined(separator: ", ") + "."
    }
}

extension HomeGraph.Accessory {
    func selectedService(_ characteristic: String, service: String?, index: Int?) -> ServiceCandidate? {
        let selection = ServiceSelectorRule.select(service: service, serviceIndex: index,
            characteristic: characteristic, in: ServiceSelectorRule.candidates(from: self))
        guard case .resolved(let selected, nil) = selection else { return nil }
        return selected
    }

    /// A physical label index is preferable. For equally named services without
    /// one, use the shortest unique ID prefix shared with the device map.
    func reviewLabel(serviceID: String) -> String {
        guard let service = services.first(where: { $0.id == serviceID }) else { return name }
        if let index = service.serviceIndex, services.filter({ $0.serviceIndex == index }).count == 1 {
            return "\(name) (switch \(index))"
        }
        let peers = services.filter { $0.name.caseInsensitiveCompare(service.name) == .orderedSame }
        let base = service.name.isEmpty || service.name == name ? name : "\(name) · \(service.name)"
        guard peers.count > 1 else { return base }
        var length = 6
        while length < serviceID.count && peers.contains(where: {
            $0.id != serviceID && $0.id.prefix(length) == serviceID.prefix(length)
        }) { length += 1 }
        return "\(base) · \(serviceID.prefix(length))"
    }

    func reviewTarget(_ characteristic: String, service: String?, index: Int?) -> String {
        guard let selected = selectedService(characteristic, service: service, index: index) else { return name }
        let carriers = ServiceSelectorRule.candidates(from: self).filter { $0.carries(characteristic) }
        return carriers.count > 1 || selected.serviceIndex != nil ? reviewLabel(serviceID: selected.id) : name
    }
}
