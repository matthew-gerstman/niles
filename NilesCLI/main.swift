import AppKit
import Foundation
import MachO
import Network

private typealias Object = [String: Any]
private struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Check the host on the same connection used for the command. Only the
/// initial status check can launch Niles or retry a refused connection.
@MainActor private final class Client {
    private let endpoint: NWEndpoint
    private let fixture: Bool
    private var connection: NWConnection?
    // App Sandbox can change the working directory before main. Resolve the
    // actual executable, including for relative paths and symlinked commands.
    private let app: URL = {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        let executable: URL
        if _NSGetExecutablePath(&buffer, &size) == 0 {
            executable = URL(fileURLWithFileSystemRepresentation: buffer, isDirectory: false, relativeTo: nil)
        } else {
            executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        }
        return executable.resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }()

    init() {
        #if DEBUG
        fixture = ProcessInfo.processInfo.environment["NILES_FIXTURE"] == "1"
        let port = fixture ? LocalEndpoint.fixturePort : LocalEndpoint.port
        #else
        fixture = false
        let port = LocalEndpoint.port
        #endif
        endpoint = LocalEndpoint.address(port: port)
    }

    private func connect() async throws -> Object {
        let deadline = ContinuousClock.now + .seconds(12)
        var opened = false
        while true {
            let next = NWConnection(to: endpoint, using: .tcp)
            connection = next
            next.stateUpdateHandler = { [weak next] state in
                if case .waiting = state { next?.cancel() }
            }
            next.start(queue: .global(qos: .userInitiated))
            do {
                let status = try await call("status")
                guard let pid = status["pid"] as? Int32,
                      status["fixture"] as? Bool == fixture,
                      let running = NSRunningApplication(processIdentifier: pid),
                      running.bundleURL?.resolvingSymlinksInPath().path == app.path else {
                    throw Failure("Another copy of Niles is running. Quit it and try again.")
                }
                return status
            } catch let error as Failure {
                throw error
            } catch {
                close()
                guard !fixture, app.pathExtension == "app", ContinuousClock.now < deadline else {
                    throw Failure("Niles is unavailable. Open the app and check Home access.")
                }
                if !opened {
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = false
                    _ = try await NSWorkspace.shared.openApplication(at: app, configuration: config)
                    opened = true
                }
                try await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    func close() {
        connection?.cancel()
        connection = nil
    }

    func call(_ name: String, _ arguments: Object = [:]) async throws -> Object {
        guard let connection else { throw Failure("Niles is unavailable.") }
        let request = try JSONSerialization.data(withJSONObject: ["name": name, "arguments": arguments])
        let timer = LocalMessage.timeout(connection)
        defer { timer.cancel() }
        try await LocalMessage.send(request, on: connection)
        let data = try await LocalMessage.receive(on: connection)
        guard let result = try JSONSerialization.jsonObject(with: data) as? Object else {
            throw Failure("Niles returned an unreadable reply.")
        }
        // A valid proposal can include its own error and partial evidence.
        if let message = result["commandError"] as? String { throw Failure(message) }
        return result
    }

    func run(_ args: [String]) async throws -> Any {
        let status = try await connect()
        let command = args[0]
        func argument(_ index: Int) throws -> String {
            guard args.indices.contains(index) else { throw Failure("Missing argument. Run niles help.") }
            return args[index]
        }
        func json(_ index: Int) throws -> Object {
            guard args.indices.contains(index) else { return [:] }
            let input = args[index] == "-" ? FileHandle.standardInput.readDataToEndOfFile() : Data(args[index].utf8)
            guard let obj = try JSONSerialization.jsonObject(with: input) as? Object else {
                throw Failure("Pass a JSON object.")
            }
            return obj
        }
        switch command {
        case "tools", "schema":
            let tools = try await call("tools")["tools"] as? [Object] ?? []
            if command == "tools" { return tools.compactMap { $0["name"] as? String }.sorted() }
            let name = try argument(1)
            guard let tool = tools.first(where: { $0["name"] as? String == name }) else {
                throw Failure("Unknown tool. Run niles tools.")
            }
            return tool
        case "status": return status
        case "backup": return try await call("export_configuration")
        case "restore-rooms":
            guard args.count == 1 || args == ["restore-rooms", "--submit"] else {
                throw Failure("Use restore-rooms [--submit] with a configuration export on stdin.")
            }
            let backup = try JSONDecoder().decode(RoomRecovery.self, from: FileHandle.standardInput.readDataToEndOfFile())
            let current = try await call("get_device_map")
            let live = try JSONDecoder().decode(RoomRecovery.Inventory.self, from: JSONSerialization.data(withJSONObject: current))
            let moves = try backup.changes(comparedTo: live)
            if moves.isEmpty { return ["moves": 0, "submitted": false] }
            if args.count == 2 { return try await call("stage_batch", ["operations": moves]) }
            return try await call("preview", ["tool": "stage_batch", "arguments": ["operations": moves]])
        case "search": return try await call("search", ["query": argument(1)])
        case "show": return try await call("get_details", args.count == 1 ? [:] : ["kind": argument(1), "id": argument(2)])
        case "map": return try await call("get_device_map")
        case "events": return try await call("get_events", json(1))
        case "preview": return try await call("preview", ["tool": argument(1), "arguments": json(2)])
        case "call", "propose": return try await call(argument(1), json(2))
        case "cancel": return try await call("cancel_proposal", ["proposalId": argument(1)])
        case "undo": return try await call("create", ["kind": "undo", "proposalId": argument(1)])
        case "request", "wait":
            let id = try argument(1)
            let seconds = args.count > 2 ? Int(args[2]) ?? 0 : 30
            let deadline = ContinuousClock.now + .seconds(min(300, max(0, seconds)))
            while true {
                let proposal = try await call("get_proposal", ["proposalId": id])
                guard command == "wait", let state = proposal["state"] as? String,
                      ["staged", "approved"].contains(state), ContinuousClock.now < deadline else {
                    return proposal
                }
                try await Task.sleep(for: .seconds(1))
            }
        default: throw Failure("Unknown command. Run niles help.")
        }
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.isEmpty || ["--help", "help", "-h"].contains(arguments[0]) {
    print("""
    niles status | tools | schema TOOL | search "NAME" | show [KIND ID] | map | events [JSON]
    niles call TOOL [JSON] | preview TOOL JSON | propose TOOL JSON
    niles request ID | wait ID [SECONDS] | cancel ID | undo ID
    niles backup > snapshot.json
    niles restore-rooms [--submit] < snapshot.json
    Recovery previews room assignments only. --submit creates a request.
    Use - for JSON on stdin. Changes and undo require approval in Niles.
    """)
} else {
    let client = Client()
    do {
        let result = try await client.run(arguments)
        client.close()
        let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes])
        print(String(decoding: data, as: UTF8.self))
    } catch {
        client.close()
        let message = error is NWError || error is LocalMessage.Failure
            ? "Connection lost. Check the inbox before submitting again." : error.localizedDescription
        let data = try JSONSerialization.data(withJSONObject: ["error": message])
        FileHandle.standardError.write(data + Data("\n".utf8))
        exit(1)
    }
}
