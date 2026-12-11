import Foundation
import Testing
@testable import NilesCore

/// The W4 circuit breaker: trips after repeated consecutive failures, never
/// un-trips on its own, and a manual reset is the only way back to armed.
@Suite struct CircuitBreakerTests {

    private func makeBreaker(
        threshold: Int = 3, persisted: CircuitBreaker.PersistedState? = nil
    ) -> CircuitBreaker {
        CircuitBreaker(failureThreshold: threshold, initialState: persisted)
    }

    @Test func consecutiveFailuresTripTheBreaker() async {
        let breaker = makeBreaker(threshold: 3)
        await breaker.recordFailure("attempt 1")
        await breaker.recordFailure("attempt 2")
        #expect(await breaker.allowsDelivery())
        await breaker.recordFailure("attempt 3")
        #expect(!await breaker.allowsDelivery())
        let state = await breaker.persistedState()
        #expect(state.tripped)
        #expect(state.reason == "attempt 3")
    }

    @Test func aSuccessResetsTheFailureCount() async {
        let breaker = makeBreaker(threshold: 3)
        await breaker.recordFailure("1")
        await breaker.recordFailure("2")
        await breaker.recordSuccess()
        await breaker.recordFailure("3")
        await breaker.recordFailure("4")
        #expect(await breaker.allowsDelivery())
        await breaker.recordFailure("5")
        #expect(!await breaker.allowsDelivery())
    }

    @Test func successNeverUntripsAndManualResetIsTheOnlyWayBack() async {
        let breaker = makeBreaker(threshold: 1)
        await breaker.recordFailure("dead endpoint")
        #expect(!await breaker.allowsDelivery())
        // Deliveries succeed again upstream — the breaker does not care.
        await breaker.recordSuccess()
        await breaker.recordSuccess()
        #expect(!await breaker.allowsDelivery())
        await breaker.manualReset()
        #expect(await breaker.allowsDelivery())
        // And the state is clean.
        let state = await breaker.persistedState()
        #expect(!state.tripped)
    }

    @Test func manualResetOnAnArmedBreakerIsANoOp() async {
        let breaker = makeBreaker()
        await breaker.manualReset()
        #expect(await breaker.allowsDelivery())
    }

    @Test func aTrippedBreakerSurvivesARestoreAndNeverUnrestores() async {
        let tripped = makeBreaker(threshold: 1)
        await tripped.recordFailure("before relaunch")
        let snapshot = await tripped.persistedState()

        let reloaded = CircuitBreaker(initialState: snapshot)
        #expect(!await reloaded.allowsDelivery())
        // Restore is for the sync-at-init-less composition path, and never
        // un-trips a live breaker.
        await reloaded.restore(CircuitBreaker.PersistedState(tripped: false))
        #expect(!await reloaded.allowsDelivery())
        await reloaded.manualReset()
        #expect(await reloaded.allowsDelivery())
    }
}
