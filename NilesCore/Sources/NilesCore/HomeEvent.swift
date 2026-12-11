import Foundation

/// One thing the house did, observed while Niles was foregrounded: a
/// characteristic changed, an accessory's reachability flipped, or a scene
/// ran. This is home-event history — what the HOUSE did — and is distinct
/// from `ActivityEvent`, which records what happened to PROPOSALS (the
/// spec's W4 gap: Niles could change the home but not tell you what the
/// home did).
///
/// Events are read-only observations. They never stage a proposal, and the
/// only write path that produces one is HomeKit itself (or the graph diff
/// over it).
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

    /// One row of `get_events` output: either a recorded event or an
    /// explicit gap marker where capture was down (the phone was locked or
    /// Niles was closed). The gap is the honest answer to "what happened
    /// while Niles was not running" — the log reads as interrupted, never
    /// as continuous (the spec's open question, resolved per its recorded
    /// recommendation: same honesty rule as the read-back evidence).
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
            case .gap(let gap): HomeEventGap.reason
            }
        }
    }
}

/// An explicit span with no capture behind it. The reason states the
/// mechanism, not an excuse: Niles captures only while it runs foregrounded.
public struct HomeEventGap: Codable, Sendable, Equatable, Hashable {
    public static let reason = "No capture — Niles was closed or in the background (capture is foreground-only)."

    public let from: Date
    public let to: Date

    public init(from: Date, to: Date) {
        self.from = from
        self.to = to
    }

    public var id: String { "gap-\(from.timeIntervalSince1970)-\(to.timeIntervalSince1970)" }
}
