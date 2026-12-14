import Foundation

enum LocalEndpoint {
    static let port: UInt16 = 8902
    #if DEBUG
    static let fixturePort: UInt16 = 18902
    #endif
}
