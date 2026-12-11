import CryptoKit
import Foundation

/// The outbound HTTP seam of webhook delivery — the first outbound HTTP in
/// NilesCore (everything before W4 was the inbound LAN server). Tests inject
/// a recording fake; the device uses `URLSession`.
public protocol WebhookTransport: Sendable {
    func post(url: URL, headers: [String: String], body: Data) async throws
}

/// URLSession-backed delivery for device builds.
public struct URLSessionWebhookTransport: WebhookTransport {
    public init() {}

    public func post(url: URL, headers: [String: String], body: Data) async throws {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) else {
            return
        }
        throw WebhookDeliveryError.endpointStatus(http.statusCode)
    }
}

public enum WebhookDeliveryError: Error, Equatable, Sendable {
    case breakerTripped
    case endpointStatus(Int)
    case notConfigured(String)
}

/// The state-only payload one observed event becomes. This is the WHOLE
/// body of a webhook delivery — by construction (a struct with no field a
/// credential could hide in) it carries home state and nothing else.
public struct WebhookPayload: Codable, Sendable, Equatable {
    public let type: String
    public let at: Date
    public let homeId: String?
    public let accessoryId: String?
    public let accessoryName: String?
    public let service: String?
    public let characteristic: String?
    public let value: String?
    public let detail: String?

    public init(event: HomeEvent) {
        type = event.kind.rawValue
        at = event.at
        homeId = event.homeId
        accessoryId = event.accessoryId
        accessoryName = event.accessoryName
        service = event.serviceName
        characteristic = event.characteristic
        value = event.valueDescription
        detail = event.detail
    }
}

/// Builds and signs webhook deliveries. Pure helpers are here so tests can
/// assert the exact bytes and headers — including the token-absence test,
/// which must run against the serialized artifact, not the in-memory model.
public enum WebhookDelivery {
    public static func body(for event: HomeEvent, encoder: JSONEncoder = JSONEncoder()) throws -> Data {
        try encoder.encode(WebhookPayload(event: event))
    }

    /// Request headers for a delivery. When a token is configured, the body
    /// is signed `X-Niles-Signature: sha256=<hex hmac(body)>` — the
    /// receiver (holding the same token) verifies provenance. The token
    /// itself never appears in a header or the body; the signature is a
    /// keyed digest, not a re-encoding of the secret.
    public static func headers(body: Data, token: String?) -> [String: String] {
        var headers = [
            "Content-Type": "application/json",
            "X-Niles-Event": "v1",
        ]
        if let token {
            let authenticationCode = HMAC<SHA256>.authenticationCode(for: Data(body), using: SymmetricKey(data: Data(token.utf8)))
            let hex = authenticationCode.map { String(format: "%02x", $0) }.joined()
            headers["X-Niles-Signature"] = "sha256=\(hex)"
        }
        return headers
    }
}

/// Delivers matching home events to every configured webhook, through the
/// circuit breaker. One breaker guards all webhooks: a dead endpoint stops
/// ALL delivery until a human resets — matching HomeClaw's posture, and the
/// simpler story on the queue screen.
public actor WebhookDispatcher {
    private let configurationSource: @Sendable () async -> [WebhookConfiguration]
    private let tokens: any WebhookTokenStoring
    private let breaker: CircuitBreaker
    private let transport: any WebhookTransport
    private let encoder: JSONEncoder

    public init(
        configurationSource: @escaping @Sendable () async -> [WebhookConfiguration],
        tokens: any WebhookTokenStoring,
        breaker: CircuitBreaker,
        transport: any WebhookTransport = URLSessionWebhookTransport()
    ) {
        self.configurationSource = configurationSource
        self.tokens = tokens
        self.breaker = breaker
        self.transport = transport
        self.encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
    }

    /// The breaker, for the app's queue screen (tripped state + reset).
    public var breakerState: CircuitBreaker.PersistedState {
        get async { await breaker.persistedState() }
    }

    public func resetBreaker() async {
        await breaker.manualReset()
    }

    /// Delivers one event to every webhook whose trigger list matches it.
    /// A tripped breaker refuses before anything matches; a failed delivery
    /// feeds the breaker and moves on to the next webhook.
    public func deliver(_ event: HomeEvent) async {
        guard await breaker.allowsDelivery() else { return }
        let matching = await configurationSource().filter { $0.matches(event) }
        for config in matching {
            guard let body = try? WebhookDelivery.body(for: event, encoder: encoder) else { continue }
            let token = tokens.token(for: webhookTokenKey(for: config.url))
            let headers = WebhookDelivery.headers(body: body, token: token)
            do {
                try await transport.post(url: config.url, headers: headers, body: body)
                await breaker.recordSuccess()
            } catch {
                await breaker.recordFailure(
                    "Webhook \(config.url.absoluteString) failed: \(WebhookDelivery.describe(error))"
                )
            }
        }
    }
}

extension WebhookDeliveryError: CustomStringConvertible {
    /// The breaker's reason line carries the sentence, not the enum case.
    public var description: String {
        switch self {
        case .breakerTripped: "circuit breaker is tripped"
        case .endpointStatus(let status): "endpoint answered HTTP \(status)"
        case .notConfigured(let id): "no webhook \(id)"
        }
    }
}

private extension WebhookDelivery {
    static func describe(_ error: Error) -> String {
        if let deliveryError = error as? WebhookDeliveryError {
            return deliveryError.description
        }
        return String(describing: error)
    }
}
