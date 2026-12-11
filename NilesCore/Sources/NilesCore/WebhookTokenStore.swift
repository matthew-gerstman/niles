import Foundation
import Security

/// Storage for webhook delivery tokens — the shared secret a webhook's
/// deliveries are signed with. The token NEVER enters a proposal, a
/// persisted webhook configuration, or an outbound payload: it lives here
/// from the moment its staging proposal is created (the card shows presence
/// only), and the dispatcher reads it back at delivery time to compute the
/// HMAC signature.
public protocol WebhookTokenStoring: Sendable {
    /// Saves (or replaces) the token for one webhook's key. Keyed by the
    /// webhook's canonical endpoint key, so staging (which generates the
    /// id) and delivery (which reads by configuration) agree without the
    /// token ever riding a proposal.
    func saveToken(_ token: String, for key: String)

    func token(for key: String) -> String?

    /// Removes the token — approved webhook deletion calls this; a denied
    /// or expired proposal leaves an inert, unread entry keyed by a URL no
    /// configuration points at.
    func deleteToken(for key: String)
}

/// The key a webhook's token is stored under: the endpoint's absolute URL.
/// The store itself adds the `webhook-` account prefix.
public func webhookTokenKey(for url: URL) -> String {
    url.absoluteString
}

/// In-memory store — tests, previews, and the simulator (whose Keychain
/// needs an entitlement the fixture host lacks).
public final class InMemoryWebhookTokenStore: WebhookTokenStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: String] = [:]

    public init() {}

    public func saveToken(_ token: String, for key: String) {
        lock.lock()
        defer { lock.unlock() }
        tokens[key] = token
    }

    public func token(for key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return tokens[key]
    }

    public func deleteToken(for key: String) {
        lock.lock()
        defer { lock.unlock() }
        tokens[key] = nil
    }
}

/// Keychain-backed store for device builds — the same one-small-class-away
/// rule the agent bearer tokens follow (`KeychainTokenStore`): a delivery
/// signature secret must not live in UserDefaults plaintext.
public struct KeychainWebhookTokenStore: WebhookTokenStoring {
    public enum TokenStoreError: Error, Equatable {
        case keychainFailure(OSStatus)
    }

    let service: String
    static let accountPrefix = "webhook-"

    public init(service: String = "com.gerstman.niles") {
        self.service = service
    }

    public func saveToken(_ token: String, for key: String) {
        let account = Self.accountPrefix + key
        var query = baseQuery(account: account)
        let attributes: [String: Any] = [
            kSecValueData as String: Data(token.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            query.merge(attributes) { _, new in new }
            let addStatus = SecItemAdd(query as CFDictionary, nil)
            if addStatus != errSecSuccess {
                NSLog("KeychainWebhookTokenStore: save failed: \(addStatus)")
            }
        } else if status != errSecSuccess {
            NSLog("KeychainWebhookTokenStore: save failed: \(status)")
        }
    }

    public func token(for key: String) -> String? {
        var query = baseQuery(account: Self.accountPrefix + key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func deleteToken(for key: String) {
        let status = SecItemDelete(baseQuery(account: Self.accountPrefix + key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            NSLog("KeychainWebhookTokenStore: delete failed: \(status)")
            return
        }
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
