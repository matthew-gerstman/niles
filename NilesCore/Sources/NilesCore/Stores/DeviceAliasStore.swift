import Foundation

/// One user-defined alias over an accessory (or one service of one) —
/// Niles-local metadata for the LLM device map (spec art_nM0AhJg8, W5).
///
/// Aliases are never HomeKit state: they live in Niles's own store and ride
/// the home-graph snapshot as a Niles-local layer, which keeps planning,
/// evidence, and the device map pure over one graph. One alias per target —
/// setting an alias again re-points the same entry, so undo restores the
/// prior text in place rather than stacking entries.
public struct DeviceAlias: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let alias: String
    public let accessoryId: String
    /// Nil aliases the accessory as a whole; a service id narrows to one
    /// service (the multi-gang case the device map's channels render).
    public let serviceId: String?
    public let createdAt: Date

    public init(id: String, alias: String, accessoryId: String, serviceId: String?, createdAt: Date) {
        self.id = id
        self.alias = alias
        self.accessoryId = accessoryId
        self.serviceId = serviceId
        self.createdAt = createdAt
    }
}

/// The on-disk shape of the alias store: the alias table and nothing else.
public struct AliasPersistedState: Codable, Sendable, Equatable {
    public var aliases: [DeviceAlias] = []

    public init(aliases: [DeviceAlias] = []) {
        self.aliases = aliases
    }
}

/// The alias store's JSON file in Application Support — the same
/// write-through, atomic-rename persistence pattern as `ProposalStoreFile`.
public struct AliasStoreFile: Sendable {
    private static let fileName = "alias-store.json"

    private let directory: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    /// - Parameter directory: where the file lives. Nil means Application
    ///   Support/Niles — the same directory as the proposal store; tests
    ///   pass a temp directory.
    public init(directory: URL? = nil) {
        self.directory = directory ?? ProposalStoreFile.defaultDirectory()
    }

    public var fileURL: URL {
        directory.appendingPathComponent(Self.fileName)
    }

    /// A missing file is a first launch. A corrupt one degrades to empty —
    /// aliases are recoverable (the user re-stages them), and the
    /// corruption is logged, never silent.
    public func load() -> AliasPersistedState {
        guard let data = try? Data(contentsOf: fileURL) else { return AliasPersistedState() }
        do {
            return try decoder.decode(AliasPersistedState.self, from: data)
        } catch {
            NSLog("AliasStoreFile: could not decode \(fileURL.lastPathComponent), starting empty: \(error)")
            return AliasPersistedState()
        }
    }

    public func persist(_ state: AliasPersistedState) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoder.encode(state).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("AliasStoreFile: persist failed: \(error)")
        }
    }
}

/// The alias table's owner on device: an actor over the persisted table.
/// The real executor's alias operations apply here (`perform` delegates);
/// the device's snapshot re-injects the table into every graph it builds,
/// so readers — planner, evidence, device map — see one consistent view.
public actor DeviceAliasStore {
    private var aliases: [DeviceAlias]
    private let file: AliasStoreFile?

    /// - Parameters:
    ///   - persistence: nil keeps the table in memory (tests, previews);
    ///     the app passes a file-backed store so aliases survive relaunch.
    ///   - seed: entries to start from when no persistence loads (fixtures).
    public init(persistence: AliasStoreFile? = nil, seed: [DeviceAlias] = []) {
        self.file = persistence
        self.aliases = persistence?.load().aliases ?? seed
    }

    public func aliases() -> [DeviceAlias] {
        aliases
    }

    public func alias(id: String) -> DeviceAlias? {
        aliases.first { $0.id == id }
    }

    /// Upserts the alias for one target: same target keeps its id and gets
    /// the new text. Returns the entry (existing or created).
    @discardableResult
    public func set(
        accessoryId: String, serviceId: String?, alias: String, now: Date = Date()
    ) -> DeviceAlias {
        if let index = aliases.firstIndex(where: { $0.accessoryId == accessoryId && $0.serviceId == serviceId }) {
            let updated = DeviceAlias(
                id: aliases[index].id, alias: alias, accessoryId: accessoryId,
                serviceId: serviceId, createdAt: aliases[index].createdAt
            )
            aliases[index] = updated
            persist()
            return updated
        }
        let entry = DeviceAlias(
            id: Self.newId(existing: aliases.map(\.id)), alias: alias,
            accessoryId: accessoryId, serviceId: serviceId, createdAt: now
        )
        aliases.append(entry)
        persist()
        return entry
    }

    /// Removes one alias by id; an unknown id throws — an undo built against
    /// a stale table must fail loudly, never silently no-op.
    public func remove(aliasId: String) throws {
        guard let index = aliases.firstIndex(where: { $0.id == aliasId }) else {
            throw HomeKitWriteError.objectMissing("No alias with id \(aliasId).")
        }
        aliases.remove(at: index)
        persist()
    }

    private func persist() {
        file?.persist(AliasPersistedState(aliases: aliases))
    }

    private static func newId(existing: [String]) -> String {
        let used = Set(existing)
        var n = 1
        while used.contains("alias-\(n)") { n += 1 }
        return "alias-\(n)"
    }
}
