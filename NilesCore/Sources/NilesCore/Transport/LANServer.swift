import Foundation
import MCP
import Network
#if os(iOS)
import UIKit
#endif

/// Bonjour identity for the MCP endpoint, advertised only while the listener runs.
public enum NilesBonjour {
    /// The service's base name. The advertised instance qualifies it with the
    /// device name so two Niles instances on one LAN are distinguishable in a
    /// browse — a leftover simulator fixture advertising plain "Niles" once
    /// soaked up a pairing code meant for the real phone.
    public static let baseName = "Niles"
    public static let serviceType = "_niles-mcp._tcp"

    /// True when the app launched with a capture-fixture argument — the
    /// safety property itself is parsed and evaluated once, in
    /// `LaunchArguments.isCaptureFixture`.
    public static var isCaptureFixture: Bool {
        LaunchArguments.isCaptureFixture
    }

    /// The device-qualified instance name, e.g. `Niles (Matthew's iPhone)`.
    /// Derived from the device's current name, so it stays stable across
    /// relaunches — it only changes if the user renames the device.
    ///
    /// Async so the `UIDevice.current` / `Host.current()` read can hop to
    /// the main actor, where those APIs are isolated in current SDKs.
    public static var instanceName: String {
        get async {
            #if os(iOS)
            let deviceName = await UIDevice.current.name
            #elseif os(macOS)
            let deviceName = await Host.current().localizedName ?? ProcessInfo.processInfo.hostName
            #else
            let deviceName = ""
            #endif
            return deviceName.isEmpty ? baseName : "\(baseName) (\(deviceName))"
        }
    }

    /// The name a LANServer should advertise, or nil for a capture fixture —
    /// fixtures may serve locally but never advertise. This is LANServer's
    /// default, so fixture hygiene holds even if a caller forgets to opt out.
    public static var advertisedInstanceName: String? {
        get async {
            let fixture = isCaptureFixture
            return fixture ? nil : await instanceName
        }
    }

    /// Discovery keys agents read to use the server without out-of-band
    /// documentation: the MCP endpoint path, the pairing protocol version,
    /// and the code-capable flag (absent on pre-pairing builds).
    static let txtEntries = [
        "mcp": "/mcp",
        "pairing": "v1",
        "code": "1",
    ]

    /// Encodes entries as a NetService TXT record: one length byte followed by
    /// that many bytes of `key=value`, keys sorted so the record is
    /// deterministic (and testable).
    static func txtRecord(_ entries: [String: String]) -> Data {
        var out = Data()
        for (key, value) in entries.sorted(by: { $0.key < $1.key }) {
            let entry = "\(key)=\(value)"
            precondition(entry.utf8.count <= 255, "TXT entry \(entry) exceeds the 255-byte record limit")
            out.append(UInt8(entry.utf8.count))
            out.append(contentsOf: entry.utf8)
        }
        return out
    }

    /// The TXT record advertised with the MCP service.
    static var serviceTXT: Data { txtRecord(txtEntries) }
}

/// Who can reach the server while it runs.
///
/// - `localNetwork`: the phone's LAN trust model — bind all interfaces,
///   advertise Bonjour, bearer-token gate, pairing exchange. The original
///   serving mode.
/// - `thisDeviceOnly`: the desktop menubar model — the listener binds to
///   loopback only (`requiredLocalEndpoint`), so only processes on the same
///   machine can connect; no Bonjour advertisement, no pairing, no bearer
///   gate. The trust boundary is the device itself, and every write is
///   still staged for human approval in the app, so an unauthenticated
///   local agent can stage but cannot apply anything on its own.
public enum ServeScope: Sendable, Equatable {
    case localNetwork
    case thisDeviceOnly
}

/// Thrown when the server cannot be constructed (e.g. an invalid port).
public enum LANServerError: Error, Equatable {
    case invalidPort(UInt16)
    case startup(String)
}

