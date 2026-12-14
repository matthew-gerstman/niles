import Foundation
import MCP

/// Builds the per-session MCP `Server` with Niles' full tool surface: the
/// read tools answered in-band and the write tools that stage proposals.
/// One factory per gateway; one server per session, all sharing the same
/// registry pair and proposal store.
public enum NilesServerFactory {

    /// The factory to hand `MCPGateway`. `store` supplies both halves of the
    /// tool surface: its `homeKit` service is the read surface, and its
    /// stage/decide pipeline is the write surface.
    public static func makeFactory(store: ProposalStore, local: Bool = false) -> MCPGateway.ServerFactory {
        let reads = ReadToolRegistry(service: store.homeKit, eventStore: store.eventStore)
        let writes = WriteToolRegistry(store: store)
        let available = (reads.tools + writes.tools).filter { tool in
            if !local { return true }
            return !LocalTools.deviceCommands.contains(tool.name)
                && !WebhookPlanning.isWebhookTool(tool.name)
                && tool.description?.hasPrefix("DEPRECATED") != true
        }
        let tools = local ? available + LocalTools.definitions : available
        let knownNames = Set(tools.map(\.name))
        return { _ in
            let client = MCPGateway.submittingClient
            let server = MCP.Server(name: "Niles", version: "1.0.0")
            // Server is an actor: handler registration is an awaited call.
            return await server
                .withMethodHandler(MCP.ListTools.self) { _ in
                    MCP.ListTools.Result(tools: tools)
                }
                .withMethodHandler(MCP.CallTool.self) { params in
                    guard knownNames.contains(params.name) else {
                        return LocalTools.error("Unknown tool \(params.name). Call tools/list for available tools.")
                    }
                    if local {
                        if let result = await LocalTools.call(params.name, params.arguments, store: store) {
                            return result
                        }
                    }
                    if reads.toolNames.contains(params.name) {
                        return await reads.call(name: params.name, arguments: params.arguments)
                    }
                    return await MCPGateway.$submittingClient.withValue(client) {
                        await writes.call(name: params.name, arguments: params.arguments)
                    }
                }
        }
    }
}
