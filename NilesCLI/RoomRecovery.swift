import Foundation

/// Read just the stable IDs needed for room assignments. A backup cannot
/// supply a tool name, a new device, or an arbitrary write payload.
struct RoomRecovery: Decodable {
    let format: Int
    let configuration: Inventory

    struct Inventory: Decodable { let homes: [Home] }
    struct Home: Decodable { let id: String; let rooms: [Room] }
    struct Room: Decodable { let id: String; let name: String; let accessories: [Device] }
    struct Device: Decodable { let id: String; let name: String }

    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    func changes(comparedTo current: Inventory) throws -> [[String: Any]] {
        guard format == 1, !configuration.homes.isEmpty else {
            throw Problem("This is not a supported Niles configuration export.")
        }
        var operations = [[String: Any]]()
        var visited = Set<String>()
        for home in configuration.homes {
            guard let live = current.homes.first(where: { $0.id == home.id }) else {
                throw Problem("A saved home is missing. No changes requested.")
            }
            for room in home.rooms {
                guard live.rooms.contains(where: { $0.id == room.id && $0.name == room.name }) else {
                    throw Problem("A room was removed or renamed. Review it in Apple Home first.")
                }
                for device in room.accessories {
                    let matches = live.rooms.filter { room in room.accessories.contains { $0.id == device.id && $0.name == device.name } }
                    guard visited.insert(device.id).inserted, matches.count == 1, let source = matches.first else {
                        throw Problem("A device was renamed, removed, or appears twice. No changes requested.")
                    }
                    if source.id != room.id {
                        operations.append(["tool": "assign_accessory_to_room",
                            "arguments": ["accessoryId": device.id, "roomId": room.id]])
                    }
                }
            }
        }
        guard operations.count <= 100 else {
            throw Problem("More than 100 devices moved. Review smaller groups individually.")
        }
        return operations
    }
}
