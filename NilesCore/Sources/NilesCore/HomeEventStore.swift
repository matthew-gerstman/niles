import Foundation

/// The capped, pruned, persisted log of home events (the spec's W4 event
/// store). Greenfield: Niles previously recorded proposal lifecycle only
/// (`ActivityLog`); nothing recorded what the house did.
///
/// Two policies the spec requires and tests pin:
/// - **Cap + prune.** The store holds the newest `capacity` events and
///   prunes the oldest — characteristic changes can be chatty, and an
///   unbounded file growing on a phone is the failure the acceptance
///   criteria name ("an event store that grows unbounded").
/// - **Honest gaps.** Capture is foreground-only, so the store records
///   capture boundaries (`beginCapture` / `endCapture`) and interpolates an
///   explicit gap marker into query results between them. A gap in the log
///   reads as a gap — the same honesty rule as the read-back evidence.
///
/// Persistence follows the in-repo JSON-file precedent (`ActivityLog`): one
/// file rewritten per append stays fast at this scale (the cap bounds the
/// file), and a corrupt file degrades to empty with the corruption logged,
/// never silent.
public actor HomeEventStore {
    /// Newest `capacity` events are kept; older ones are pruned on append.
    public static let capacity = 500
    /// The newest gap markers kept (gaps are rare; the cap is a backstop).
    public static let gapCapacity = 50

    private struct PersistedState: Codable, Sendable {
        var events: [HomeEvent] = []
        var gaps: [HomeEventGap] = []
        /// True while capture is logically running — set by `beginCapture`,
        /// cleared by `endCapture`. On reload while true, the process died
        /// mid-capture: the store opens a conservative gap from its last
        /// recorded event, because anything after it has no capture behind it.
        var captureOpen = false
        var stoppedAt: Date?
    }

    private var events: [HomeEvent] = []
    private var gaps: [HomeEventGap] = []
    private var captureOpen = false
    /// Where an unclosed capture gap began (set by `endCapture`, closed by
    /// `beginCapture`). Never persisted as such — on reload a still-open
    /// capture is converted to a conservative gap from the last event.
    private var pendingGapStart: Date?

    private let directory: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let now: @Sendable () -> Date

    /// - Parameter directory: where the log lives. The app passes nil and
    ///   gets Application Support/Niles; tests pass a temp directory.
    public init(directory: URL? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory ?? Self.defaultDirectory()
        self.now = now
        encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        decoder = JSONDecoder()
        // Reload on init — the log picks up where the last run left off.
        let state = Self.read(directory: self.directory, decoder: decoder)
        events = state.events
        gaps = state.gaps
        captureOpen = state.captureOpen
        pendingGapStart = state.stoppedAt
        if captureOpen {
            // The process died (or was killed) mid-capture. Events between
            // the last recorded one and now are unobserved; mark that.
            pendingGapStart = events.last?.at
        }
    }

    public nonisolated var fileURL: URL {
        directory.appendingPathComponent(Self.fileName)
    }
    private static let fileName = "home-events.json"

    // MARK: - Recording

    /// Appends one observed event, prunes to capacity, and persists. The
    /// delegate observers and the poll diff can both report the same
    /// observation seconds apart — an event identical to the immediately
    /// preceding one within the dedupe window is dropped, so one observation
    /// is one event.
    public func record(_ event: HomeEvent) {
        if let last = events.last, Self.areDuplicates(last, event, within: Self.dedupeWindow) {
            return
        }
        events.append(event)
        if events.count > Self.capacity {
            events.removeFirst(events.count - Self.capacity)
        }
        persist()
    }

    /// Two observations of the same fact this close together are one
    /// observation reported twice, not two facts.
    static let dedupeWindow: TimeInterval = 2.0

    private static func areDuplicates(_ a: HomeEvent, _ b: HomeEvent, within window: TimeInterval) -> Bool {
        guard a.kind == b.kind, abs(b.at.timeIntervalSince(a.at)) <= window else { return false }
        return a.homeId == b.homeId
            && a.accessoryId == b.accessoryId
            && a.characteristic == b.characteristic
            && a.valueDescription == b.valueDescription
            && a.detail == b.detail
    }

    // MARK: - Capture lifecycle (the gap markers)

    /// Capture is (re)running — foregrounded, or the app relaunched. Closes
    /// any open gap. Idempotent.
    public func beginCapture() {
        if let start = pendingGapStart {
            let end = now()
            if end > start {
                gaps.append(HomeEventGap(from: start, to: end))
                if gaps.count > Self.gapCapacity {
                    gaps.removeFirst(gaps.count - Self.gapCapacity)
                }
            }
            pendingGapStart = nil
        }
        captureOpen = true
        persist()
    }

    /// Capture stopped — the app backgrounded or was closed. Opens a gap
    /// that `beginCapture` will close. Idempotent.
    public func endCapture() {
        if pendingGapStart == nil {
            pendingGapStart = now()
            captureOpen = false
            persist()
        }
    }

    // MARK: - Querying

    /// The newest matching entries, newest first, interleaving events and
    /// gap markers by time. Gaps are properties of the log, not of any one
    /// accessory or kind, so they surface under every filter that overlaps
    /// their span.
    public func query(
        accessoryId: String? = nil,
        kind: HomeEvent.Kind? = nil,
        since: Date? = nil,
        limit: Int? = nil
    ) -> [HomeEvent.Entry] {
        let bounded = (limit ?? Self.defaultQueryLimit).clamped(to: 1...Self.capacity)
        let effectiveSince = since ?? pendingGapStart.map { min($0, now()) }

        var entries: [HomeEvent.Entry] = events
            .filter { event in
                (accessoryId == nil || event.accessoryId == accessoryId)
                    && (kind == nil || event.kind == kind)
                    && (effectiveSince == nil || event.at >= effectiveSince!)
            }
            .map(HomeEvent.Entry.event)
        for gap in gaps where effectiveSince == nil || gap.to > effectiveSince! {
            entries.append(.gap(gap))
        }
        return entries
            .sorted { $0.at > $1.at }
            .prefix(bounded)
            .map { $0 }
    }

    /// The default result bound for `get_events` without a limit.
    public static let defaultQueryLimit = 100

    // MARK: - Persistence

    private func persist() {
        let state = PersistedState(events: events, gaps: gaps, captureOpen: captureOpen, stoppedAt: pendingGapStart)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoder.encode(state).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("HomeEventStore: persist failed: \(error)")
        }
    }

    private static func read(directory: URL, decoder: JSONDecoder) -> PersistedState {
        let url = directory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return PersistedState() }
        do {
            return try decoder.decode(PersistedState.self, from: data)
        } catch {
            NSLog("HomeEventStore: could not decode \(url.lastPathComponent), starting empty: \(error)")
            return PersistedState()
        }
    }

    public static func defaultDirectory() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("Niles", isDirectory: true)
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int {
        // Swift.min/Swift.max qualified: inside an extension on Int, the
        // unqualified names resolve to the static `Int.min`/`Int.max`
        // members, not the free functions.
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
