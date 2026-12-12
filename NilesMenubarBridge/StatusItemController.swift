import AppKit

/// The macOS-only AppKit bridge for the W6 menubar app (spec art_nM0AhJg8).
///
/// Catalyst cannot create menu-bar items: `NSStatusBar`, `NSStatusItem`, and
/// `NSPopover` are all `API_UNAVAILABLE(ios)` under macabi, and Catalyst
/// offers no UIKit equivalent (its `UIMenuBuilder` only fills an app menu,
/// which an `LSUIElement` app does not have). The established pattern — used
/// by shipping Catalyst apps with menu-bar items (Outline, ESPDeck) — is a
/// native macOS AppKit bundle embedded under `Contents/PlugIns` that owns
/// the status item and popover, with the Catalyst host driving it through a
/// small Objective-C surface. This class IS that surface.
///
/// The host (`NilesMenubarApp.swift` in the NilesMenubar target) loads this
/// bundle at launch, hands over the popover's SwiftUI content controller
/// (Catalyst compiles SwiftUI fine; only these AppKit widgets are gated),
/// and pushes queue-count updates. The click → popover behavior lives here,
/// where `NSPopover` actually exists.
/// The Catalyst host looks this class up by name at runtime — it cannot
/// link the bundle (macOS vs macabi binaries), only load it.
@objc(StatusItemController)
public final class StatusItemController: NSObject {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    /// Host-supplied view controller shown inside the popover. Created once
    /// by the host over the shared `LiveNilesStore`; the @Observable store
    /// keeps the SwiftUI content current on its own.
    private var content: NSViewController?

    public override init() {
        super.init()
    }

    /// Creates the system menu-bar item. Idempotent.
    @objc public func start() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "house", accessibilityDescription: "Niles")
        item.button?.title = ""
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        statusItem = item
    }

    /// Queue count from the host's store: a number beside the glyph when
    /// proposals are staged, the glyph alone when clear.
    @objc public func setCount(_ count: Int) {
        statusItem?.button?.title = count > 0 ? " \(count)" : ""
    }

    @objc public func setContent(_ viewController: NSViewController) {
        content = viewController
    }

    @objc public func togglePopover() {
        guard let button = statusItem?.button else { return }
        if let popover, popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let content else { return }
        let sheet = NSPopover()
        sheet.contentViewController = content
        sheet.behavior = .transient
        sheet.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover = sheet
    }
}
