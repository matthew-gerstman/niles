import Foundation

/// A compact inventory of rooms, accessories, services and channels for local agents.
public enum DeviceMapBuilder {

    /// The service-type short codes this map labels with a `displayAs`
    /// category. Grounded in the live Syracuse capture (workbook
    /// "HomeKit Database — Syracuse", services sheet): each entry here is
    /// corroborated by that capture's service names. Unknown codes render
    /// no category — the raw serviceType still travels — never a guess.
    private static let knownServiceCategories: [String: String] = [
        "00000040": "fan",
        "00000047": "outlet",
        "00000043": "light",        // services named like room lights in the capture
        "00000049": "switch",       // services named "Switch" in the capture
        "00000085": "motion-sensor", // services named "Motion Sensor" in the capture
        "000000D9": "television",   // services named "Live TV", "AirPlay", "LOGICAL HDMI …"
    ]

    /// One row per home, in graph order — `list(.deviceMap)` returns these.
    public static func homes(_ graph: HomeGraph) -> [DeviceMap.Home] {
        graph.homes.map { home in
            let zonesByRoom = home.zonesByRoom
            return DeviceMap.Home(
                id: home.id,
                name: home.name,
                homeHubState: home.homeHubState,
                rooms: home.rooms.map { room in
                    DeviceMap.Room(
                        id: room.id,
                        name: room.name,
                        zones: zonesByRoom[room.id] ?? [],
                        accessories: room.accessories.map(Self.accessory)
                    )
                }
            )
        }
    }

    private static func accessory(_ accessory: HomeGraph.Accessory) -> DeviceMap.Accessory {
        DeviceMap.Accessory(
            id: accessory.id,
            name: accessory.name,
            displayAs: Self.categoryDescription(accessory.category),
            category: accessory.category,
            reachable: accessory.reachable,
            bridged: accessory.bridged,
            services: accessory.services.map { service in
                DeviceMap.Service(
                    id: service.id,
                    name: service.name, reviewLabel: accessory.reviewLabel(serviceID: service.id),
                    displayAs: Self.serviceCategory(service.associatedServiceType ?? service.serviceType),
                    serviceType: service.serviceType,
                    serviceIndex: service.serviceIndex, associatedServiceType: service.associatedServiceType,
                    channels: service.characteristics.map { channel in
                        DeviceMap.Channel(
                            id: channel.id, type: channel.type,
                            name: channel.name,
                            value: channel.valueDescription, writable: channel.writable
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
        public let zones: [HomeGraph.ZoneReference]
        /// Older clients read this field only when a single zone is unambiguous.
        public let zone: String?
        public let accessories: [Accessory]

        public init(id: String, name: String, zones: [HomeGraph.ZoneReference], accessories: [Accessory]) {
            self.id = id
            self.name = name
            self.zones = zones
            self.zone = zones.count == 1 ? zones[0].name : nil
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
        public let services: [Service]

        public init(
            id: String, name: String, displayAs: String?, category: String?,
            reachable: Bool, bridged: Bool, services: [Service]
        ) {
            self.id = id
            self.name = name
            self.displayAs = displayAs
            self.category = category
            self.reachable = reachable
            self.bridged = bridged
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
        public let reviewLabel: String?
        public let serviceIndex: Int?
        public let associatedServiceType: String?
        public let channels: [Channel]

        public init(
            id: String, name: String, reviewLabel: String? = nil, displayAs: String?, serviceType: String?, serviceIndex: Int? = nil,
            associatedServiceType: String? = nil, channels: [Channel]
        ) {
            self.id = id
            self.name = name
            self.displayAs = displayAs
            self.serviceType = serviceType
            self.reviewLabel = reviewLabel
            self.serviceIndex = serviceIndex
            self.associatedServiceType = associatedServiceType
            self.channels = channels
        }
    }

    public struct Channel: Codable, Sendable, Equatable {
        /// The characteristic type — what a write names.
        public let id: String?
        public let type: String
        public let name: String?
        /// Current value as the read side renders it; nil = unknown, never
        /// a literal "nil".
        public let value: String?
        public let writable: Bool?

        public init(id: String? = nil, type: String, name: String?, value: String?, writable: Bool? = nil) {
            self.id = id
            self.type = type
            self.name = name
            self.value = value
            self.writable = writable
        }
    }
}
