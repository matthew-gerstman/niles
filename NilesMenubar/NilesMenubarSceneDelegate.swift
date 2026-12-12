#if os(macOS) || targetEnvironment(macCatalyst)
import UIKit

/// Scene delegate for the W6 menubar app. Catalyst UIKit requires the scene
/// lifecycle — without a scene manifest the app traps at scene creation
/// (`UIApplicationEvaluateRuntimeIssueForNoSceneLifecycleAdoption`); with
/// one, UIKit insists on a delegate. This one deliberately creates no
/// window: the app's only UI is the menu-bar item owned by the
/// `NilesMenubarBridge` AppKit bundle.
final class NilesMenubarSceneDelegate: NSObject, UISceneDelegate {
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        // Intentionally windowless.
    }
}
#endif
