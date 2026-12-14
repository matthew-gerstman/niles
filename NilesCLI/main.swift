import AppKit
import Foundation
import MachO

private typealias Object = [String: Any]
private struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private final class LocalOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// One invocation owns one MCP session. Only initial connection may launch the app.
/// A lost response after submission must never cause an automatic replay.
@MainActor private final class Client {
    private let endpoint: URL
    private let fixture: Bool
    private var sessionID: String?
    private var nextID = 0
    private let http: URLSession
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
        endpoint = URL(string: "http://127.0.0.1:\(port)/mcp")!
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 30
        http = URLSession(configuration: config, delegate: LocalOnly(), delegateQueue: nil)
    }

    func connect() async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        var opened = false
        while true {
            do {
                let hello = try await rpc("initialize", [
                    "protocolVersion": "2025-03-26", "capabilities": Object(),
                    "clientInfo": ["name": "Niles CLI", "version": "1.0"]
                ])
                guard (hello["serverInfo"] as? Object)?["name"] as? String == "Niles",
                      sessionID != nil else { throw Failure("A different app is using the Niles address.") }
                break
            } catch let error as URLError where error.code == .cannotConnectToHost {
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
        _ = try await rpc("notifications/initialized", [:], notification: true)
        let status = try await call("status")
        guard let pid = status["pid"] as? Int32,
              status["fixture"] as? Bool == fixture,
              let running = NSRunningApplication(processIdentifier: pid),
              running.bundleURL?.resolvingSymlinksInPath().path == app.path else {
            throw Failure("Another copy of Niles is running. Quit it and try again.")
        }
    }

    func close() async {
        if sessionID != nil { _ = try? await rpc(nil, [:]) }
        http.invalidateAndCancel()
    }

    func rpc(_ method: String?, _ params: Object, notification: Bool = false) async throws -> Object {
        var request = URLRequest(url: endpoint)
        request.httpMethod = method == nil ? "DELETE" : "POST"
        request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let method {
            var message: Object = ["jsonrpc": "2.0", "params": params, "method": method]
            if !notification { nextID += 1; message["id"] = nextID }
            request.httpBody = try JSONSerialization.data(withJSONObject: message)
        }
        let (data, response) = try await http.data(for: request)
        guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode) else {
            throw Failure("Niles could not finish this request. Check the inbox before submitting again.")
        }
        if method == "initialize" { sessionID = response.value(forHTTPHeaderField: "Mcp-Session-Id") }
        if notification || method == nil { return [:] }
        let frames: [Data]
        if response.mimeType == "text/event-stream" {
            frames = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: "\n\n").map { frame in
                    let lines = frame.split(separator: "\n").filter { $0.hasPrefix("data:") }
                    return Data(lines.map { $0.dropFirst(5) }.joined(separator: "\n").utf8)
                }
        } else { frames = [data] }
        for frame in frames {
            guard let json = try? JSONSerialization.jsonObject(with: frame) as? Object,
                  json["id"] as? Int == nextID else { continue }
            if let result = json["result"] as? Object { return result }
            throw Failure((json["error"] as? Object)?["message"] as? String ?? "MCP request failed.")
        }
        throw Failure("Missing reply. Check the inbox before submitting again.")
    }

    func call(_ name: String, _ arguments: Object = [:]) async throws -> Object {
        let result = try await rpc("tools/call", ["name": name, "arguments": arguments])
        let text = (result["content"] as? [Object])?.first?["text"] as? String
        if result["isError"] as? Bool == true { throw Failure(text ?? "Tool failed.") }
        if let payload = result["structuredContent"] as? Object { return payload }
        if let text, let payload = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object {
            return payload
        }
        throw Failure("Niles returned an unreadable result.")
    }

    func run(_ args: [String]) async throws -> Any {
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
            let tools = try await rpc("tools/list", [:])["tools"] as? [Object] ?? []
            if command == "tools" { return tools.compactMap { $0["name"] as? String }.sorted() }
            let name = try argument(1)
            guard let tool = tools.first(where: { $0["name"] as? String == name }) else {
                throw Failure("Unknown tool. Run niles tools.")
            }
            return tool
        case "status": return try await call("status")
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
        try await client.connect()
        let result = try await client.run(arguments)
        await client.close()
        let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes])
        print(String(decoding: data, as: UTF8.self))
    } catch {
        await client.close()
        let data = try JSONSerialization.data(withJSONObject: ["error": error.localizedDescription])
        FileHandle.standardError.write(data + Data("\n".utf8))
        exit(1)
    }
}
