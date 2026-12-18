import Foundation

/// A read-only observation recorded while Niles was open.
public struct HomeEvent: Codable, Sendable, Equatable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// A characteristic's value changed (observed value).
        case characteristicChange = "characteristic-change"
        /// An accessory came off or back onto the network.
        case reachability = "reachability"
        /// A scene executed (HomeKit stamped its last execution date).
        case sceneExecution = "scene-execution"

        public var label: String {
            switch self {
            case .characteristicChange: "characteristic change"
            case .reachability: "reachability"
            case .sceneExecution: "scene execution"
            }
        }
    }

    public let id: String
    public let at: Date
    public let kind: Kind
    public let homeId: String?
    public let accessoryId: String?
    public let accessoryName: String?
    /// The service the characteristic lives on, when the event names one.
    public let serviceName: String?
    public let characteristic: String?
    /// The observed value, rendered the way the read side renders
    /// characteristic values. State only — payloads built from events never
    /// carry credentials.
    public let valueDescription: String?
    /// Kind-specific context: "reachable" / "unreachable", the scene name.
    public let detail: String?

    public init(
        id: String = UUID().uuidString,
        at: Date,
        kind: Kind,
        homeId: String? = nil,
        accessoryId: String? = nil,
        accessoryName: String? = nil,
        serviceName: String? = nil,
        characteristic: String? = nil,
        valueDescription: String? = nil,
        detail: String? = nil
    ) {
        self.id = id
        self.at = at
        self.kind = kind
        self.homeId = homeId
        self.accessoryId = accessoryId
        self.accessoryName = accessoryName
        self.serviceName = serviceName
        self.characteristic = characteristic
        self.valueDescription = valueDescription
        self.detail = detail
    }

    /// A gap marks time without observations.
    public enum Entry: Codable, Sendable, Equatable, Hashable {
        case event(HomeEvent)
        case gap(HomeEventGap)

        public var at: Date {
            switch self {
            case .event(let event): event.at
            case .gap(let gap): gap.from
            }
        }

        public var id: String {
            switch self {
            case .event(let event): event.id
            case .gap(let gap): gap.id
            }
        }

        /// The row's display name, what `ResourceRow.name` renders.
        public var name: String? {
            switch self {
            case .event(let event): event.accessoryName ?? event.detail
            case .gap: HomeEventGap.reason
            }
        }
    }
}

public struct HomeEventGap: Codable, Sendable, Equatable, Hashable {
    public static let reason = "No events recorded while Niles was closed or the Mac was asleep."

    public let from: Date
    public let to: Date

    public init(from: Date, to: Date) {
        self.from = from
        self.to = to
    }

    public var id: String { "gap-\(from.timeIntervalSince1970)-\(to.timeIntervalSince1970)" }
}
