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
        // Intentionally windowless — but Catalyst's MacHelper force-creates
        // a window for every foreground scene regardless (verified: a bare
        // empty window titled "Niles", Dec 11), so suppress it. Re-suppress
        // on the next runloop turn and on activation, since UIKit recreates
        // the window when the scene foregrounds.
        suppressWindow(of: scene)
        DispatchQueue.main.async { [weak self] in self?.suppressWindow(of: scene) }
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        suppressWindow(of: scene)
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        suppressWindow(of: scene)
    }

    private func suppressWindow(of scene: UIScene) {
        guard let windowScene = scene as? UIWindowScene else { return }
        for window in windowScene.windows {
            window.isHidden = true
        }
    }
}
#endif