/// Accepts LAN connections and serves them through the MCP gateway.
///
/// Owns the `NWListener` and one task per connection. Session, auth, and MCP logic
/// live in the gateway; this layer only moves bytes. Niles serves while the app is
/// foregrounded: `stop()` cancels the listener (which unregisters any advertised
/// service) and closes every connection, so the LAN server's lifetime is exactly
/// the app's visible lifetime.
public actor LANServer {

    public enum State: Sendable, Equatable {
        case idle
        case running(port: UInt16)
        case stopped
        case failed(String)
    }

    /// The fixed port the approved pairing screen advertises (`http://<host>:8901/mcp`).
    public static let defaultPort: UInt16 = 8901

    private let gateway: MCPGateway
    private let pairingService: PairingService?
    private let port: UInt16
    private let bonjourName: String?
    private let bonjourType: String?
    private let scope: ServeScope
    private var listener: NWListener?
    private var connectionRunners: [UUID: HTTPConnectionRunner] = [:]

    public private(set) var state: State = .idle

    /// - Parameters:
    ///   - bonjourName: Bonjour instance name; nil (the default) resolves
    ///     automatically at `start()` via `NilesBonjour.advertisedInstanceName`
    ///     — a capture fixture resolves to no advertisement. Resolved there
    ///     rather than here because the device-name read is main-actor-isolated
    ///     and `start()` is async.
    ///   - scope: who can reach the listener; `.thisDeviceOnly` binds to
    ///     loopback and never advertises (overriding `bonjourName`).
    public init(
        gateway: MCPGateway,
        pairingService: PairingService? = nil,
        port: UInt16 = LANServer.defaultPort,
        bonjourName: String? = nil,
        bonjourType: String? = NilesBonjour.serviceType,
        scope: ServeScope = .localNetwork
    ) {
        self.gateway = gateway
        self.pairingService = pairingService
        self.port = port
        self.bonjourName = bonjourName
        self.bonjourType = bonjourType
        self.scope = scope
    }

    /// Starts accepting connections. Idempotent while already listening.
    public func start() async throws {
        guard listener == nil else { return }

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else {
            throw LANServerError.invalidPort(port)
        }
        if scope == .thisDeviceOnly {
            // Loopback binding: the OS rejects any connection not originating
            // on this machine, which is the whole trust model for desktop
            // serving. The endpoint carries the port, so the listener is
            // created without a separate `on:` port.
            parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
                host: .ipv4(.loopback),
                port: endpointPort
            )
        }
        let listener: NWListener
        if scope == .thisDeviceOnly {
            listener = try NWListener(using: parameters)
        } else {
            listener = try NWListener(using: parameters, on: endpointPort)
        }

        // Advertising lives with the listener: cancelling it unregisters the service,
        // so `_niles-mcp._tcp` disappears the moment serving stops. Both a name and
        // a type are required — a nil name (capture fixture) means no registration
        // at all, never a default-named one. The TXT record tells agents where the
        // MCP and pairing endpoints live without out-of-band documentation. The
        // app's Info.plist declares the type in NSBonjourServices (local-network prompt).
        // Device-only serving never advertises at all: there is nothing to discover.
        let resolvedName: String?
        if scope == .thisDeviceOnly || bonjourType == nil {
            resolvedName = nil
        } else if let bonjourName {
            resolvedName = bonjourName
        } else {
            resolvedName = await NilesBonjour.advertisedInstanceName
        }
        if let resolvedName, let bonjourType {
            listener.service = NWListener.Service(
                name: resolvedName,
                type: bonjourType,
                txtRecord: NilesBonjour.serviceTXT
            )
        }

        listener.stateUpdateHandler = { [weak self] listenerState in
            Task { await self?.listenerStateChanged(listenerState) }
        }
        listener.newConnectionHandler = { [gateway, pairingService] connection in
            let runner = HTTPConnectionRunner(connection: connection, gateway: gateway, pairing: pairingService)
            Task { await self.serve(runner) }
        }

        listener.start(queue: DispatchQueue(label: "com.gerstman.niles.listener"))
        self.listener = listener
        // NWListener.start returns before the bind completes.
        state = .idle
        let deadline = ContinuousClock.now + .seconds(5)
        do {
            while state != .running(port: port) {
                if case .failed(let reason) = state { throw LANServerError.startup(reason) }
                guard self.listener === listener, ContinuousClock.now < deadline else {
                    throw LANServerError.startup("Listener did not become ready")
                }
                try await Task.sleep(for: .milliseconds(25))
            }
        } catch {
            listener.cancel()
            self.listener = nil
            throw error
        }
    }

    /// The sessions currently connected through the gateway, for the app UI.
    public func sessionInfos() async -> [MCPGateway.SessionInfo] {
        await gateway.sessionInfos()
    }

    /// Stops accepting connections, closes every client connection, and tears down
    /// gateway sessions. Idempotent.
    public func stop() async {
        listener?.cancel()
        listener = nil
        for runner in connectionRunners.values {
            runner.cancel()
        }
        connectionRunners.removeAll()
        await gateway.stop()
        state = .stopped
    }

    private func serve(_ runner: HTTPConnectionRunner) async {
        let identifier = UUID()
        connectionRunners[identifier] = runner
        await runner.run()
        connectionRunners.removeValue(forKey: identifier)
    }

    private func listenerStateChanged(_ listenerState: NWListener.State) {
        switch listenerState {
        case .ready:
            state = .running(port: port)
        case .failed(let error):
            // The listener is dead (port conflict, interface gone) — clear it so a
            // later start() can try again, and surface the cause.
            state = .failed(String(describing: error))
            listener = nil
        case .cancelled:
            // A listener that failed then cancelled keeps the failure cause;
            // a normally-cancelled one reports .stopped.
            if case .failed = state {} else { state = .stopped }
        case .waiting:
            break  // transient (e.g. interface selection); the listener recovers on its own
        case .setup:
            break
        @unknown default:
            break
        }
    }
}
