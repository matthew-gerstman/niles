#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation
import NilesCore

/// The menubar app's composition root — its OWN device-local instance
/// (spec art_nM0AhJg8, locked decision): the Mac runs its own proposal
/// queue, HomeKit service, and LAN MCP server, exactly as the iPhone does.
/// There is no queue sync between installs, ever — what this buys is a
/// second, better approval surface (approval while Matthew is at his
/// desk), not a second node in some mesh.
///
/// Mirrors the phone's `AppEnvironment`, minus the simulator fixture: a
/// Catalyst build is a real device, so it always runs `DeviceHomeKitService`.
@MainActor
enum MenubarEnvironment {
    /// The menubar app's own loopback port. Deliberately NOT
    /// `LANServer.defaultPort` (8901): that port belongs to the LAN serving
    /// model, and a leftover simulator fixture on this Mac has been observed
    /// holding it — the desktop listener must never contend for it.
    static let port: UInt16 = 8902

    static let shared: LiveNilesStore = {
        let coordinator = ServerCoordinator(
            port: port,
            scope: .thisDeviceOnly,
            homeKitService: DeviceHomeKitService()
        )
        return LiveNilesStore(coordinator: coordinator, notifier: .shared)
    }()
}
#endif
