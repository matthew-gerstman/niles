import Foundation
import MCP

/// A gate that may deny an HTTP request before it reaches MCP handling.
///
/// Lives between the LAN adapter and the session transport: a denial short-circuits
/// the request before any MCP logic — even 404/405 error shapes — is reached.
public protocol AuthChecking: Sendable {
    /// `nil` allows the request; otherwise the response to return instead of MCP handling.
    func authorize(_ request: MCP.HTTPRequest) -> MCP.HTTPResponse?
}

/// The MCP layer between the LAN adapter and per-session SDK transports.
///
/// Mirrors the MCP SDK conformance app's routing: an `initialize` POST mints a session
/// (one `StatefulHTTPServerTransport` + one `Server`), later requests route by
/// `Mcp-Session-Id`, and a successful DELETE retires the session. Unauthenticated or
/// off-path requests never reach MCP handling. The Mac host sweeps idle sessions.
public actor MCPGateway {

    /// A connected MCP session, as the dashboard and pairing screens render it.
    /// Identity is the agent's own `clientInfo.name` from `initialize` when it
    /// supplied one. `tokenId` is the paired agent whose bearer token created
    /// the session — what revocation keys off.
    public struct SessionInfo: Sendable, Equatable {
        public let id: String
        public let clientName: String?
        public let tokenId: UUID?
        public let startedAt: Date
        public let lastAccessedAt: Date

        public init(id: String, clientName: String?, tokenId: UUID? = nil, startedAt: Date, lastAccessedAt: Date) {
            self.id = id
            self.clientName = clientName
            self.tokenId = tokenId
            self.startedAt = startedAt
            self.lastAccessedAt = lastAccessedAt
        }
    }

    /// Builds the MCP `Server` behind a session. Tool registration lands with the
    /// read-tools task; the transport stack is complete without it.
    public typealias ServerFactory = @Sendable (MCP.StatefulHTTPServerTransport) async throws -> MCP.Server

    /// The server every session gets until the tool registry task lands.
    public static let defaultServerFactory: ServerFactory = { _ in
        MCP.Server(name: "Niles", version: "0.1.0")
    }

    /// The pipeline every session transport gets: the SDK's Streamable-HTTP checks
    /// minus `OriginValidator.localhost()`. Origin validation is DNS-rebinding
    /// protection for browser-facing localhost servers; Niles is a LAN token server
    /// whose CLI agents send no Origin. The bearer-token validator is prepended by
    /// the caller when auth is wired up.
    public static let defaultValidationPipeline: any MCP.HTTPRequestValidationPipeline =
        MCP.StandardValidationPipeline(validators: [
            MCP.AcceptHeaderValidator(mode: .sseRequired),
            MCP.ContentTypeValidator(),
            MCP.ProtocolVersionValidator(),
            MCP.SessionValidator(),
        ])

    struct Session {
        let transport: MCP.StatefulHTTPServerTransport
        let server: MCP.Server
        let clientName: String?
        let tokenId: UUID?
        let startedAt: Date
        var lastAccessedAt: Date
    }

    /// Resolves a bearer token to its paired-agent id, so a session records
    /// which credential created it (revoke closes the session). `nil` when
    /// unresolved — the session then simply has no revocable identity.
    public typealias TokenIdentity = @Sendable (String) -> UUID?

    @TaskLocal static var submittingClient: String?

    public func expireIdleSessions(before cutoff: Date = Date().addingTimeInterval(-900)) async {
        let abandoned = sessions.filter { $0.value.lastAccessedAt < cutoff }
        for id in abandoned.keys { await closeSession(id) }
    }

    private let endpointPath: String
    private let serverFactory: ServerFactory
    private let validationPipeline: any MCP.HTTPRequestValidationPipeline
    private let auth: (any AuthChecking)?
    private let tokenIdentity: TokenIdentity?
    private var sessions: [String: Session] = [:]

    public init(
        endpointPath: String = "/mcp",
        serverFactory: @escaping ServerFactory = MCPGateway.defaultServerFactory,
        validationPipeline: (any MCP.HTTPRequestValidationPipeline)? = MCPGateway.defaultValidationPipeline,
        auth: (any AuthChecking)? = nil,
        tokenIdentity: TokenIdentity? = nil
    ) {
        self.endpointPath = endpointPath
        self.serverFactory = serverFactory
        self.validationPipeline = validationPipeline ?? MCPGateway.defaultValidationPipeline
        self.auth = auth
        self.tokenIdentity = tokenIdentity
    }

    /// Routes one request: auth gate, path check, session routing, then MCP handling.
    public func handle(_ request: MCP.HTTPRequest) async -> MCP.HTTPResponse {
        if let auth, let denial = auth.authorize(request) { return denial }

        guard let path = request.path, path == endpointPath else {
            return .error(
                statusCode: 404,
                .invalidRequest("Not Found: MCP endpoint is \(endpointPath)")
            )
        }

        let sessionID = request.header(MCP.HTTPHeaderName.sessionID)
        if let sessionID, var session = sessions[sessionID] {
            session.lastAccessedAt = Date()
            sessions[sessionID] = session
            let response = await session.transport.handleRequest(request)
            if request.method.uppercased() == "DELETE", response.statusCode == 200 {
                await closeSession(sessionID)
            }
            return response
        }

        // No existing session — an initialize POST mints one.
        if request.method.uppercased() == "POST",
            let body = request.body,
            Self.isInitializeRequestBody(body)
        {
            if auth is LocalAccess && sessions.count >= 64 {
                return .error(statusCode: 503, .invalidRequest("Too many open sessions. Close idle clients."))
            }
            return await Self.$submittingClient.withValue(Self.clientName(in: request.body)) {
                await createSession(thenHandle: request)
            }
        }

        if sessionID != nil {
            return .error(statusCode: 404, .invalidRequest("Not Found: Session not found or expired"))
        }
        return .error(
            statusCode: 400,
            .invalidRequest("Bad Request: Missing \(MCP.HTTPHeaderName.sessionID) header")
        )
    }

    /// The sessions connected right now, oldest first — the live source for
    /// the dashboard's session count and the connected-agent lists.
    public func sessionInfos() -> [SessionInfo] {
        sessions
            .map { id, session in
                SessionInfo(
                    id: id,
                    clientName: session.clientName,
                    tokenId: session.tokenId,
                    startedAt: session.startedAt,
                    lastAccessedAt: session.lastAccessedAt
                )
            }
            .sorted { $0.startedAt < $1.startedAt }
    }

    /// Disconnects every session bound to one paired agent's token — the
    /// transport half of revocation. Returns how many live sessions closed.
    /// Sessions leave the dictionary before the awaits so a reentrant request
    /// never routes to a session that is being torn down.
    @discardableResult
    public func closeSessions(tokenId: UUID) async -> Int {
        let bound = sessions.filter { $0.value.tokenId == tokenId }
        for sessionID in bound.keys {
            sessions.removeValue(forKey: sessionID)
        }
        for (_, session) in bound {
            await session.transport.disconnect()
        }
        return bound.count
    }

    /// Disconnects every session's transport. The LAN server calls this when serving stops.
    public func stop() async {
        for sessionID in sessions.keys {
            await closeSession(sessionID)
        }
    }

    private func createSession(thenHandle request: MCP.HTTPRequest) async -> MCP.HTTPResponse {
        let transport = MCP.StatefulHTTPServerTransport(
            validationPipeline: validationPipeline
        )
        do {
            let server = try await serverFactory(transport)
            try await server.start(transport: transport)
            let response = await transport.handleRequest(request)
            if case .error = response {
                await transport.disconnect()
                return response
            }
            // The transport reports its freshly minted session id in the response
            // headers; without it no later request could be routed to this session.
            guard let sessionID = response.headers[MCP.HTTPHeaderName.sessionID] else {
                await transport.disconnect()
                return .error(
                    statusCode: 500,
                    .internalError("Internal error: Transport did not assign a session id")
                )
            }
            sessions[sessionID] = Session(
                transport: transport,
                server: server,
                clientName: Self.clientName(in: request.body),
                tokenId: Self.bearerToken(in: request).flatMap { tokenIdentity?($0) },
                startedAt: Date(),
                lastAccessedAt: Date()
            )
            return response
        } catch {
            await transport.disconnect()
            return .error(
                statusCode: 500,
                .internalError("Failed to create session: \(error.localizedDescription)")
            )
        }
    }

    private func closeSession(_ sessionID: String) async {
        guard let session = sessions.removeValue(forKey: sessionID) else { return }
        await session.transport.disconnect()
    }

    /// The agent's name, from the `initialize` body's `clientInfo.name` —
    /// display only (review cards and the connected-agents list); unknown
    /// when the client omits it.
    static func clientName(in body: Data?) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: body ?? Data()) as? [String: Any],
            let params = json["params"] as? [String: Any],
            let clientInfo = params["clientInfo"] as? [String: Any]
        else { return nil }
        return clientInfo["name"] as? String
    }

    /// The bearer credential an initialize request authenticated with — the
    /// same `Authorization` shape the auth middleware accepts. `nil` when the
    /// header is absent or not a Bearer credential.
    static func bearerToken(in request: MCP.HTTPRequest) -> String? {
        let header = request.header(MCP.HTTPHeaderName.authorization) ?? ""
        let parts = header.split(maxSplits: 1, whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 2,
            parts[0].caseInsensitiveCompare("Bearer") == .orderedSame
        else { return nil }
        return parts[1].trimmingCharacters(in: .whitespaces)
    }

    /// True when the POST body is an `initialize` request — the session-creation trigger.
    /// The SDK's own classifier is package-scoped, so Niles re-derives the minimal check:
    /// a JSON-RPC *request* (it carries an id) whose method is `initialize`.
    static func isInitializeRequestBody(_ body: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
            let method = json["method"] as? String
        else { return false }
        return method == "initialize" && json["id"] != nil
    }
}
