import Foundation

/// The webhook circuit breaker (the spec's W4 third mechanism, ported from
/// HomeClaw): repeated delivery failures auto-disable outbound POSTs until a
/// HUMAN resets the breaker. An unattended iPhone POSTing into the void
/// forever is the failure mode it exists to prevent.
///
/// State machine: `armed -> tripped -> (manual reset) -> armed`. Successes
/// never untrip a tripped breaker — recovery is a human's call, because the
/// breaker's job is exactly to stop trusting in-band evidence. Consecutive
/// failures below the threshold reset on a success (a flaky endpoint should
/// not trip over one blip between good deliveries).
public actor CircuitBreaker {
    public enum State: Equatable, Sendable {
        case armed
        /// Delivery disabled. `reason` names the last failure; `failedAt`
        /// says when the breaker tripped.
        case tripped(failedAt: Date, reason: String)
    }

    /// The on-disk shape, persisted with the webhook configuration store so
    /// a tripped breaker survives a relaunch (an unattended app that restarts
    /// must not silently re-arm itself).
    public struct PersistedState: Codable, Sendable, Equatable {
        public var tripped: Bool = false
        public var failedAt: Date?
        public var reason: String?

        public init(tripped: Bool = false, failedAt: Date? = nil, reason: String? = nil) {
            self.tripped = tripped
            self.failedAt = failedAt
            self.reason = reason
        }
    }

    /// Consecutive failures that trip the breaker.
    public static let defaultFailureThreshold = 5

    public let failureThreshold: Int
    public private(set) var state: State = .armed
    private var consecutiveFailures = 0
    private let now: @Sendable () -> Date
    /// Write-through persistence, set by the webhook configuration store;
    /// nil keeps the breaker in-memory (tests, previews).
    private let onStateChange: (@Sendable (PersistedState) -> Void)?

    public init(
        failureThreshold: Int = CircuitBreaker.defaultFailureThreshold,
        initialState: PersistedState? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        onStateChange: (@Sendable (PersistedState) -> Void)? = nil
    ) {
        self.failureThreshold = failureThreshold
        self.now = now
        self.onStateChange = onStateChange
        if let initialState {
            state = initialState.tripped
                ? .tripped(failedAt: initialState.failedAt ?? now(), reason: initialState.reason ?? "unknown")
                : .armed
            consecutiveFailures = 0
        }
    }

    /// Whether delivery may proceed right now. A tripped breaker refuses
    /// everything until `manualReset`.
    public func allowsDelivery() -> Bool {
        if case .armed = state { return true }
        return false
    }

    public func recordFailure(_ reason: String) {
        consecutiveFailures += 1
        if consecutiveFailures >= failureThreshold, case .armed = state {
            state = .tripped(failedAt: now(), reason: reason)
            persist()
        }
    }

    public func recordSuccess() {
        // Resets the consecutive-failure count only. A tripped breaker is
        // manual-reset territory, whatever just succeeded.
        consecutiveFailures = 0
    }

    /// The only way out of `.tripped`. The human's action — a tap in the
    /// queue screen — never an automatic recovery.
    public func manualReset() {
        consecutiveFailures = 0
        guard case .tripped = state else { return }
        state = .armed
        persist()
    }

    public func persistedState() -> PersistedState {
        switch state {
        case .armed:
            PersistedState(tripped: false)
        case .tripped(let failedAt, let reason):
            PersistedState(tripped: true, failedAt: failedAt, reason: reason)
        }
    }

    /// Restores persisted state for callers that cannot read disk
    /// synchronously at init (the app's composition root reads it in a
    /// task). A live trip always wins over a restored snapshot — a breaker
    /// that tripped this session is not un-tripped by a stale file, and a
    /// restore never re-arms anything.
    public func restore(_ persisted: PersistedState?) {
        guard let persisted, persisted.tripped, case .armed = state else { return }
        state = .tripped(failedAt: persisted.failedAt ?? now(), reason: persisted.reason ?? "unknown")
    }

    private func persist() {
        onStateChange?(persistedState())
    }
}
