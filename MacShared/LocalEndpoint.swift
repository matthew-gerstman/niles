import Foundation
import Network

enum LocalEndpoint {
    static let port: UInt16 = 8902
    #if DEBUG
    static let fixturePort: UInt16 = 18902
    #endif

    static func address(port: UInt16) -> NWEndpoint {
        .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
    }
}

/// Each JSON document starts with its byte count in network order. The limit
/// also rejects HTTP request lines before we read or parse any arguments.
enum LocalMessage {
    enum Failure: Error { case invalidSize, disconnected }

    static let limit = 16 * 1024 * 1024

    static func send(_ data: Data, on connection: NWConnection) async throws {
        guard (1...limit).contains(data.count) else { throw Failure.invalidSize }
        var frame = withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) }
        frame.append(data)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: frame, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }

    static func receive(on connection: NWConnection) async throws -> Data {
        let header = try await read(4, on: connection)
        let size = header.reduce(0) { $0 << 8 | Int($1) }
        guard (1...limit).contains(size) else { throw Failure.invalidSize }
        return try await read(size, on: connection)
    }

    private static func read(_ count: Int, on connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let error { continuation.resume(throwing: error) }
                else if let data, data.count == count { continuation.resume(returning: data) }
                else { continuation.resume(throwing: Failure.disconnected) }
            }
        }
    }

    static func timeout(_ connection: NWConnection, after seconds: Int = 30) -> Task<Void, Never> {
        Task {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            connection.cancel()
        }
    }
}
