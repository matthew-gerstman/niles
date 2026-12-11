import Foundation
import Testing
@testable import NilesCore

/// The wrapper/registry consistency guarantee (spec art_nM0AhJg8): the named
/// MCP tools are thin wrappers over the CRUD core, and this is enforced
/// mechanically — a write tool the resource registry does not claim, a
/// registry entry naming a tool that no longer exists, or a create-kind
/// string that resolves to nothing, FAILS THE BUILD. Read tools bypass the
/// pipeline entirely (plain values), so they are out of scope here;
/// `get_proposal` reads the proposal pipeline itself and is likewise
/// excepted.
@Suite struct ResourceRegistryConsistencyTests {

    /// Tools that read the proposal pipeline itself rather than wrapping a
    /// resource kind.
    private var exceptedTools: Set<String> {
        ["get_proposal"]
    }

    /// The live registry's tool names, from a throwaway store — the tool
    /// definitions are instance state over `ProposalStore`.
    private static let writeToolNames: Set<String> = {
        let store = ProposalStore(homeKit: FakeHomeKitService(graph: HomeGraph(homes: [])))
        return Set(WriteToolRegistry(store: store).toolDefinitions.map(\.name))
    }()

    private var claimedTools: Set<String> {
        Set(ResourceRegistry.wrapperTools.values.flatMap { $0 })
    }

    @Test func everyWriteToolIsClaimedByAResource() {
        let unclaimed = Self.writeToolNames.subtracting(claimedTools).subtracting(exceptedTools)
        #expect(
            unclaimed.isEmpty,
            "Write tools no resource kind claims: \(unclaimed.sorted()) — add them to ResourceRegistry.wrapperTools so every staged write maps to the core."
        )
    }

    @Test func everyClaimedWrapperIsARegisteredTool() {
        let stale = claimedTools.subtracting(Self.writeToolNames)
        #expect(
            stale.isEmpty,
            "ResourceRegistry.wrapperTools names tools that no longer exist: \(stale.sorted())."
        )
    }

    @Test func everyImplementedCreatableKindHasACreateKindString() {
        let creatable = Set(
            ResourceKind.allCases.filter { $0.isImplemented && $0.verbs.create }
        )
        let registered = Set(ResourceRegistry.createKinds.map(\.resource))
        #expect(
            creatable.isSubset(of: registered),
            "Implemented create-capable resources with no create-kind string: \(creatable.subtracting(registered).map(\.rawValue).sorted())."
        )
        // And the reverse: a create-kind string whose resource cannot create
        // maps to nothing.
        #expect(ResourceRegistry.createKinds.allSatisfy { $0.resource.verbs.create })
    }

    @Test func everyCreateKindStringResolvesThroughTheUnifiedVerb() throws {
        let graph = HomeGraph(homes: [])
        for entry in ResourceRegistry.createKinds {
            let resolved = try ProposalPlanner.resolveUnified(
                tool: "create",
                arguments: ["kind": .string(entry.accept)],
                graph: graph
            )
            #expect(resolved?.tool == entry.tool, "kind “\(entry.accept)” resolved to \(resolved?.tool ?? "nil"), expected \(entry.tool)")
        }
    }

    @Test func unknownCreateKindsRefuseWithTheRegistryList() {
        // The refusal enumerates exactly the registry's kinds — a kind added
        // to resolveUnified without the registry (or vice versa) breaks this.
        do {
            _ = try ProposalPlanner.resolveUnified(
                tool: "create",
                arguments: ["kind": .string("bogus")],
                graph: HomeGraph(homes: [])
            )
            Issue.record("expected an unknown-kind refusal")
        } catch let error as ProposalPlanner.PlannerError {
            guard case .invalidInput(let message) = error else {
                Issue.record("expected invalidInput, got \(error)")
                return
            }
            #expect(message.contains("room, zone, scene, group, timer, event, alias, scene-execution, undo, batch, webhook, accessory-migration"))
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
    }

    @Test func undoAndBatchResolveToStoreRoutedTools() throws {
        // undo_proposal and stage_batch are resolution targets, not
        // registered tools — the store intercepts them at stage().
        let graph = HomeGraph(homes: [])
        let undo = try ProposalPlanner.resolveUnified(
            tool: "create", arguments: ["kind": .string("undo"), "proposalId": .string("prop_x")], graph: graph
        )
        #expect(undo?.tool == "undo_proposal")
        let batch = try ProposalPlanner.resolveUnified(
            tool: "create", arguments: ["kind": .string("batch"), "operations": .array([])], graph: graph
        )
        #expect(batch?.tool == "stage_batch")
    }

    @Test func undoRoutingRecognizesExactlyTheUndoResourceCall() {
        // The store's stage() routes on this helper — it must match only
        // kind-undo calls, and return nil (falling through to the planner's
        // precise error) when the proposal id is missing.
        let undo: [String: ToolArgument] = ["kind": .string("undo"), "proposalId": .string("prop_x")]
        #expect(ResourceRegistry.undoResourceId(tool: "create", arguments: undo) == "prop_x")
        #expect(
            ResourceRegistry.undoResourceId(
                tool: "create",
                arguments: ["kind": .string("room"), "name": .string("X")]
            ) == nil
        )
        #expect(ResourceRegistry.undoResourceId(tool: "rename", arguments: undo) == nil)
        #expect(
            ResourceRegistry.undoResourceId(tool: "create", arguments: ["kind": .string("undo")]) == nil
        )
    }
}
