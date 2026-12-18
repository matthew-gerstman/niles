import Foundation

/// The CLI uses these descriptions for "tools" and "schema".
public struct Tool: Encodable, Sendable {
    public let name: String
    public let description: String
    @CommandValue var inputSchema: ToolArgument
    public let annotations: Annotations

    public struct Annotations: Encodable, Sendable {
        let readOnlyHint: Bool
        var destructiveHint: Bool = false
        var idempotentHint: Bool? = nil
    }
}

public enum ToolResult: Sendable {
    case success(Data)
    case failure(String)

    var isError: Bool {
        if case .failure = self { return true }
        return false
    }
}

/// Use plain JSON on the wire. ToolArgument's synthesized enum encoding
/// is part of the on-disk format of previously reviewed batches.
@propertyWrapper
struct CommandValue: Codable, Sendable {
    let wrappedValue: ToolArgument

    init(wrappedValue: ToolArgument) { self.wrappedValue = wrappedValue }

    init(from decoder: Decoder) throws {
        let input = try decoder.singleValueContainer()
        if input.decodeNil() { wrappedValue = .null }
        else if let bool = try? input.decode(Bool.self) { wrappedValue = .bool(bool) }
        else if let int = try? input.decode(Int.self) { wrappedValue = .int(int) }
        else if let double = try? input.decode(Double.self) { wrappedValue = .double(double) }
        else if let string = try? input.decode(String.self) { wrappedValue = .string(string) }
        else if let array = try? input.decode([CommandValue].self) { wrappedValue = .array(array.map(\.wrappedValue)) }
        else { wrappedValue = .object(try input.decode([String: CommandValue].self).mapValues(\.wrappedValue)) }
    }

    func encode(to encoder: Encoder) throws {
        var output = encoder.singleValueContainer()
        switch wrappedValue {
        case .null: try output.encodeNil()
        case .bool(let flag): try output.encode(flag)
        case .int(let int): try output.encode(int)
        case .double(let number): try output.encode(number)
        case .string(let string): try output.encode(string)
        case .array(let array): try output.encode(array.map { CommandValue(wrappedValue: $0) })
        case .object(let object): try output.encode(object.mapValues { CommandValue(wrappedValue: $0) })
        }
    }
}

extension ToolArgument {
    static func encoding(_ value: some Encodable) throws -> ToolArgument {
        try JSONDecoder().decode(CommandValue.self, from: JSONEncoder().encode(value)).wrappedValue
    }
}

/// The same catalog gates discovery and dispatch. There is deliberately no
/// command that can approve a request or perform a HomeKit write.
public struct LocalCommands: Sendable {
    private struct Command: Decodable {
        let name: String
        let arguments: [String: CommandValue]
    }

    private let store: ProposalStore
    private let reads: ReadToolRegistry
    private let writes: WriteToolRegistry
    let tools: [Tool]

    public init(store: ProposalStore) {
        self.store = store
        reads = ReadToolRegistry(service: store.homeKit, eventStore: store.eventStore)
        writes = WriteToolRegistry(store: store)
        tools = reads.tools.filter { LocalTools.readNames.contains($0.name) }
            + writes.tools.filter { LocalTools.writeNames.contains($0.name) || $0.name == "get_proposal" }
            + LocalTools.definitions
    }

    public func handle(_ data: Data) async -> Data {
        do {
            let command = try JSONDecoder().decode(Command.self, from: data)
            if command.name == "tools" {
                return try JSONEncoder().encode(["tools": tools])
            }
            switch await call(command.name, arguments: command.arguments.mapValues(\.wrappedValue)) {
            case .success(let data): return data
            case .failure(let message): return try JSONEncoder().encode(["commandError": message])
            }
        } catch {
            return Data(#"{"commandError":"Invalid command. Run niles help."}"#.utf8)
        }
    }

    func call(_ name: String, arguments: [String: ToolArgument]) async -> ToolResult {
        guard tools.contains(where: { $0.name == name }) else {
            return .failure("Unknown command \(name). Run niles tools.")
        }
        if let result = await LocalTools.call(name, arguments, store: store) { return result }
        if reads.toolNames.contains(name) {
            return await reads.call(name: name, arguments: arguments)
        }
        return await writes.call(name: name, arguments: arguments)
    }
}
