import Foundation
import HomeKit

enum LocalTools {
    // Keep internal planner verbs out of discovery, dispatch and previews.
    static let readNames: Set<String> = ["search", "get_details", "get_events", "get_device_map"]
    static let writeNames: Set<String> = [
        "rename", "delete", "create", "update", "stage_batch", "set_trigger_state",
        "set_display_as", "rename_service", "assign_accessory_to_room", "migrate_actions"
    ]

    static let definitions: [Tool] = [
        Tool(name: "cancel_proposal", description: "Withdraw a pending request by proposalId. Returns denied with a cancellationReason. Never applies or reverses changes.",
             inputSchema: .object([
                "type": .string("object"),
                "properties": .object(["proposalId": .object(["type": .string("string")])]),
                "required": .array([.string("proposalId")])
             ]), annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: true)),
        Tool(name: "status", description: "Check local Apple Home access without polling accessories.",
             inputSchema: .object(["type": .string("object"), "properties": .object([:])]),
             annotations: .init(readOnlyHint: true)),
        Tool(name: "export_configuration", description: "Export the Apple Home configuration visible to Niles for local recovery. Includes private names and IDs. No credentials, live sensor readings or event history.",
             inputSchema: .object(["type": .string("object"), "properties": .object([:])]),
             annotations: .init(readOnlyHint: true)),
        Tool(name: "get_lock_state", description: "Read the current state of one lock. Requires exact home, accessory and service IDs. A failed read never returns cached state.",
             inputSchema: .object([
                "type": .string("object"),
                "properties": .object(["homeId": .object(["type": .string("string")]),
                    "accessoryId": .object(["type": .string("string")]),
                    "serviceId": .object(["type": .string("string")])]),
                "required": .array(["homeId","accessoryId","serviceId"].map(ToolArgument.string))
             ]), annotations: .init(readOnlyHint: true)),
        Tool(name: "preview", description: "Validate one proposed tool call and show the effects without submitting it for review.",
             inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "tool": .object(["type": .string("string")]),
                    "arguments": .object(["type": .string("object")])
                ]),
                "required": .array([.string("tool"), .string("arguments")])
             ]), annotations: .init(readOnlyHint: true))
    ]

    static func error(_ message: String) -> ToolResult {
        .failure(message)
    }

    static func call(_ name: String, _ args: [String: ToolArgument]?, store: ProposalStore) async -> ToolResult? {
        if args?["kind"]?.stringValue?.lowercased() == "webhook" {
            return error("Webhook delivery is unavailable on Mac.")
        }
        do {
            let result: ToolArgument
            switch name {
            case "cancel_proposal":
                guard let id = args?["proposalId"]?.stringValue, !id.isEmpty else {
                    return error("Provide the ID of a pending request.")
                }
                do {
                    let request = try await store.cancel(id: id)
                    result = .object(["id": .string(request.id), "state": .string(request.state.rawValue),
                                      "cancellationReason": .string(request.cancellationReason ?? "Canceled")])
                } catch {
                    return self.error("Only pending requests can be canceled. Check the request ID and status.")
                }
            case "status":
                let service = store.homeKit as? HomeManagerHomeKitService
                let state = await service?.availability() ?? "ready"
                result = .object([
                    "access": .string(state),
                    "pid": .int(Int(ProcessInfo.processInfo.processIdentifier)),
                    "fixture": .bool(store.homeKit is FakeHomeKitService),
                    "reviewRequired": .bool(true),
                    "configurationOnly": .bool(true),
                    "batchLimit": .int(ProposalStore.batchLimit)
                ])
            case "export_configuration":
                let configuration = try await store.homeKit.configuration()
                guard !configuration.homes.isEmpty else { return error("No home available to export.") }
                result = .object(["format": .int(1), "capturedAt": .string(Date().ISO8601Format()),
                                  "configuration": try ToolArgument.encoding(configuration)])
            case "get_lock_state":
                guard let homeID = args?["homeId"]?.stringValue,
                      let accessoryID = args?["accessoryId"]?.stringValue,
                      let serviceID = args?["serviceId"]?.stringValue else {
                    return error("Pass homeId, accessoryId and serviceId from get_device_map.")
                }
                let graph = try await store.homeKit.snapshot(accessoryIDs: [accessoryID])
                guard let home = graph.homes.first(where: { $0.id == homeID }),
                      let device = home.rooms.flatMap(\.accessories).first(where: { $0.id == accessoryID }),
                      let service = device.services.first(where: { $0.id == serviceID }),
                      let ref = service.characteristics.first(where: { $0.type == HMCharacteristicTypeCurrentLockMechanismState }) else {
                    return error("No lock state on that service in this home.")
                }
                guard let raw = ref.valueDescription, let state = ["0":"unsecured", "1":"secured", "2":"jammed", "3":"unknown"][raw] else {
                    return error("A fresh lock state was unavailable. Check the lock directly.")
                }
                result = .object(["homeId": .string(homeID), "accessoryId": .string(accessoryID),
                                  "serviceId": .string(serviceID), "state": .string(state),
                                  "readAt": .string(Date().ISO8601Format())])
            case "preview":
                guard let tool = args?["tool"]?.stringValue,
                      let arguments = args?["arguments"]?.objectValue,
                      writeNames.contains(tool),
                      arguments["kind"]?.stringValue?.lowercased() != "webhook" else {
                    return error("Provide a supported write tool and an arguments object.")
                }
                // An isolated store uses the real planner but owns no persistence or credentials.
                let draft = ProposalStore(homeKit: store.homeKit, configurationOnly: true)
                let registry = WriteToolRegistry(store: draft)
                let response = await registry.call(name: tool, arguments: arguments)
                guard response.isError != true,
                      let proposal = await draft.allProposals().first else { return response }
                result = .object([
                    "preview": .bool(true), "title": .string(proposal.title),
                    "summary": .string(proposal.summary), "card": try ToolArgument.encoding(proposal.card),
                    "destructive": .bool(proposal.isDestructive)
                ])
            default:
                return nil
            }
            return .success(try JSONEncoder().encode(CommandValue(wrappedValue: result)))
        } catch {
            return self.error(error.localizedDescription)
        }
    }
}
