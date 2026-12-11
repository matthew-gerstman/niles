import Foundation

/// The device's persisted webhook configurations — the local state the
/// executor's `perform` writes and the dispatcher reads (via the executor's
/// `webhookConfigurations()`). Same JSON-file pattern as the other stores;
/// the file is small (configurations are hand-configured, not generated).
///
/// The circuit breaker's persisted state rides in this file too: it belongs
/// to the same configuration surface, and a relaunch must not silently
/// re-arm a tripped breaker.
public actor WebhookConfigStore {
    private struct PersistedState: Codable, Sendable {
        var configurations: [WebhookConfiguration] = []
        var breaker: CircuitBreaker.PersistedState?
    }

    private var state = PersistedState()
    private let directory: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    /// - Parameter directory: where the file lives. The app passes nil and
    ///   gets Application Support/Niles; tests pass a temp directory.
    public init(directory: URL? = nil) {
        self.directory = directory ?? Self.defaultDirectory()
        encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        decoder = JSONDecoder()
        state = Self.read(directory: self.directory, decoder: decoder)
    }

    public nonisolated var fileURL: URL {
        directory.appendingPathComponent(Self.fileName)
    }
    private static let fileName = "webhook-configs.json"

    public func configurations() -> [WebhookConfiguration] {
        state.configurations
    }

    /// Upsert — a create and an update are the same save.
    public func save(_ configuration: WebhookConfiguration) {
        state.configurations.removeAll { $0.id == configuration.id }
        state.configurations.append(configuration)
        persist()
    }

    public func remove(id: String) {
        state.configurations.removeAll { $0.id == id }
        persist()
    }

    public func saveBreaker(_ breakerState: CircuitBreaker.PersistedState) {
        state.breaker = breakerState
        persist()
    }

    public func breakerState() -> CircuitBreaker.PersistedState? {
        state.breaker
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoder.encode(state).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("WebhookConfigStore: persist failed: \(error)")
        }
    }

    private static func read(directory: URL, decoder: JSONDecoder) -> PersistedState {
        let url = directory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return PersistedState() }
        do {
            return try decoder.decode(PersistedState.self, from: data)
        } catch {
            NSLog("WebhookConfigStore: could not decode \(url.lastPathComponent), starting empty: \(error)")
            return PersistedState()
        }
    }

    public static func defaultDirectory() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("Niles", isDirectory: true)
    }
}
