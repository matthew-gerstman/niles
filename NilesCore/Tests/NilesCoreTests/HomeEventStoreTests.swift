import Foundation
import Testing
@testable import NilesCore

/// The W4 event store: cap + prune, honest gap markers, and filter queries.
/// All logic runs against the store itself — no HomeKit — with events fed in
/// the shape `HomeEventDiff` produces.
@Suite struct HomeEventStoreTests {

    private var tempDirectory: URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("niles-event-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func event(
        _ at: Date, kind: HomeEvent.Kind = .characteristicChange,
        accessoryId: String? = "acc-1", value: String? = "1", detail: String? = nil
    ) -> HomeEvent {
        HomeEvent(at: at, kind: kind, accessoryId: accessoryId, valueDescription: value, detail: detail)
    }

    /// A mutable clock box: `@Sendable` closures may not capture a `var`,
    /// so time-traveling tests advance this instead.
    private final class MutableClock: @unchecked Sendable {
        var current: Date
        init(_ current: Date) { self.current = current }
    }

    private var t0: Date { Date(timeIntervalSince1970: 1_800_000_000) }

    // MARK: - Cap and prune

    @Test func storePrunesOldestBeyondCapacity() async {
        let store = HomeEventStore(directory: tempDirectory)
        for n in 0..<(HomeEventStore.capacity + 25) {
            await store.record(event(t0.addingTimeInterval(Double(n)), value: "\(n)"))
        }
        let all = await store.query(limit: HomeEventStore.capacity)
        #expect(all.count == HomeEventStore.capacity)
        // The 25 oldest are gone: the newest event is n = capacity + 24, and
        // the oldest survivor is n = 25.
        guard case .event(let newest)? = all.first else {
            Issue.record("expected a leading event")
            return
        }
        #expect(newest.valueDescription == "\(HomeEventStore.capacity + 24)")
        guard case .event(let oldestSurvivor)? = all.last else {
            Issue.record("expected a trailing event")
            return
        }
        #expect(oldestSurvivor.valueDescription == "25")
    }

    @Test func persistedStoreSurvivesRelaunch() async throws {
        let directory = tempDirectory
        let first = HomeEventStore(directory: directory)
        await first.beginCapture()
        await first.record(event(t0, value: "survives"))
        // No endCapture: the process "died" mid-capture — captureOpen is
        // persisted true, which is what the reload must recover from.

        let reloaded = HomeEventStore(directory: directory, now: { t0.addingTimeInterval(60) })
        // The poll's first refresh begins capture, which closes the gap the
        // dead process left open — from its last recorded event. The injected
        // clock sits after t0 because t0 itself lies in the real future: the
        // `end > start` guard must see a gap that lasts, not one that ends
        // before it began.
        await reloaded.beginCapture()
        let entries = await reloaded.query()
        #expect(entries.count == 2)
        guard case .event(let event)? = entries.first else {
            Issue.record("expected the recorded event to survive")
            return
        }
        #expect(event.valueDescription == "survives")
        // The relaunch ended a capture session that never closed cleanly —
        // the reloaded store carries a conservative gap from the last event.
        #expect(entries.contains { entry in
            if case .gap = entry { return true }
            return false
        })
    }

    // MARK: - Gap markers

    @Test func captureBoundaryProducesAnExplicitGapMarker() async {
        let clock = MutableClock(t0)
        let store = HomeEventStore(directory: tempDirectory) { clock.current }
        await store.beginCapture()
        await store.record(event(t0, value: "before"))

        clock.current = t0.addingTimeInterval(60)
        await store.endCapture()
        clock.current = t0.addingTimeInterval(120)
        await store.beginCapture()
        await store.record(event(t0.addingTimeInterval(121), value: "after"))

        let entries = await store.query()
        #expect(entries.count == 3)
        guard case .gap(let gap)? = entries.first(where: {
            if case .gap = $0 { return true }
            return false
        }) else {
            Issue.record("expected a gap marker between the sessions")
            return
        }
        #expect(gap.from == t0.addingTimeInterval(60))
        #expect(gap.to == t0.addingTimeInterval(120))
        // Newest first: gap sits between "after" and "before".
        #expect(entries.first?.at == t0.addingTimeInterval(121))
    }

    @Test func zeroDurationGapsAreNotRecorded() async {
        let clock = MutableClock(t0)
        let store = HomeEventStore(directory: tempDirectory) { clock.current }
        await store.endCapture()
        await store.beginCapture()
        await store.record(event(t0, value: "1"))

        let entries = await store.query()
        #expect(entries.count == 1)
        #expect(!entries.contains { entry in
            if case .gap = entry { return true }
            return false
        })
    }

    // MARK: - Filters

    @Test func queriesFilterByAccessoryKindAndTime() async {
        let store = HomeEventStore(directory: tempDirectory)
        await store.record(event(t0, accessoryId: "acc-1", value: "lamp"))
        await store.record(event(t0.addingTimeInterval(1), accessoryId: "acc-2", value: "sensor"))
        await store.record(event(t0.addingTimeInterval(2), kind: .reachability, accessoryId: "acc-1", value: nil, detail: "unreachable"))
        await store.record(event(t0.addingTimeInterval(3), kind: .sceneExecution, accessoryId: nil, value: nil, detail: "Goodnight"))

        #expect(await store.query(accessoryId: "acc-1").count == 2)
        #expect(await store.query(kind: .reachability).count == 1)
        #expect(await store.query(kind: .sceneExecution).first?.name == "Goodnight")
        #expect(await store.query(since: t0.addingTimeInterval(2)).count == 2)
        #expect(await store.query(limit: 2).count == 2)
        // Combined filters AND.
        #expect(await store.query(accessoryId: "acc-1", kind: .reachability).count == 1)
    }
}
