#if os(macOS) || targetEnvironment(macCatalyst)
import AppKit
import SwiftUI
import UIKit
import NilesCore

/// The W6 menubar app (spec art_nM0AhJg8): the approval queue in the menu
/// bar. The status item and popover are owned by a macOS-only AppKit bundle
/// (`NilesMenubarBridge`, loaded at runtime from `Contents/PlugIns`); this
/// host hands it the SwiftUI queue view over the same `LiveNilesStore` the
/// phone uses — it stages nothing on its own and applies nothing without
/// approval; every decision routes through the proposal pipeline.
///
/// This target builds ONLY for Mac Catalyst (`SUPPORTS_MACCATALYST` in
/// project.yml; build with
/// `-destination 'platform=macOS,variant=Mac Catalyst'`).
///
/// Platform shape (each constraint verified this build, Dec 10 spike):
/// - Catalyst apps run the **UIKit** lifecycle — `NSApplication`, its
///   `shared` instance, `setActivationPolicy`, and AppKit app delegates are
///   unavailable under macabi. Entry is `UIApplicationMain` with a
///   `UIApplicationDelegate` (the Dec 10 spike's verified combination).
/// - `MenuBarExtra` / `.menuBarExtraStyle` are macOS-13-only SwiftUI scenes
///   and inherit their iOS unavailability — not usable under Catalyst.
/// - The AppKit **menu-bar widgets** (`NSStatusBar`, `NSStatusItem`,
///   `NSPopover`) are `API_UNAVAILABLE(ios)` too, and Catalyst has no UIKit
///   equivalent — its `UIMenuBuilder` only fills an app menu, which an
///   `LSUIElement` app does not have. The established, shipping pattern
///   (Outline, ESPDeck) is a native macOS AppKit bundle under
///   `Contents/PlugIns`, loaded at runtime, owning the status item; the
///   Catalyst host cannot LINK it (macOS vs macabi binaries) but can load
///   and message it by ObjC class name.
/// - `#if os(macOS)` alone is FALSE under Catalyst — platform guards here
///   must include `targetEnvironment(macCatalyst)` or `@main` compiles away
///   and the link fails with undefined `_main`.
///
/// No scene manifest in Info.plist + legacy `UIApplicationMain` launch means
/// UIKit never creates a window; `LSUIElement` keeps it out of the Dock.
///
/// Provisioning rides the existing `com.gerstman.niles` App ID with the
/// HomeKit entitlement (the Dec 10 Catalyst spike's verified combination).
@main
final class NilesMenubarApp: NSObject, UIApplicationDelegate {
    static func main() {
        UIApplicationMain(
            CommandLine.argc,
            CommandLine.unsafeArgv,
            NSStringFromClass(UIApplication.self),
            NSStringFromClass(NilesMenubarApp.self)
        )
    }

    /// The composition root is a `@MainActor`-isolated `@Observable` store;
    /// UIApplicationDelegate callbacks run on the main thread, so main-actor
    /// isolation is satisfied everywhere the store is touched.
    @MainActor private static let store: LiveNilesStore = MenubarEnvironment.shared

    private var launchTask: Task<Void, Never>?
    /// The AppKit bundle's `StatusItemController`, untyped at compile time —
    /// the host never links its symbols, it only `NSObjectProtocol`-messages
    /// the instance the bundle hands back.
    private var bridge: NSObject?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        Task { @MainActor in
            // Launch handoff: start the poll loop and serve per the
            // persisted consent answer — the same gate the phone's scene
            // phase uses. The popover's Serving toggle is the consent
            // surface on the Mac.
            launchTask = Task { @MainActor in
                await Self.store.handleScene(isActive: true)
            }
            setUpBridge()
        }
        return true
    }

    func applicationWillTerminate(_ application: UIApplication) {
        launchTask?.cancel()
    }

    // MARK: - Scene lifecycle (Catalyst UIKit demands it)

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        config.delegateClass = NilesMenubarSceneDelegate.self
        return config
    }

    // MARK: - AppKit bridge bundle

    /// Loads `NilesMenubarBridge.bundle` from `Contents/PlugIns`, finds its
    /// `StatusItemController` class, and hands it the popover's SwiftUI
    /// content plus the current queue count. Missing bundle or class means
    /// no menu-bar item: reported in the log, never a crash — the app is an
    /// approval surface, and a degraded surface beats a dead process.
    @MainActor
    private func setUpBridge() {
        let pluginsURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/PlugIns")
            .appendingPathComponent("NilesMenubarBridge.bundle")
        guard
            let bundle = Bundle(url: pluginsURL),
            bundle.load(),
            let cls = bundle.classNamed("StatusItemController") as? NSObject.Type
        else {
            Self.store.logger.error("NilesMenubarBridge bundle missing or unloadable — no menu-bar item")
            return
        }
        let controller = cls.init()
        bridge = controller
        let content = UIHostingController(rootView: MenubarQueueView(store: Self.store))
        let setContent = NSSelectorFromString("setContent:")
        if controller.responds(to: setContent) {
            controller.perform(setContent, with: content)
        }
        let start = NSSelectorFromString("start")
        if controller.responds(to: start) {
            controller.perform(start)
        }
        observeQueueCount()
        let setCount = NSSelectorFromString("setCount:")
        if controller.responds(to: setCount) {
            controller.perform(setCount, with: Self.store.queue.pendingProposals.count)
        }
    }

    @MainActor
    private func observeQueueCount() {
        let store = Self.store
        withObservationTracking {
            _ = store.queue.pendingProposals.count
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.pushCount()
                self?.observeQueueCount()
            }
        }
    }

    @MainActor
    private func pushCount() {
        let count = Self.store.queue.pendingProposals.count
        guard let bridge, bridge.responds(to: NSSelectorFromString("setCount:")) else { return }
        bridge.perform(NSSelectorFromString("setCount:"), with: count)
    }
}
#endif
