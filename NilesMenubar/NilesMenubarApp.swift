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
    private var bridgeDelegate: BridgeDelegate?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        Task { @MainActor in
            // Launch handoff: device-only serving follows the popover
            // toggle alone — no scene phase (a windowless LSUIElement app's
            // scene drops inactive immediately), no LAN consent sheet (the
            // loopback binding is the trust surface). The toggle remains
            // the consent surface and kill switch on the Mac.
            launchTask = Task { @MainActor in
                await Self.store.startServingForMenubar()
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
        Self.sharedHost = self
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
        let delegate = BridgeDelegate()
        bridgeDelegate = delegate
        // The bridge renders snapshots (plain values only) and calls back
        // into BridgeDelegate — a UIHostingController cannot cross the
        // bundle boundary (see StatusItemController's header).
        let setDelegate = NSSelectorFromString("setDelegate:")
        if controller.responds(to: setDelegate) {
            controller.perform(setDelegate, with: delegate)
        }
        let start = NSSelectorFromString("start")
        if controller.responds(to: start) {
            controller.perform(start)
        }
        observeQueue()
        pushSnapshot()
        pushCount()
    }

    /// The bridge's decision handler: routes every popover button through
    /// the same store calls the original SwiftUI view made, then re-pushes
    /// the snapshot. Called on the main thread (AppKit action context).
    @MainActor
    private final class BridgeDelegate: NSObject {
        @objc func nilesApprove(_ rawID: NSString) {
            NilesMenubarApp.store.queue.approve(rawID as String)
            pushAfterDecision()
        }

        @objc func nilesDeny(_ rawID: NSString) {
            NilesMenubarApp.store.queue.deny(rawID as String)
            pushAfterDecision()
        }

        @objc func nilesUndo(_ rawID: NSString) {
            NilesMenubarApp.store.queue.undo(rawID as String)
            pushAfterDecision()
        }

        @objc func nilesApproveAll() {
            NilesMenubarApp.store.queue.approveAll()
            pushAfterDecision()
        }

        @objc func nilesDenyAll() {
            NilesMenubarApp.store.queue.denyAll()
            pushAfterDecision()
        }

        @objc func nilesUndoAll() {
            for id in NilesMenubarApp.store.queue.lastBulkOutcome?.appliedIds ?? [] {
                NilesMenubarApp.store.queue.undo(id)
            }
            NilesMenubarApp.store.queue.clearBulkOutcome()
            pushAfterDecision()
        }

        @objc func nilesSetServing(_ raw: NSNumber) {
            NilesMenubarApp.store.dashboard.setServerRunning(raw.boolValue)
            pushAfterDecision()
        }

        private func pushAfterDecision() {
            NilesMenubarApp.sharedHost?.pushAll()
        }
    }

    private static weak var sharedHost: NilesMenubarApp?

    @MainActor
    private func observeQueue() {
        let store = Self.store
        withObservationTracking {
            _ = store.queue.pendingProposals
            _ = store.queue.lastBulkOutcome
            _ = store.queue.decisionsInFlight
            _ = store.queue.decisionFailures
            _ = store.queue.undoStates
            _ = store.queue.isApprovingAll
            _ = store.dashboard.serverIsRunning
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.pushAll()
                self?.observeQueue()
            }
        }
    }

    @MainActor
    private func pushAll() {
        pushSnapshot()
        pushCount()
    }

    @MainActor
    private func pushSnapshot() {
        guard let bridge, bridge.responds(to: NSSelectorFromString("setSnapshot:")) else { return }
        bridge.perform(NSSelectorFromString("setSnapshot:"), with: MenubarQueueSnapshot.build(store: Self.store))
    }

    @MainActor
    private func pushCount() {
        let count = Self.store.queue.pendingProposals.count
        guard let bridge, bridge.responds(to: NSSelectorFromString("setCount:")) else { return }
        bridge.perform(NSSelectorFromString("setCount:"), with: count)
    }
}
#endif
