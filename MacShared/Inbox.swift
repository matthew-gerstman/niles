import Foundation

/// Only Foundation objects cross the native AppKit ↔ Catalyst boundary.
struct Inbox: Codable, Equatable {
    var version = 1
    var home = ""
    var access = "loading"
    var notifications = false
    var problem: String?
    var requests: [Request] = []
    var busyID: String?
    var busyAction: InboxAction.Kind?
    var completedMoves = 0
    var bulkIndex = 0
    var bulkCount = 0
    var result: String?
    var focusID: String?
    var prompt = ""
    var pending: [Request] { requests.filter { $0.pending } }

    func reviewable(undos: Bool) -> [Request] {
        pending.reversed().filter { $0.isUndo == undos && !$0.individualOnly && $0.note == nil }
    }

    struct Request: Codable, Equatable, Identifiable {
        let id: String
        let title: String
        let client: String
        var symbol = "house.fill"
        var activityTitle = ""
        var workingTitle = "Applying changes…"
        var rename: Rename?
        var route: String?
        var moveCount = 0
        var tracksMoves = false
        var remaining = 0
        var needsAttention = false
        var isUndo = false
        var individualOnly = false
        var date: Date
        let expiry: Date
        let status: String
        let pending: Bool
        let destructive: Bool
        let action: String
        let groups: [Group]
        let note: String?
        let canUndo: Bool
        let canResume: Bool
        let unconfirmed: Bool
    }

    struct Rename: Codable, Equatable {
        let before: String
        let after: String
    }

    struct Group: Codable, Equatable {
        let title: String
        let lines: [String]
    }
}

struct InboxAction: Codable {
    enum Kind: String, Codable {
        case approve, approveAll, decline, undo, resume, check, notifications, retry, quit, sleep, wake
    }
    let kind: Kind
    let id: String?
    var ids: [String]? = nil
}
