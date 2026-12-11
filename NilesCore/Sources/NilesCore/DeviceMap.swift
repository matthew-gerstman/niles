import Foundation

/// The LLM-shaped device map (spec art_nM0AhJg8, W5): the whole home as one
/// compact read — accessory → services with `displayAs` categories and
/// channels, room/zone membership, and the user's aliases. What `search`
/// and `get_details` answer piecemeal, this answers in one call, so an
/// agent can steer writes without paging through detail views.
///
/// Compact by construction: no pagination (the spec's "one call"), no
/// ids-only dump — every row carries the names an agent needs to aim a
/// write, and nothing else. Built purely from one graph snapshot; the
/// snapshot's Niles-local alias layer supplies the aliases.
public enum DeviceMapBuilder {

    /// The service-type short codes this map labels with a `displayAs`
    /// category. Grounded in the live Syracuse capture (workbook
    /// "HomeKit Database — Syracuse", services sheet): each entry here is
    /// corroborated by that capture's service names. Unknown codes render
    /// no category — the raw serviceType still travels — never a guess.
    private static let knownServiceCategories: [String: String] = [
        "00000043": "light",        // services named like room lights in the capture
        "00000049": "switch",       // services named "Switch" in the capture
        "00000085": "motion-sensor", // services named "Motion Sensor" in the capture
        "000000D9": "television",   // services named "Live TV", "AirPlay", "LOGICAL HDMI …"
    ]

    /// One row per home, in graph order — `list(.deviceMap)` returns these.
    public static func homes(_ graph: HomeGraph) -> [DeviceMap.Home] {
        graph.homes.map { home in
            let zonesByRoom = Dictionary(
                home.zones.flatMap { zone in zone.roomIds.map { ($0, zone.name) } },
                uniquingKeysWith: { first, _ in first }
            )
            return DeviceMap.Home(
                id: home.id,
                name: home.name,
                homeHubState: home.homeHubState,
                rooms: home.rooms.map { room in
                    DeviceMap.Room(
                        id: room.id,
                        name: room.name,
                        zone: zonesByRoom[room.id],
                        accessories: room.accessories.map { accessory in
                            self.accessory(accessory, aliases: graph.aliases)
                        }
                    )
                }
            )
        }
    }

    private static func accessory(
        _ accessory: HomeGraph.Accessory, aliases: [DeviceAlias]
    ) -> DeviceMap.Accessory {
        let accessoryAliases = aliases
            .filter { $0.accessoryId == accessory.id }
            .sorted { $0.createdAt < $1.createdAt }
        return DeviceMap.Accessory(
            id: accessory.id,
            name: accessory.name,
            displayAs: Self.categoryDescription(accessory.category),
            category: accessory.category,
            reachable: accessory.reachable,
            bridged: accessory.bridged,
            aliases: accessoryAliases.map(\.alias),
            services: accessory.services.map { service in
                DeviceMap.Service(
                    id: service.id,
                    name: service.name,
                    displayAs: Self.serviceCategory(service.serviceType),
                    serviceType: service.serviceType,
                    channels: service.characteristics.map { channel in
                        DeviceMap.Channel(
                            type: channel.type,
                            name: channel.name,
                            value: channel.valueDescription
                        )
                    }
                )
            }
        )
    }

    /// The accessory category string is HomeKit's stable identity — either
    /// the self-describing "com.apple.hap.lightbulb" form or a raw category
    /// UUID (live captures show both); only the self-describing form names
    /// a display category.
    private static func categoryDescription(_ category: String?) -> String? {
        guard let category else { return nil }
        let prefix = "com.apple.hap."
        if category.hasPrefix(prefix) {
            return String(category.dropFirst(prefix.count))
        }
        return nil
    }

    /// The service type's short code ("00000043-…" → "00000043") through the
    /// corroborated category table; unknown codes stay uncategorized.
    private static func serviceCategory(_ serviceType: String?) -> String? {
        guard let serviceType else { return nil }
        let short = String(serviceType.prefix(8))
        return knownServiceCategories[short.uppercased()]
    }
}

public enum DeviceMap: Sendable, Equatable {
    public struct Home: Codable, Sendable, Equatable {
        public let id: String
        public let name: String
        public let homeHubState: String?
        public let rooms: [Room]

        public init(id: String, name: String, homeHubState: String?, rooms: [Room]) {
            self.id = id
            self.name = name
            self.homeHubState = homeHubState
            self.rooms = rooms
        }
    }

    public struct Room: Codable, Sendable, Equatable {
        public let id: String
        public let name: String
        /// The zone grouping this room, when it belongs to one — a room is
        /// in at most one zone.
        public let zone: String?
        public let accessories: [Accessory]

        public init(id: String, name: String, zone: String?, accessories: [Accessory]) {
            self.id = id
            self.name = name
            self.zone = zone
            self.accessories = accessories
        }
    }

    public struct Accessory: Codable, Sendable, Equatable {
        public let id: String
        public let name: String
        /// The semantic category when the graph's category string names one
        /// ("lightbulb"); nil when the category is an opaque id.
        public let displayAs: String?
        /// HomeKit's raw category string — the stable identity behind
        /// `displayAs`.
        public let category: String?
        public let reachable: Bool
        public let bridged: Bool
        /// The user's aliases for this accessory (W5 staged writes), most
        /// recent last.
        public let aliases: [String]
        public let services: [Service]

        public init(
            id: String, name: String, displayAs: String?, category: String?,
            reachable: Bool, bridged: Bool, aliases: [String], services: [Service]
        ) {
            self.id = id
            self.name = name
            self.displayAs = displayAs
            self.category = category
            self.reachable = reachable
            self.bridged = bridged
            self.aliases = aliases
            self.services = services
        }
    }

    public struct Service: Codable, Sendable, Equatable {
        public let id: String
        public let name: String
        /// Semantic category for a known service type ("light", "switch");
        /// nil when the code is not in the corroborated table.
        public let displayAs: String?
        /// HomeKit service type UUID — the stable identity behind displayAs.
        public let serviceType: String?
        /// The characteristics this service supports, with current values —
        /// the "channels" an agent writes through.
        public let channels: [Channel]

        public init(
            id: String, name: String, displayAs: String?, serviceType: String?, channels: [Channel]
        ) {
            self.id = id
            self.name = name
            self.displayAs = displayAs
            self.serviceType = serviceType
            self.channels = channels
        }
    }

    public struct Channel: Codable, Sendable, Equatable {
        /// The characteristic type — what a write names.
        public let type: String
        public let name: String?
        /// Current value as the read side renders it; nil = unknown, never
        /// a literal "nil".
        public let value: String?

        public init(type: String, name: String?, value: String?) {
            self.type = type
            self.name = name
            self.value = value
        }
    }
}
