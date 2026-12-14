import Foundation
import MCP

/// Native clients on this Mac may read and propose. No browser or LAN access.
struct LocalAccess: AuthChecking {
    let port: UInt16

    func authorize(_ request: MCP.HTTPRequest) -> MCP.HTTPResponse? {
        let host = request.header("Host")?.lowercased()
        guard host == "127.0.0.1:\(port)" || host == "localhost:\(port)",
              request.header("Origin") == nil,
              request.header("Sec-Fetch-Site") == nil,
              request.method != "OPTIONS" else {
            return .error(statusCode: 403, .invalidRequest("Use a native client on this Mac."))
        }
        return nil
    }
}
