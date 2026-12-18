import AppKit

/// Catalyst owns the lifecycle and HomeKit. Only this native bundle touches AppKit.
/// SwiftUI's two platform runtimes cannot share a hosting controller in this process.
@objc(StatusItemController)
@MainActor public final class StatusItemController: NSObject, NSPopoverDelegate {
    private var item: NSStatusItem?
    private let popover = NSPopover()
    private let view = InboxViewController()
    private weak var host: NSObject?
    private let bowTie: NSImage? = {
        let bundle = Bundle(for: StatusItemController.self)
        guard let url = bundle.url(forResource: "PleatedBowTie", withExtension: "svg"),
              let image = NSImage(contentsOf: url) else {
            return NSImage(systemSymbolName: "house.fill", accessibilityDescription: "Niles")
        }
        image.isTemplate = true
        image.accessibilityDescription = "Niles"
        return image
    }()

    @objc public func startWithDelegate(_ delegate: NSObject) {
        host = delegate
        // UIKit's window list excludes the native host window that
        // Catalyst creates for a foreground scene. Intercept it in AppKit
        // on first layout and whenever Launch Services reopens the app.
        let notifications = NotificationCenter.default
        for name in [NSWindow.didChangeScreenNotification, NSWindow.didResizeNotification, NSWindow.didUpdateNotification,
                     NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeMainNotification,
                     NSWindow.didBecomeKeyNotification] {
            notifications.addObserver(self, selector: #selector(windowChanged(_:)), name: name, object: nil)
        }
        NSApp.windows.forEach { suppressSceneWindow($0) }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.item = item
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.imagePosition = .imageLeading
        item.button?.image = bowTie
        view.send = { [weak self] action in self?.send(action) }
        view.resize = { [weak self] size in
            guard let self, self.popover.contentSize != size else { return }
            self.popover.contentSize = size
        }
        popover.animates = false
        popover.contentViewController = view
        popover.behavior = .transient
        popover.delegate = self
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(sleeping), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(waking), name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc private func windowChanged(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        suppressSceneWindow(window)
    }

    private func suppressSceneWindow(_ window: NSWindow) {
        // The only titled, top-level document window is the blank Catalyst
        // scene. Leave transient panels, permission sheets and the menu alone.
        guard window.level == .normal, window.styleMask.contains(.titled),
              !(window is NSPanel), window.parent == nil, window.sheetParent == nil,
              window !== view.viewIfLoaded?.window else { return }
        if window.alphaValue != 0 {
            window.animationBehavior = .none
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.alphaValue = 0
        }
        if window.isVisible { window.orderOut(nil) }
    }

    @objc private func sleeping(_ notification: Notification) { send(.init(kind: .sleep, id: nil)) }
    @objc private func waking(_ notification: Notification) { send(.init(kind: .wake, id: nil)) }
    @objc public func terminate() { NSApp.terminate(nil) }

    @objc public func render(_ data: NSData) {
        guard let inbox = try? JSONDecoder().decode(Inbox.self, from: data as Data), inbox.version == 1 else {
            NSLog("Niles could not read the inbox.")
            return
        }
        let busy = inbox.busyID != nil
        let count = inbox.pending.filter { $0.id != inbox.busyID }.count
        let warning = ["failed", "denied", "restricted"].contains(inbox.access)
        if busy || warning {
            let symbol = busy ? "list.bullet.below.rectangle" : "exclamationmark.triangle.fill"
            item?.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Niles") ?? bowTie
        } else {
            item?.button?.image = bowTie
        }
        item?.button?.title = count == 0 ? "" : " \(count)"
        let description = count == 1 ? "1 request" : "\(count) requests"
        item?.button?.setAccessibilityLabel(busy ? "Niles, working" : "Niles, \(description) to review")
        item?.button?.toolTip = count == 0 ? "Niles" : "Niles · \(description) to review"
        view.update(inbox)
    }

    @objc private func toggle() {
        if popover.isShown { popover.performClose(nil) }
        else { showInbox() }
    }

    private func showInbox() {
        guard let button = item?.button else { return }
        send(.init(kind: .refresh, id: nil))
        view.prepareToShow()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    public func popoverDidClose(_ notification: Notification) { view.didClose() }

    private func send(_ action: InboxAction) {
        guard let data = try? JSONEncoder().encode(action) else { return }
        host?.perform(NSSelectorFromString("performAction:"), with: data as NSData)
    }
}
