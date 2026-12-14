import Foundation

/// An arrival or departure is an event. The older atHome/away forms
/// describe occupancy and continue to decode separately.
public struct PresenceChange: Codable, Hashable, Sendable {
    public enum Transition: String, Codable, Sendable { case everyEntry, everyExit, firstEntry, lastExit }
    public enum Users: String, Codable, Sendable { case homeUsers, currentUser }
    public let transition: Transition
    public let users: Users

    var arrives: Bool { transition == .everyEntry || transition == .firstEntry }
    var description: String {
        switch transition {
        case .everyEntry: users == .currentUser ? "when you arrive home" : "when anyone arrives home"
        case .everyExit: users == .currentUser ? "when you leave home" : "when anyone leaves home"
        case .firstEntry: "when the first person arrives home"
        case .lastExit: "when the last person leaves home"
        }
    }

    var key: CanonicalTriggerEvent {
        .init(isPresence: true, atHome: arrives, accessoryId: nil, characteristicType: transition.rawValue,
              valueDescription: users.rawValue)
    }
}

extension HomeGraph.EventRef {
    var presenceChange: PresenceChange? {
        guard type == "presence", let transition = PresenceChange.Transition(rawValue: valueDescription ?? ""),
              let users = PresenceChange.Users(rawValue: presenceUsers ?? "homeUsers") else { return nil }
        return .init(transition: transition, users: users)
    }
}
