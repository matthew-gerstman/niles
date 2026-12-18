import Foundation
import Network
import NilesCore
import Observation

/// Accepts native CLI commands only on this Mac. The inbox and all
/// connections share the same proposal store across listener restarts.
@MainActor @Observable
final class LocalListener {
    enum Status { case stopped, running, failed }
    private(set) var status: Status = .stopped
    private let port: UInt16
    private let commands: LocalCommands
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    init(port: UInt16, store: ProposalStore) {
        self.port = port
        commands = LocalCommands(store: store)
    }

    func start() {
        guard listener == nil else { return }
        status = .stopped
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = LocalEndpoint.address(port: port)
        do {
            let next = try NWListener(using: parameters)
            listener = next
            next.stateUpdateHandler = { [weak self, weak next] state in
                Task { @MainActor in
                    guard let self, let next, self.listener === next else { return }
                    switch state {
                    case .ready: self.status = .running
                    case .failed, .waiting:
                        self.stop()
                        self.status = .failed
                    default: break
                    }
                }
            }
            next.newConnectionHandler = { [weak self, weak next] connection in
                Task { @MainActor in
                    guard let self, let next, self.listener === next, self.connections.count < 64 else {
                        connection.cancel()
                        return
                    }
                    await self.serve(connection)
                }
            }
            next.start(queue: .global(qos: .userInitiated))
        } catch {
            status = .failed
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        status = .stopped
    }

    private func serve(_ connection: NWConnection) async {
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.start(queue: .global(qos: .userInitiated))
        defer {
            connection.cancel()
            connections[id] = nil
        }
        do {
            while connections[id] != nil {
                let timer = LocalMessage.timeout(connection)
                defer { timer.cancel() }
                let data = try await LocalMessage.receive(on: connection)
                guard connections[id] != nil else { return }
                let reply = await commands.handle(data)
                try await LocalMessage.send(reply, on: connection)
            }
        } catch {
            // EOF, a malformed frame or a timeout ends just this connection.
        }
    }
}
