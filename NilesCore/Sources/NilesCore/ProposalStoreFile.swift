import Foundation

/// The on-disk shape of the proposal store: every proposal (staged and
/// decided), the execution detail behind staged ones, and the paired revert
/// plans of executed ones. Per-proposal activity history lives separately in
/// the activity log (`ActivityLog`), which the app layer writes through —
/// this file is what the pipeline itself needs to resume.
public struct ProposalPersistedState: Codable, Sendable, Equatable {
    public var proposals: [Proposal] = []
    /// Operations behind each staged proposal — what approval would run.
    /// Staged-only by construction: the store clears an entry the moment a
    /// proposal reaches a terminal state.
    public var operations: [String: [HomeKitOperation]] = [:]
    /// Paired reverts captured at execution time, keyed by proposal id —
    /// what keeps Undo alive across a relaunch.
    public var revertPlans: [String: RevertPlan] = [:]
    /// Execution details kept for executed proposals with write_unconfirmed
    /// evidence (W5) — what a fresh read re-collects. Absent in snapshots
    /// written before reconfirmation existed; decodes as empty.
    public var reconfirmDetails: [String: ReconfirmDetail] = [:]

    public var moveProgress: [String: Int] = [:]
    public var reviewedBatches: [String: [BatchOperation]] = [:]

    private enum CodingKeys: String, CodingKey {
        case proposals, operations, revertPlans, reconfirmDetails, reviewedBatches, moveProgress
    }

    /// Snapshots written before the reconfirm details existed must still
    /// decode — a missing key is "none", never a failed load (a failed load
    /// would silently drop every persisted proposal).
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        proposals = try container.decode([Proposal].self, forKey: .proposals)
        let pending = try container.decode([String: Saved<[HomeKitOperation]>].self, forKey: .operations)
        let reverts = try container.decodeIfPresent([String: Saved<RevertPlan>].self, forKey: .revertPlans) ?? [:]
        let details = try container.decodeIfPresent([String: Saved<ReconfirmDetail>].self, forKey: .reconfirmDetails) ?? [:]
        operations = pending.compactMapValues(\.value)
        revertPlans = reverts.compactMapValues(\.value)
        reconfirmDetails = details.compactMapValues(\.value)
        moveProgress = try container.decodeIfPresent([String: Int].self, forKey: .moveProgress) ?? [:]
        reviewedBatches = try container.decodeIfPresent([String: [BatchOperation]].self, forKey: .reviewedBatches) ?? [:]

        // Withdraw the entire request, including mixed batches. Running just
        // the surviving operations would change what the person reviewed.
        for index in proposals.indices {
            let id = proposals[index].id
            guard let entry = pending[id], entry.value == nil else { continue }
            reviewedBatches[id] = nil
            moveProgress[id] = nil
            if proposals[index].state == .staged {
                proposals[index].state = .denied
                proposals[index].cancellationReason = "Niles no longer supports device aliases."
            }
        }
    }

    // Pre-build-6 files can contain retired operations in a staged list,
    // undo plan or read-back record. Decode the old tags only on failure,
    // keeping history without preserving an executable legacy operation.
    private struct Saved<Value: Decodable>: Decodable {
        let value: Value?

        init(from decoder: Decoder) throws {
            do {
                value = try Value(from: decoder)
            } catch {
                let operations: [LegacyTag]
                if let list = try? [LegacyTag](from: decoder) {
                    operations = list
                } else {
                    let plan = try decoder.container(keyedBy: PlanKey.self)
                    let inverse = try plan.decode([LegacyTag].self, forKey: .operations)
                    let forward = try plan.decodeIfPresent([LegacyTag].self, forKey: .executed) ?? []
                    operations = inverse + forward
                }
                guard operations.contains(where: \.retired) else { throw error }
                value = nil
            }
        }
    }

    private enum PlanKey: CodingKey { case operations, executed }

    private struct LegacyTag: Decodable {
        enum Key: CodingKey { case setAlias, removeAlias }
        let retired: Bool

        init(from decoder: Decoder) throws {
            let tags = try decoder.container(keyedBy: Key.self)
            retired = tags.contains(.setAlias) || tags.contains(.removeAlias)
        }
    }

    /// Memberwise — the custom Codable init suppresses the implicit one.
    public init(
        proposals: [Proposal] = [],
        operations: [String: [HomeKitOperation]] = [:],
        revertPlans: [String: RevertPlan] = [:],
        reviewedBatches: [String: [BatchOperation]] = [:],
        moveProgress: [String: Int] = [:],
        reconfirmDetails: [String: ReconfirmDetail] = [:]
    ) {
        self.proposals = proposals
        self.operations = operations
        self.revertPlans = revertPlans
        self.moveProgress = moveProgress
        self.reviewedBatches = reviewedBatches
        self.reconfirmDetails = reconfirmDetails
    }
}

/// The execution detail a reconfirm needs: the operations an executed
/// proposal ran and the ids its creates returned (W5).
public struct ReconfirmDetail: Codable, Sendable, Equatable {
    public let operations: [HomeKitOperation]
    public let createdIds: [String?]

    public init(operations: [HomeKitOperation], createdIds: [String?]) {
        self.operations = operations
        self.createdIds = createdIds
    }
}

/// The proposal store's JSON file in Application Support. The store loads at
/// init and rewrites the whole file on every mutation batch — encoded to a
/// temp file, then renamed over the destination (`Data`'s `.atomic`) — so a
/// crash mid-write can never leave a half file behind.
public struct ProposalStoreFile: Sendable {
    private static let fileName = "proposal-store.json"

    private let directory: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    /// - Parameter directory: where the file lives. The app passes nil and
    ///   gets Application Support/Niles — the same directory as the activity
    ///   log; tests and fixtures pass a temp directory.
    public init(directory: URL? = nil) {
        self.directory = directory ?? Self.defaultDirectory()
        encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        decoder = JSONDecoder()
    }

    /// Pure over immutable state (`directory` is a let), so callable from
    /// anywhere — including `ProposalStore`'s nonisolated init.
    public var fileURL: URL {
        directory.appendingPathComponent(Self.fileName)
    }

    public static func defaultDirectory() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("Niles", isDirectory: true)
    }

    /// A missing file is a first launch. A corrupt one degrades to empty —
    /// proposal state is recoverable (an agent re-stages), and the
    /// corruption is logged, never silent.
    public func load() -> ProposalPersistedState {
        guard let data = try? Data(contentsOf: fileURL) else { return ProposalPersistedState() }
        do {
            return try decoder.decode(ProposalPersistedState.self, from: data)
        } catch {
            NSLog("ProposalStoreFile: could not decode \(fileURL.lastPathComponent), starting empty: \(error)")
            return ProposalPersistedState()
        }
    }

    /// Write-through persistence. A failure is surfaced but never thrown —
    /// the in-memory store stays authoritative for the session, and a
    /// persistence problem must not take a decision down with it.
    @discardableResult
    public func persist(_ state: ProposalPersistedState) -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoder.encode(state).write(to: fileURL, options: .atomic)
            return true
        } catch {
            NSLog("ProposalStoreFile: persist failed: \(error)")
            return false
        }
    }
}
