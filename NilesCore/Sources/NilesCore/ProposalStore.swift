import Foundation

/// Errors raised along the proposal pipeline. Every case is reportable to the
/// agent in-band; validation failures carry per-action details.
public enum ProposalStoreError: Error, Equatable, Sendable {
    case unknownTool(String)
    case invalidArguments(String)
    case validationFailed([String])
    case proposalNotFound(String)
    case proposalNotPending(id: String, state: ProposalState)
    case homeReadFailed(String)
    /// The executed record has no paired revert — an operation without a
    /// meaningful inverse (scene execution), a proposal that never executed,
    /// or one already undone.
    case notRevertable(id: String)
    /// The home has diverged from what execution produced, so the paired
    /// revert can no longer be applied safely. The divergences name what
    /// moved; nothing was changed.
    case undoConflict(id: String, divergences: [ProposalEvidence])
}

/// The staging, approval, and expiry machine at the heart of the spec.
///
/// Agents stage through `stage(tool:arguments:)`; every accepted request
/// becomes exactly one proposal — planning collapses a declarative request to
/// minimal operations and one review card. Nothing here or in any write tool
/// touches HomeKit until `approve(id:)` runs the staged operations, and
/// denied or expired proposals never run anything.
///
/// Expiry is lazy: the store only exists while the app is foregrounded, so
/// there is no timer to run — every read and decision first sweeps staged
/// proposals whose 24-hour TTL has passed into `.expired`.
public actor ProposalStore {
    /// Plans one write-tool request against the current graph. Throws
    /// `ProposalStoreError.validationFailed` before any proposal exists.
    /// Arguments are domain-typed — MCP clients' wire arguments decode at
    /// the registry boundary, and app-layer callers build these directly
    /// (cleanup W1).
    public typealias PlanFunction = @Sendable (String, [String: ToolArgument]?, HomeGraph) throws -> Plan

    /// The writing service this store executes approved operations against —
    /// also the read surface for in-band tools, so one service is the single
    /// authority for what the graph looks like before and after approval.
    public let homeKit: any HomeKitWriting
    /// The home event log, handed to read models that need it (the server
    /// factory builds `get_events`' registry from it). Read-only here — the
    /// store never stages an event, only configuration.
    public let eventStore: HomeEventStore?
    /// The webhook credential store — staged webhook writes save tokens
    /// here; tokens never enter plans, proposals, or persistence.
    private let webhookTokens: (any WebhookTokenStoring)?
    private let planWith: PlanFunction
    private let configurationOnly: Bool
    private let now: @Sendable () -> Date
    private let lifetime: TimeInterval

    /// Oldest first; `proposals()` renders newest first, like the mockup queue.
    private var proposals: [Proposal] = []
    private let updates = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    public nonisolated var changes: AsyncStream<Void> { updates.stream }
    public var undoableIDs: Set<String> {
        Set(revertPlans.compactMap { id, plan in
            configurationOnly && plan.operations.contains(where: \.controlsDevice) ? nil : id
        })
    }

    private func checkPolicy(_ operations: [HomeKitOperation]) throws {
        if configurationOnly && operations.contains(where: \.controlsDevice) {
            throw ProposalStoreError.invalidArguments("Niles only configures Apple Home. Use Home to control devices or run a scene.")
        }
    }

    public private(set) var moveProgress: [String: Int] = [:]

    private func checkpointMove(id: String, completed: Int) -> Bool {
        moveProgress[id] = completed
        return persistSnapshot()
    }

    private var reviewedBatches: [String: [BatchOperation]] = [:]
    public var resumableIDs: Set<String> {
        Set(proposals.compactMap { item in
            guard item.state == .failed, let members = reviewedBatches[item.id],
                  members.count == item.evidence.count,
                  item.evidence.contains(where: { $0.verification == .writeFailed }) else { return nil }
            return item.id
        })
    }

    /// Never replay the applied prefix. The suffix is planned against the current graph
    /// and becomes a new request requiring its own decision.
    public func reviewRemaining(id: String) async throws -> Proposal {
        guard resumableIDs.contains(id), let members = reviewedBatches[id],
              let item = proposals.first(where: { $0.id == id }),
              let failed = item.evidence.firstIndex(where: { $0.verification == .writeFailed }) else {
            throw ProposalStoreError.invalidArguments("No changes left to review.")
        }
        let request = try await stageBatch(Array(members[failed...]))
        reviewedBatches[id] = nil
        persistSnapshot()
        return request
    }
    /// The most operations one `stage_batch` call may stage — beyond this
    /// the review card stops being one legible decision, and the error names
    /// the limit instead of staging a card nobody reads.
    public static let batchLimit = 100
    /// The operations behind each staged proposal — the execution detail the
    /// envelope intentionally omits. Cleared once terminal.
    private var operations: [String: [HomeKitOperation]] = [:]
    /// The paired revert captured at execution time for each executed
    /// proposal that can be undone. Persisted alongside the proposals, so
    /// undo survives a relaunch.
    private var revertPlans: [String: RevertPlan] = [:]
    /// The execution detail kept for executed proposals whose evidence has
    /// write_unconfirmed entries (W5) — what a fresh read (reconfirm) needs
    /// to re-collect and promote. Dropped once no unconfirmed entry remains.
    private var reconfirmDetails: [String: ReconfirmDetail] = [:]

    /// Write-through persistence for the store's state. Nil keeps everything
    /// in-memory — tests, previews, and the pipeline's own unit seams.
    private let persistence: ProposalStoreFile?
    /// Staged proposals the load-time sweep expired. The app layer takes
    /// them once to record their activity events — the poll diff never saw
    /// the expiry, it happened while the app was dead.
    private var expiredAtLoad: [Proposal] = []
    /// The one launch-time revalidation pass over reloaded staged proposals.
    private var hasRevalidated = false

    /// Decision serialization: one decision's HomeKit operations and its
    /// read-back run as a unit, and the next decision (including a second
    /// tap on another card) waits its turn. Without this, actor reentrancy
    /// lets a later decision execute between an earlier decision's
    /// operations and its read-back snapshot — device QA F3: approving a
    /// zone delete while a zone-membership move was mid-execution made the
    /// move's read-back report "Zone not found after execution" for a zone
    /// the move had successfully joined.
    private var isDeciding = false
    private var decisionWaiters: [CheckedContinuation<Void, Never>] = []

    /// Approved webhook deletions whose Keychain token still needs removing
    /// (proposalId -> token key). In-memory by intent: an orphaned Keychain
    /// entry for a deleted webhook is inert — nothing reads it — while a
    /// new field on the persisted state would break decoding of files the
    /// previous release wrote.
    private var webhookTokenDeletions: [String: String] = [:]

    /// Enters the decision critical section, waiting fairly behind any
    /// decision already running. Ownership passes at resume: the waiter
    /// returns with `isDeciding` still true, so no third decision can
    /// steal the gate between handoffs.
    private func beginDecision() async {
        if isDeciding {
            await withCheckedContinuation { decisionWaiters.append($0) }
            return
        }
        isDeciding = true
    }

    private func endDecision() {
        if !decisionWaiters.isEmpty {
            decisionWaiters.removeFirst().resume()
        } else {
            isDeciding = false
        }
    }

    public init(
        homeKit: any HomeKitWriting,
        planWith: @escaping PlanFunction,
        now: @escaping @Sendable () -> Date = { Date() },
        lifetime: TimeInterval = 24 * 60 * 60,
        persistence: ProposalStoreFile? = nil,
        eventStore: HomeEventStore? = nil,
        webhookTokens: (any WebhookTokenStoring)? = nil, configurationOnly: Bool = false
    ) {
        self.homeKit = homeKit
        self.configurationOnly = configurationOnly
        self.planWith = planWith
        self.now = now
        self.lifetime = lifetime
        self.persistence = persistence
        self.eventStore = eventStore
        self.webhookTokens = webhookTokens
        // Load before the first actor method can run: the disk read makes
        // no HomeKit call, and staged/decided history must be in place
        // before the server accepts a staging or decision call. The expiry
        // sweep runs here too — a proposal staged before a relaunch that is
        // already past its TTL comes back expired, stamped with this
        // sweep's instant (the app layer records its activity event).
        if let persistence {
            var state = persistence.load()
            let current = now()
            var expired: [Proposal] = []
            for index in state.proposals.indices
            where state.proposals[index].state == .staged
                && state.proposals[index].expiresAt <= current {
                state.proposals[index].state = .expired
                expired.append(state.proposals[index])
            }
            // A crash may have happened on either side of a HomeKit callback.
            // Never turn an interrupted approval back into a runnable request.
            var interrupted = false
            for index in state.proposals.indices where state.proposals[index].state == .approved {
                state.proposals[index].state = .failed
                state.proposals[index].error = "Niles closed while applying this change. Check Apple Home before trying again."
                let id = state.proposals[index].id
                state.operations[id] = nil
                state.reviewedBatches[id] = nil
                state.revertPlans[id] = state.revertPlans[id]?.movePrefix(state.moveProgress[id] ?? 0)
                state.moveProgress[id] = nil
                interrupted = true
            }
            // Retire pending device commands from older Mac versions without
            // executing them. Keep the request IDs and history available to clients.
            var retired = false
            if configurationOnly {
                for index in state.proposals.indices where state.proposals[index].state == .staged {
                    let id = state.proposals[index].id
                    guard state.operations[id]?.contains(where: \.controlsDevice) == true else { continue }
                    state.proposals[index].state = .denied
                    state.proposals[index].cancellationReason = "Niles only configures Apple Home."
                    state.operations[id] = nil
                    state.reviewedBatches[id] = nil
                    retired = true
                }
            }
            if interrupted || retired || !expired.isEmpty {
                persistence.persist(state)
            }
            proposals = state.proposals
            operations = state.operations
            reviewedBatches = state.reviewedBatches
            revertPlans = state.revertPlans
            reconfirmDetails = state.reconfirmDetails
            expiredAtLoad = expired
        }
    }

    // MARK: - Staging

    /// Plans and stores one proposal for a write-tool call. Invalid requests
    /// throw before a proposal exists — the human never sees them.
    public func stage(tool: String, arguments: [String: ToolArgument]?) async throws -> Proposal {
        // Webhook configuration is its own staged resource (W4): routed
        // here before planning because its token argument must be saved to
        // the credential store and NEVER reach a plan, a card, or disk.
        if let call = try WebhookPlanning.parseCall(tool: tool, arguments: arguments) {
            return try await stageWebhook(call: call)
        }
        // Undo is a resource (create(.undo, proposalId)) whose plan is the
        // executed proposal's stored RevertPlan — the pure planner cannot
        // build it, so the store routes it here before the generic path. A
        // kind-undo call without a proposal id falls through and fails with
        // the planner's precise missing-argument error.
        if let undoId = ResourceRegistry.undoResourceId(tool: tool, arguments: arguments) {
            return try await stageUndo(proposalId: undoId)
        }
        if let batch = try ResourceRegistry.batchMembers(tool: tool, arguments: arguments) {
            return try await stageBatch(batch)
        }
        let graph: HomeGraph
        do {
            graph = try await planningSnapshot([BatchOperation(tool: tool, arguments: arguments)])
        } catch {
            throw ProposalStoreError.homeReadFailed(String(describing: error))
        }
        let plan = try planWith(tool, arguments, graph)
        try checkPolicy(plan.operations)
        return stage(plan: plan, requests: [BatchOperation(tool: tool, arguments: arguments)])
    }

    private func planningSnapshot(_ requests: [BatchOperation]) async throws -> HomeGraph {
        guard !requests.contains(where: { request in
            WebhookPlanning.isWebhookTool(request.tool) || request.arguments?["kind"]?.stringValue?.lowercased() == "webhook"
                || request.arguments?.keys.contains(where: { $0.lowercased() == "token" }) == true
        }) else {
            throw ProposalStoreError.invalidArguments("Webhook credentials cannot be included in a home change.")
        }
        let ids = Set(requests.compactMap { request -> String? in
            guard request.tool == "write_characteristic",
                  case .string(let id) = request.arguments?["accessoryId"] else { return nil }
            return id
        })
        return try await ids.isEmpty ? homeKit.configuration() : homeKit.snapshot(accessoryIDs: ids)
    }

    /// Stores an already-planned change as one proposal. Retrying a request
    /// whose plan matches a pending proposal returns that proposal unchanged
    /// (the spec's dedupe) instead of stacking duplicate cards.
    @discardableResult
    public func stage(plan: Plan) -> Proposal {
        stage(plan: plan, expiresAt: now().addingTimeInterval(lifetime))
    }

    /// Fixture seam for launch-argument QA: stages with an explicit expiry
    /// instant, so a fixture can seed a proposal that is staged on disk but
    /// already past its TTL when the app relaunches — exactly what the
    /// load-time sweep exists for. Normal staging computes the expiry from
    /// the store's lifetime.
    @discardableResult
    public func stage(plan: Plan, expiresAt: Date) -> Proposal {
        stage(plan: plan, expiresAt: expiresAt, requests: [])
    }

    private func stage(plan: Plan, expiresAt: Date? = nil, requests: [BatchOperation]) -> Proposal {
        expireSweep()
        if let pending = pendingMatch(of: plan) { return pending }

        var proposal = Proposal(
            id: Self.newId(),
            tool: plan.tool,
            title: plan.title,
            summary: plan.summary,
            isDestructive: plan.isDestructive,
            entries: plan.entries,
            card: plan.card,
            validation: plan.validation,
            createdAt: now(),
            expiresAt: expiresAt ?? now().addingTimeInterval(lifetime)
        )
        if !requests.isEmpty { reviewedBatches[proposal.id] = requests }
        proposal.clientName = MCPGateway.submittingClient.map { String($0.prefix(64)) }
        proposals.append(proposal)
        operations[proposal.id] = plan.operations
        persistSnapshot()
        return proposal
    }

    /// Stages many write-tool operations as ONE proposal — one review card,
    /// one notification, one approval (Blueprint art_iN2CYQKa). Every member
    /// names a staged write tool with its normal arguments, and every member
    /// plans against a single graph snapshot through the same per-tool
    /// planning the individual tools call.
    ///
    /// All-or-nothing planning: every member plans before anything stages.
    /// Any failure — unknown object, bad value, unknown tool — rejects the
    /// whole batch with per-entry errors and no proposal exists, matching
    /// `stage(tool:arguments:)`'s eager validation. Members carrying
    /// `set_trigger_state` are rejected outright: enabling or disarming an
    /// automation is always its own proposal and its own approval (the
    /// create/arm firewall). Approval runs the merged operations in order
    /// through the ordinary forward-only executor; a partial failure records
    /// which applied. Dedupe and persistence ride `stage(plan:)` unchanged.
    public func stageBatch(_ operations: [BatchOperation]) async throws -> Proposal {
        guard !operations.isEmpty else {
            throw ProposalStoreError.invalidArguments(
                "stage_batch requires at least one operation — an empty batch stages nothing."
            )
        }
        guard operations.count <= Self.batchLimit else {
            throw ProposalStoreError.invalidArguments(
                "A batch is limited to \(Self.batchLimit) operations (got \(operations.count)) — split the request into batches of \(Self.batchLimit) or fewer."
            )
        }
        if let armIndex = operations.firstIndex(where: { $0.tool == "set_trigger_state" }) {
            throw ProposalStoreError.validationFailed([
                "Operation \(armIndex + 1) (set_trigger_state) is not a valid batch member — enabling or disarming an automation is always its own proposal and its own approval (the create/arm firewall). Stage it separately."
            ])
        }
        // migrate_actions (W3): the apply rewrites several scenes and
        // triggers as ONE proposal already — nesting it in a batch would
        // multiply the cards its own card summarizes. The read-only
        // planning step is refused by the planner itself (a read in a
        // batch is a category error).
        if let migrationIndex = operations.firstIndex(where: { $0.tool == "migrate_actions" }) {
            throw ProposalStoreError.validationFailed([
                "Operation \(migrationIndex + 1) (migrate_actions) is not a valid batch member — its apply is already one proposal covering every reference; the read-only plan (apply omitted) stages nothing. Call it on its own."
            ])
        }
        let graph: HomeGraph
        do {
            graph = try await planningSnapshot(operations)
        } catch {
            throw ProposalStoreError.homeReadFailed(String(describing: error))
        }
        var plans: [Plan] = []
        plans.reserveCapacity(operations.count)
        var failures: [String] = []
        for (index, operation) in operations.enumerated() {
            do {
                plans.append(try planWith(operation.tool, operation.arguments, graph))
            } catch {
                failures.append("Operation \(index + 1) (\(operation.tool)): \(Self.planningFailureMessage(error))")
            }
        }
        guard failures.isEmpty else {
            throw ProposalStoreError.validationFailed(failures)
        }
        var moved = Set<String>()
        for operation in plans.flatMap(\.operations) {
            if case .assignAccessoryToRoom(_, let id, _) = operation, !moved.insert(id).inserted {
                throw ProposalStoreError.invalidArguments("A device may only be moved once per request.")
            }
        }
        let merged = Self.merge(plans)
        try checkPolicy(merged.operations)
        return stage(plan: merged, requests: operations)
    }

    // MARK: - Webhook configuration (W4)

    /// Stages a webhook configuration write. Routed before the generic
    /// planning path because the token argument — if any — must be saved to
    /// the credential store and must NEVER reach a plan, a card, or disk:
    /// the review card shows the token's presence, never its value.
    ///
    /// The token is keyed by endpoint, so a retry that stacks a duplicate
    /// card (webhook plans carry a fresh id each time, so dedupe cannot
    /// match them) re-saves the same secret under the same key — no orphan.
    @discardableResult
    public func stageWebhook(call: WebhookCall) async throws -> Proposal {
        let existing = await homeKit.webhookConfigurations()
        let current = now()

        func planned(_ body: () throws -> Plan) throws -> Proposal {
            do {
                return stage(plan: try body())
            } catch let error as WebhookPlanning.PlanningError {
                throw ProposalStoreError.invalidArguments(error.message)
            }
        }

        switch call.kind {
        case .create:
            guard let urlText = call.url, !urlText.isEmpty else {
                throw ProposalStoreError.invalidArguments("Missing required argument “url”.")
            }
            let endpoint = try Self.mapPlanning { try WebhookPlanning.parseURL(urlText) }
            var tokenConfigured = false
            if let token = call.token, !token.isEmpty {
                try Self.requireTokenStore(webhookTokens)
                webhookTokens!.saveToken(token, for: webhookTokenKey(for: endpoint))
                tokenConfigured = true
            }
            return try planned {
                try WebhookPlanning.planCreate(
                    url: urlText, eventTypes: call.eventTypes ?? [],
                    accessoryId: call.accessoryId, tokenConfigured: tokenConfigured,
                    configId: Self.newWebhookId(), now: current
                )
            }

        case .update:
            guard let id = call.webhookId, !id.isEmpty else {
                throw ProposalStoreError.invalidArguments("Missing required argument “webhookId”.")
            }
            // Resolve the endpoint the token keys against BEFORE planning,
            // so the new token (if any) lands under the URL the card shows.
            guard let currentConfig = existing.first(where: { $0.id == id }) else {
                throw ProposalStoreError.invalidArguments(
                    WebhookPlanning.PlanningError.unknownWebhook(id).message
                )
            }
            let endpoint: URL
            if let urlText = call.url, !urlText.isEmpty {
                endpoint = try Self.mapPlanning { try WebhookPlanning.parseURL(urlText) }
            } else {
                endpoint = currentConfig.url
            }
            var tokenConfigured: Bool
            if let token = call.token, !token.isEmpty {
                try Self.requireTokenStore(webhookTokens)
                webhookTokens!.saveToken(token, for: webhookTokenKey(for: endpoint))
                tokenConfigured = true
            } else {
                tokenConfigured = webhookTokens?.token(for: webhookTokenKey(for: endpoint)) != nil
            }
            return try planned {
                try WebhookPlanning.planUpdate(
                    id: id, url: call.url, eventTypes: call.eventTypes,
                    accessoryId: call.accessoryId, tokenConfigured: tokenConfigured,
                    existing: existing, now: current
                )
            }

        case .delete:
            guard let id = call.webhookId, !id.isEmpty else {
                throw ProposalStoreError.invalidArguments("Missing required argument “webhookId”.")
            }
            let proposal = try planned {
                try WebhookPlanning.planDelete(id: id, existing: existing)
            }
            // On approval the executor drops the configuration; the token
            // goes with it (see `approve`). Keyed by the endpoint being
            // deleted — known now, at staging.
            if let config = existing.first(where: { $0.id == id }) {
                webhookTokenDeletions[proposal.id] = webhookTokenKey(for: config.url)
            }
            return proposal
        }
    }

    private static func mapPlanning<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as WebhookPlanning.PlanningError {
            throw ProposalStoreError.invalidArguments(error.message)
        }
    }

    private static func requireTokenStore(_ tokens: (any WebhookTokenStoring)?) throws {
        guard tokens != nil else {
            throw ProposalStoreError.invalidArguments(
                "Webhook tokens cannot be stored — no credential store is wired into this instance. Stage the webhook without a token (deliveries will be unsigned)."
            )
        }
    }

    /// `wh_` + 8 hex characters, e.g. `wh_8f2a01b3`.
    static func newWebhookId() -> String {
        let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return "wh_\(hex.prefix(8))"
    }

    // MARK: - Reading

    /// All proposals, newest first. Terminal proposals stay listed: the
    /// approvals screen shows history and evidence alongside the queue.
    public func allProposals() -> [Proposal] {
        expireSweep()
        return proposals.reversed()
    }

    /// One proposal by id; throws `proposalNotFound` for unknown ids.
    public func proposal(id: String) throws -> Proposal {
        expireSweep()
        guard let proposal = proposals.first(where: { $0.id == id }) else {
            throw ProposalStoreError.proposalNotFound(id)
        }
        return proposal
    }

    // MARK: - Human decision

    /// Approves and executes. The staged operations run in order against
    /// HomeKit; afterwards a fresh graph is read back and evidence attached.
    ///
    /// HomeKit operations are not transactional (spec risk: "all-or-nothing
    /// by explicit policy"). Niles' policy is forward-only: a mid-list
    /// failure marks the proposal `.failed`, records the HomeKit error, and
    /// reads back whatever did apply so the human and the agent see the same
    /// story. Rejected-at-approval failures leave the home untouched.
    ///
    /// `memberRestore` is revert-only: the members returned to an object
    /// this execution re-creates, applied against the fresh id the re-create
    /// returns, inside the same forward-only run and read back by the same
    /// evidence.
    public func approve(id: String, memberRestore: MemberRestore? = nil) async throws -> Proposal {
        await beginDecision()
        defer { endDecision() }
        let pending = try proposal(id: id)
        guard pending.state == .staged else {
            throw ProposalStoreError.proposalNotPending(id: id, state: pending.state)
        }
        // A revert proposal approved from the queue — the agent-facing
        // staged undo — takes the original plan's member restore (members
        // of objects this execution re-creates) and re-runs its conflict
        // check: the home may have diverged between staging and approval,
        // and a revert that would not be safe refuses here, applying
        // nothing and leaving the proposal staged.
        var memberRestore = memberRestore
        var undoesProposal: String?
        if let original = proposals.first(where: { $0.id == id })?.revertsProposalId {
            undoesProposal = original
            if memberRestore == nil {
                memberRestore = revertPlans[original]?.memberRestore
            }
            guard let plan = revertPlans[original] else { throw ProposalStoreError.notRevertable(id: original) }
            let current = try await homeKit.reviewSnapshot(for: plan.operations)
            let divergences = plan.conflicts(in: current)
            guard divergences.isEmpty else {
                throw ProposalStoreError.undoConflict(id: id, divergences: divergences)
            }
        }
        let planned = operations[id] ?? []
        try checkPolicy(planned)
        let preGraph = try await homeKit.reviewSnapshot(for: planned)
        if let members = reviewedBatches[id] {
            let plans = try members.map { try planWith($0.tool, $0.arguments, preGraph) }
            let reviewed = pending.tool == Self.batchToolName ? Self.merge(plans) : plans[0]
            // A preceding rename can change the label on an otherwise identical
            // scene action. Show the new label, but never apply it on this click.
            if reviewed.card != pending.card, reviewed.operations == planned,
               reviewed.entries == pending.entries, reviewed.title == pending.title,
               planned.count == 1, case .addActionSet = planned.first,
               let index = proposals.firstIndex(where: { $0.id == id && $0.state == .staged }) {
                proposals[index].card = reviewed.card
                persistSnapshot()
                throw ProposalStoreError.invalidArguments(
                    "The scene details changed. Review the updated actions before approving again."
                )
            }
            guard reviewed.operations == operations[id], reviewed.entries == pending.entries,
                  reviewed.card == pending.card else {
                throw ProposalStoreError.invalidArguments("The home changed after review. Request a new plan.")
            }
        }
        // Save the original room IDs before the first move. The cursor is
        // advanced only after HomeKit accepts each individual operation.
        let moving = !planned.isEmpty && planned.allSatisfy { operation in
            if case .assignAccessoryToRoom = operation { return true }
            return false
        }
        if moving && undoesProposal == nil {
            guard let inverse = RevertPlanBuilder.plan(
                operations: planned, createdIds: Array(repeating: nil, count: planned.count),
                preGraph: preGraph, postGraph: preGraph
            ) else { throw ProposalStoreError.invalidArguments("Could not save original rooms. No devices moved.") }
            revertPlans[id] = inverse
        }
        var postGraph: HomeGraph?
        var executedOperations: [HomeKitOperation] = []
        var recordedCreatedIds: [String?] = []
        let approved = try await decide(id: id, to: .approved) { [homeKit] proposal, operations in
            executedOperations = operations
            var updated = proposal
            // perform returns the created object's id per operation. Threading
            // those ids into evidence collection matches created rooms,
            // scenes, groups, and triggers by id — name matching is only the
            // fallback — so a same-named pre-existing object cannot
            // false-confirm a creation.
            var createdIds = [String?](repeating: nil, count: operations.count)
            var allOperations = operations
            // Per-entry applied marker: true the moment an entry's perform
            // returns. Graph-only evidence cannot tell executed from
            // never-attempted, so a forward-only abort stamps every entry
            // after the first unrun one as not-run instead of letting its
            // read-back read confirmed (Duo QA: identifies in an aborted
            // batch showed "✓ confirmed" without ever running).
            var ranFlags = [Bool](repeating: false, count: operations.count)
            var failureMessage: String?
            do {
                for (index, operation) in operations.enumerated() {
                    do {
                        createdIds[index] = try await homeKit.perform(operation)
                        ranFlags[index] = true
                        if moving && undoesProposal == nil && operations.count > 1 {
                            guard checkpointMove(id: id, completed: index + 1) else {
                                throw ProposalStoreError.invalidArguments("Could not save room changes. Stopped moving devices.")
                            }
                        }
                    } catch {
                        failureMessage = HomeKitErrorNarrative.describe(error)
                        throw error
                    }
                }
                if let restore = memberRestore, let createdId = createdIds.compactMap({ $0 }).first {
                    let restoreOperations = restore.operations(createdId: createdId)
                    var restoreFlags = [Bool](repeating: false, count: restoreOperations.count)
                    for (index, restoreOperation) in restoreOperations.enumerated() {
                        do {
                            _ = try await homeKit.perform(restoreOperation)
                            restoreFlags[index] = true
                        } catch {
                            failureMessage = HomeKitErrorNarrative.describe(error)
                            throw error
                        }
                    }
                    // The restore rides in the same execution and the same
                    // read-back: each member's return is confirmed like any
                    // other operation.
                    allOperations += restoreOperations
                    createdIds += [String?](repeating: nil, count: restoreOperations.count)
                    ranFlags += restoreFlags
                }
                postGraph = try? await homeKit.reviewSnapshot(for: allOperations)
                if let fresh = postGraph {
                    let webhooksAfter = await homeKit.webhookConfigurations()
                    updated.evidence = ProposalEvidenceCollector.collect(
                        operations: allOperations, createdIds: createdIds, graph: fresh,
                        ranFlags: ranFlags, failureMessage: failureMessage, webhooks: webhooksAfter
                    )
                } else {
                    // The write was accepted but no confirming read came
                    // back in window — every ran entry is write_unconfirmed
                    // (W5): never success, and the applied badge stays
                    // blocked until a fresh read verifies it.
                    updated.evidence = Self.unconfirmedEvidence(
                        operations: allOperations, ranFlags: ranFlags
                    )
                }
                updated.state = .executed
                if updated.evidence.contains(where: { !$0.notRun && $0.verification == .writeUnconfirmed }) {
                    reconfirmDetails[updated.id] = ReconfirmDetail(
                        operations: allOperations, createdIds: createdIds
                    )
                }
            } catch {
                // The HomeKit failure is recorded verbatim; evidence from
                // whatever did apply is still read back so the human and the
                // agent see the same story — with every unreached entry
                // marked not-run rather than confirmed off the graph alone.
                // If even the read-back fails, the ran entries are still
                // never confirmed: write_unconfirmed with the story on the
                // row. Empty evidence is itself the honest observation.
                postGraph = try? await homeKit.reviewSnapshot(for: allOperations)
                if let fresh = postGraph {
                    let webhooksAfter = await homeKit.webhookConfigurations()
                    updated.evidence = ProposalEvidenceCollector.collect(
                        operations: allOperations, createdIds: createdIds, graph: fresh,
                        ranFlags: ranFlags, failureMessage: failureMessage, webhooks: webhooksAfter
                    )
                } else {
                    updated.evidence = Self.unconfirmedEvidence(
                        operations: allOperations, ranFlags: ranFlags
                    )
                }
                updated.error = HomeKitErrorNarrative.describe(error)
                updated.state = .failed
            }
            recordedCreatedIds = createdIds
            return updated
        }
        // An approved webhook deletion removes its delivery token with it —
        // the deletion ledger was set at staging (staged proposals carry no
        // token; deleting the config without deleting the secret would
        // leave a live credential pointing at nothing).
        if approved.state == .executed, let tokenKey = webhookTokenDeletions.removeValue(forKey: id) {
            webhookTokens?.deleteToken(for: tokenKey)
        }
        if approved.state == .executed, let original = undoesProposal {
            revertPlans[original] = nil
            reviewedBatches[original] = nil
            persistSnapshot()
        } else if undoesProposal == nil {
            // With moves, each verified step has one independent inverse.
            // A partial result must never offer to undo the skipped suffix.
            let count = moving ? approved.evidence.prefix(while: \.confirmed).count
                : (approved.state == .executed ? executedOperations.count : 0)
            if count > 0, let postGraph {
                revertPlans[id] = RevertPlanBuilder.plan(
                    operations: Array(executedOperations.prefix(count)),
                    createdIds: Array(recordedCreatedIds.prefix(count)),
                    preGraph: preGraph, postGraph: postGraph
                )
            } else {
                revertPlans[id] = nil
            }
            moveProgress[id] = nil
            persistSnapshot()
        }
        return approved
    }

    /// Denies a staged proposal. Nothing ever executes — matching the
    /// HomeKitSync rule the spec adopts — and denial is terminal.
    @discardableResult
    public func deny(id: String) async throws -> Proposal {
        await beginDecision()
        defer { endDecision() }
        return try await decide(id: id, to: .denied) { proposal, _ in proposal }
    }

    /// Withdrawal uses the existing terminal denial state for older clients.
    /// It competes with approval under the same lock and never executes a write.
    public func cancel(id: String) async throws -> Proposal {
        await beginDecision()
        defer { endDecision() }
        let request = try proposal(id: id)
        if request.cancellationReason != nil { return request }
        guard request.state == .staged else {
            throw ProposalStoreError.proposalNotPending(id: id, state: request.state)
        }
        return try await decide(id: id, to: .denied) { request, _ in
            var canceled = request
            canceled.cancellationReason = "Withdrawn by a local agent."
            return canceled
        }
    }

    // MARK: - Reconfirm (W5)

    /// A fresh read over an executed proposal whose evidence holds
    /// write_unconfirmed entries: re-collects against the current graph and
    /// promotes unconfirmed → verified when the read now agrees. Promote
    /// only — a re-read never demotes a verified entry (the home may have
    /// legitimately moved on since). Not applicable states (staged, failed,
    /// nothing unconfirmed, no execution detail) return the proposal
    /// unchanged; a confirming read that still fails returns it unconfirmed.
    ///
    /// `get_proposal` runs this before answering, so the agent's poll IS
    /// the fresh read the vocabulary asks for.
    @discardableResult
    public func reconfirm(id: String) async throws -> Proposal {
        guard
            var proposal = proposals.first(where: { $0.id == id }),
            proposal.state == .executed,
            let detail = reconfirmDetails[id],
            proposal.evidence.contains(where: { !$0.notRun && $0.verification == .writeUnconfirmed })
        else {
            return try self.proposal(id: id)
        }
        guard let fresh = try? await homeKit.reviewSnapshot(for: detail.operations) else {
            // Still no confirming read — the unconfirmed entries stand.
            return proposal
        }
        let flags = [Bool](repeating: true, count: detail.operations.count)
        let reCollected = ProposalEvidenceCollector.collect(
            operations: detail.operations, createdIds: detail.createdIds, graph: fresh,
            ranFlags: flags
        )
        proposal.evidence = zip(proposal.evidence, reCollected).map { old, new in
            guard old.verification == .writeUnconfirmed, new.verification == .verified else {
                return old
            }
            return ProposalEvidence(
                claim: old.claim,
                observed: "\(new.observed) — confirmed by a fresh read",
                verification: .verified
            )
        }
        if !proposal.evidence.contains(where: { $0.verification == .writeUnconfirmed }) {
            reconfirmDetails[id] = nil
        }
        if let index = proposals.firstIndex(where: { $0.id == id }) {
            proposals[index] = proposal
        }
        persistSnapshot()
        return proposal
    }

    /// Evidence for writes HomeKit accepted but no read-back could confirm
    /// (the post-execution snapshot failed): one unconfirmed entry per ran
    /// operation, not-run entries preserved, and never a confirmed one.
    private static func unconfirmedEvidence(
        operations: [HomeKitOperation], ranFlags: [Bool]
    ) -> [ProposalEvidence] {
        operations.enumerated().map { index, operation in
            guard ranFlags.count == operations.count ? ranFlags[index] : false else {
                return ProposalEvidence(
                    claim: Self.subjectName(of: operation, at: index),
                    observed: "Not run — the batch aborted before this entry was ever attempted.",
                    verification: .notRun
                )
            }
            return ProposalEvidence(
                claim: Self.subjectName(of: operation, at: index),
                observed: "HomeKit accepted the write, but the confirming read did not come back in window — a fresh read is required before treating this as applied.",
                verification: .writeUnconfirmed
            )
        }
    }

    /// A short subject for an operation no graph read could name.
    private static func subjectName(of operation: HomeKitOperation, at index: Int) -> String {
        "Operation \(index + 1) applied"
    }

    // MARK: - Undo and batch approval

    /// Only a human review supplies this list. Do not enumerate the queue again
    /// between writes: more requests can arrive during any HomeKit call.
    public func approveReviewed(
        ids: [String], willApply: @Sendable (String, Int) async -> Void = { _, _ in }
    ) async throws -> [Proposal] {
        guard !ids.isEmpty, Set(ids).count == ids.count else {
            throw ProposalStoreError.invalidArguments("Select each request only once.")
        }
        let reviewed = try ids.map { try proposal(id: $0) }
        let undoing = reviewed[0].revertsProposalId != nil
        guard reviewed.allSatisfy({ request in
            request.state == .staged && request.error == nil && request.validation.passed &&
            (request.revertsProposalId != nil) == undoing && request.tool != "set_trigger_state" &&
            operations[request.id]?.contains(where: {
                if case .setTriggerEnabled = $0 { return true }
                return false
            }) == false
        }) else {
            throw ProposalStoreError.invalidArguments("This selection has changed. Review your pending requests again.")
        }
        var results: [Proposal] = []
        for request in reviewed {
            try Task.checkCancellation()
            await willApply(request.id, results.count)
            guard try proposal(id: request.id) == request else {
                throw ProposalStoreError.invalidArguments("A request changed. Review it again before continuing.")
            }
            let result = try await approve(id: request.id)
            results.append(result)
            guard result.isCleanlyApplied else { break }
        }
        return results
    }

    /// Stages the paired revert of an executed proposal as a normal proposal
    /// — WITHOUT approving it. This is the agent-facing undo resource
    /// (`create(.undo, proposalId)`): the revert joins the queue like any
    /// write, and a human approves it. Execution never rewinds; the revert
    /// is a new set of operations with its own read-back evidence, linked to
    /// the original through the proposal's `revertsProposalId`.
    ///
    /// The current home must still match what execution produced — objects
    /// still exist where required, values still equal the recorded
    /// post-state, membership unchanged. A diverged home throws
    /// `undoConflict` naming what moved, and stages nothing. Records with
    /// no meaningful inverse (scene execution), proposals that never
    /// executed, and already-undone proposals throw `notRevertable`; there
    /// is no undo of an undo.
    @discardableResult
    public func stageUndo(proposalId: String) async throws -> Proposal {
        guard let original = proposals.first(where: { $0.id == proposalId }) else {
            throw ProposalStoreError.proposalNotFound(proposalId)
        }
        guard (original.state == .executed || original.state == .failed),
              let plan = revertPlans[proposalId] else {
            throw ProposalStoreError.notRevertable(id: proposalId)
        }
        try checkPolicy(plan.operations)
        let current: HomeGraph
        do {
            current = try await homeKit.reviewSnapshot(for: plan.operations)
        } catch {
            throw ProposalStoreError.homeReadFailed(String(describing: error))
        }
        let divergences = plan.conflicts(in: current)
        guard divergences.isEmpty else {
            throw ProposalStoreError.undoConflict(id: proposalId, divergences: divergences)
        }
        let moves = try plan.operations.compactMap { operation -> Plan? in
            guard case .assignAccessoryToRoom(_, let accessory, let room) = operation else { return nil }
            return try ProposalPlanner.assignAccessoryToRoom(accessoryId: accessory, roomId: room, graph: current)
        }
        let restoringRooms = !moves.isEmpty && moves.count == plan.operations.count
        let revert = stage(plan: Plan(
            tool: original.tool,
            title: "Undo — \(original.title)",
            summary: restoringRooms ? "Move \(moves.count) devices back to their original rooms." : "Undo “\(original.title)”.",
            isDestructive: plan.operations.contains { Self.isDestructiveOperation($0) },
            operations: plan.operations,
            entries: restoringRooms ? moves.flatMap(\.entries) : [],
            card: restoringRooms ? moves.flatMap(\.card) : [ProposalCardLine(.note, "Undo “\(original.title)”.")]
        ))
        if let index = proposals.firstIndex(where: { $0.id == revert.id }) {
            proposals[index].revertsProposalId = proposalId
            // The link must survive the relaunch: agent-staged reverts can
            // sit in the queue far longer than the app's Undo tap ever did.
            persistSnapshot()
            return proposals[index]
        }
        return revert
    }

    /// Undoes an executed proposal: its paired revert stages as a normal
    /// forward-only proposal and executes immediately — the Undo tap IS the
    /// approval. The agent-facing path is `create(.undo, …)` → `stageUndo`,
    /// which stops at staging; the human approves the revert from the queue,
    /// and `approve` supplies the revert's member restore and re-runs its
    /// conflict check either way.
    @discardableResult
    public func undo(proposalId: String) async throws -> Proposal {
        let revert = try await stageUndo(proposalId: proposalId)
        return try await approve(id: revert.id)
    }

    /// Approves and executes every staged proposal immediately — destructive
    /// included. Execution stays sequential and forward-only: each proposal
    /// runs to its own terminal state (a mid-batch HomeKit failure marks
    /// that proposal `.failed` while the rest still run). Undo afterwards is
    /// per-item, each with its own conflict check.
    @discardableResult
    public func approveAll() async throws -> [Proposal] {
        expireSweep()
        let ids = proposals.filter { $0.state == .staged }.map { $0.id }
        var executed: [Proposal] = []
        for id in ids {
            executed.append(try await approve(id: id))
        }
        return executed
    }

    /// Denies every staged proposal immediately — the bulk path's other
    /// half. Denial never executes anything: each denial is terminal, the
    /// home is untouched, and the returned envelopes record the terminal
    /// states in staged order. The menubar popover's Deny All wraps this;
    /// like Approve All it is a bulk decision, not a bypass — every denial
    /// is visible on the queue afterwards.
    @discardableResult
    public func denyAll() async throws -> [Proposal] {
        expireSweep()
        let ids = proposals.filter { $0.state == .staged }.map { $0.id }
        var denied: [Proposal] = []
        for id in ids {
            denied.append(try await deny(id: id))
        }
        return denied
    }

    /// The delete operations — a revert containing any of these is itself
    /// destructive severity on the queue card.
    private static func isDestructiveOperation(_ operation: HomeKitOperation) -> Bool {
        switch operation {
        case .removeRoom, .removeZone, .removeActionSet, .removeServiceGroup, .removeTrigger, .removeAccessory:
            true
        default:
            false
        }
    }

    // MARK: - Internals

    private func decide(
        id: String,
        to next: ProposalState,
        execute: (Proposal, [HomeKitOperation]) async -> Proposal
    ) async throws -> Proposal {
        expireSweep()
        guard let index = proposals.firstIndex(where: { $0.id == id }) else {
            throw ProposalStoreError.proposalNotFound(id)
        }
        guard proposals[index].state.canTransition(to: next) else {
            throw ProposalStoreError.proposalNotPending(id: id, state: proposals[index].state)
        }
        // Reserve the transition before the await: a second decide for the
        // same proposal while execution is suspended fails the
        // canTransition check instead of double-executing.
        proposals[index].state = next
        if next == .approved && !persistSnapshot() {
            revertPlans[id] = nil
            proposals[index].state = .staged
            throw ProposalStoreError.invalidArguments("Could not save the approval. No changes were applied.")
        }
        let updated = await execute(proposals[index], operations[id] ?? [])
        proposals[index] = updated
        if updated.state != .failed || updated.tool != Self.batchToolName { reviewedBatches[id] = nil }
        if updated.state == .failed, let inverse = revertPlans[id] {
            revertPlans[id] = inverse.movePrefix(updated.evidence.prefix(while: \.confirmed).count)
        }
        moveProgress[id] = nil
        operations[id] = nil
        persistSnapshot()
        return updated
    }

    /// Marks every staged proposal past its TTL as `.expired` (a legal
    /// `staged -> expired` transition) and drops its operations. A sweep
    /// that changed something is a mutation batch — the new state persists.
    private func expireSweep() {
        let current = now()
        var expiredAny = false
        for index in proposals.indices
        where proposals[index].state == .staged && proposals[index].expiresAt <= current {
            proposals[index].state = .expired
            reviewedBatches[proposals[index].id] = nil
            operations[proposals[index].id] = nil
            expiredAny = true
        }
        if expiredAny {
            persistSnapshot()
        }
    }

    private func pendingMatch(of plan: Plan) -> Proposal? {
        proposals.first { pending in
            pending.state == .staged
                && pending.tool == plan.tool
                && pending.title == plan.title
                && pending.card == plan.card
                && pending.entries == plan.entries
                && operations[pending.id] == plan.operations
        }
    }

    // MARK: - Launch reload

    /// Revalidates proposals loaded from disk against the current home,
    /// before the server accepts a staging or decision call. One graph read
    /// at launch — the load itself (init) makes none. Every staged proposal
    /// whose target object has vanished from the home stays in the Queue,
    /// marked with the named reason on the same error channel execution
    /// failures use; it is never dropped and never auto-executed. The human
    /// still decides — and approval re-checks against the live graph, so a
    /// stale flag can never let an operation through. Idempotent.
    public func revalidateAtLaunch() async {
        guard !hasRevalidated else { return }
        hasRevalidated = true
        guard proposals.contains(where: { $0.state == .staged }) else { return }
        let graph: HomeGraph
        do {
            graph = try await homeKit.configuration()
        } catch {
            // An unreadable home leaves every staged proposal unflagged and
            // staged; the next approval still validates against the graph.
            NSLog("ProposalStore: launch revalidation skipped, home read failed: \(error)")
            return
        }
        for index in proposals.indices where proposals[index].state == .staged {
            if let reason = Self.missingTargetReason(for: proposals[index], in: graph) {
                proposals[index].error = reason
            }
        }
        persistSnapshot()
    }

    /// The reason a reloaded staged proposal can no longer be approved: its
    /// first diffed object (every operation but a create must resolve
    /// against the live graph) is gone from the home. Names the object the
    /// way execution's error record does.
    static func missingTargetReason(for proposal: Proposal, in graph: HomeGraph) -> String? {
        for entry in proposal.entries {
            guard entry.op != .create, !entry.object.id.isEmpty else { continue }
            guard !Self.exists(entry.object, in: graph) else { continue }
            let name = entry.object.name ?? entry.object.id
            return "\(entry.object.kind.rawValue.capitalized) “\(name)” no longer exists in the home — approving this change would fail."
        }
        return nil
    }

    private static func exists(_ object: ProposalObjectRef, in graph: HomeGraph) -> Bool {
        let home = graph.homes.first
        switch object.kind {
        case .room: return home?.rooms.contains { $0.id == object.id } ?? false
        case .zone: return home?.zones.contains { $0.id == object.id } ?? false
        case .scene: return home?.scenes.contains { $0.id == object.id } ?? false
        case .serviceGroup: return home?.serviceGroups.contains { $0.id == object.id } ?? false
        case .accessory: return home?.rooms.contains { $0.accessories.contains { $0.id == object.id } } ?? false
        case .trigger: return home?.triggers.contains { $0.id == object.id } ?? false
        // Webhooks are device-local, not graph objects: existence was
        // validated at stage time against the executor's config list, and
        // relaunch revalidation never flags them.
        case .webhook: return true
        }
    }

    /// The staged proposals the load-time sweep expired, for the app layer
    /// to record as activity; taken once.
    public func takeProposalsExpiredAtLoad() -> [Proposal] {
        defer { expiredAtLoad = [] }
        return expiredAtLoad
    }

    /// Rewrites the persisted state after a mutation batch. Write failures
    /// are logged by the file, never thrown — the in-memory store stays
    /// authoritative for the session.
    @discardableResult
    private func persistSnapshot() -> Bool {
        updates.continuation.yield()
        guard let persistence else { return true }
        return persistence.persist(ProposalPersistedState(
            proposals: proposals,
            operations: operations,
            revertPlans: revertPlans,
            reviewedBatches: reviewedBatches,
            moveProgress: moveProgress,
            reconfirmDetails: reconfirmDetails
        ))
    }

    /// `prop_` + 12 hex characters, e.g. `prop_8f2a01b3c4d5`.
    static func newId() -> String {
        let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return "prop_\(hex.prefix(12))"
    }
}
