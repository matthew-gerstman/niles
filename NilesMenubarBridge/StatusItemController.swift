// NilesMenubarBridge — macOS-only AppKit bundle (spec art_nM0AhJg8, W6).
//
// WHY PURE APPKIT, NO SWIFTUI: the Catalyst host cannot create NSStatusItem
// or NSPopover itself (API unavailable under macabi), so it loads this macOS
// bundle. Two dlopen failures (Dec 11) proved that a bundle built against
// the macOS SwiftUI SDK cannot resolve SwiftUI symbols once a Catalyst
// process has loaded the macabi SwiftUI dylib — first
// NSHostingController.sizingOptions, then init(rootView:). The bridge is a
// dumb renderer, so it uses AppKit views only: NSStackView rows built from
// the host's snapshot, actions sent back by selector. The queue's domain
// logic — three-state derivation, verification badges, bulk-apply evidence
// — lives entirely in the host, where the tested `MenubarQueueState` is.
//
// Contract (host ⇄ bridge), all runtime-messaged:
//   setDelegate(AnyObject?)   — the host's decision handler
//   setCount(Int)             — badge count under the house glyph
//   setSnapshot([String: Any])— the full queue snapshot; schema below
//   start()                   — create the status item
// Delegate selectors (host implements; called on the main thread):
//   nilesApprove:, nilesDeny:, nilesUndo: (NSString proposal id)
//   nilesApproveAll, nilesDenyAll, nilesUndoAll, nilesSetServing: (NSNumber)

import AppKit
import os

@objc(StatusItemController)
@MainActor
public final class StatusItemController: NSObject {
    /// Diagnostics for the click → popover path; each stage logs so a
    /// silent guard-return can be distinguished from a dead action.
    private static let log = Logger(subsystem: "com.gerstman.niles", category: "menubar-bridge")

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?

    /// The bridge's decision handler: an untyped object whose selectors the
    /// host loaded (the host cannot link this bundle, so selectors resolve
    /// at runtime).
    private weak var hostDelegate: NSObject?

    /// The snapshot the host last pushed.
    private var snapshot: [String: Any] = [:]

    /// The view currently filling the popover; rebuilt on every push.
    private var contentView: QueueContentView?

    // MARK: - Lifecycle (host calls these via perform(_:with:))

    @objc public func start() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "house.fill", accessibilityDescription: "Niles")
            button.target = self
            button.action = #selector(togglePopover)
        } else {
            item.title = "⌂"
        }
        item.isVisible = true
        statusItem = item
        Self.log.notice("bridge: status item created (glyph, target/action wired)")
    }

    @objc public func setDelegate(_ object: NSObject?) {
        hostDelegate = object
        Self.log.notice("bridge: host delegate installed")
    }

    @objc public func setCount(_ count: Int) {
        // Under the glyph the menubar shows the count; keep the glyph itself
        // so the item never becomes unrecognizable.
        let item = statusItem
        let button = item?.button
        if count > 0 {
            item?.length = 46
            button?.title = ""
            button?.image = nil
            button?.image = badgeImage(count)
        } else {
            item?.length = NSStatusItem.squareLength
            button?.title = ""
            button?.image = NSImage(systemSymbolName: "house.fill", accessibilityDescription: "Niles")
        }
    }

    @objc public func setSnapshot(_ raw: [String: Any]) {
        snapshot = raw
        contentView?.rebuild(from: raw)
    }

    // MARK: - Click → popover

    @objc public func togglePopover() {
        Self.log.notice("bridge: togglePopover invoked")
        guard let button = statusItem?.button else {
            Self.log.error("bridge: no status item button — popover suppressed")
            return
        }
        if let popover, popover.isShown {
            popover.performClose(nil)
            Self.log.notice("bridge: popover was open — closed")
            return
        }
        let sheet = NSPopover()
        let queueView = QueueContentView(bridge: self)
        queueView.rebuild(from: snapshot)
        contentView = queueView
        let vc = NSViewController(nibName: nil, bundle: nil)
        vc.view = queueView
        sheet.contentViewController = vc
        sheet.behavior = .transient
        sheet.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover = sheet
        Self.log.notice("bridge: popover shown")
    }

    /// A small house glyph with the staged count drawn beside it.
    private func badgeImage(_ count: Int) -> NSImage {
        let text = NSAttributedString(string: " \(count)", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 11),
            .foregroundColor: NSColor.labelColor,
        ])
        let glyph = NSImage(systemSymbolName: "house.fill", accessibilityDescription: "Niles") ?? NSImage()
        let size = NSSize(width: glyph.size.width + text.size().width + 4, height: max(glyph.size.height, text.size().height))
        let image = NSImage(size: size)
        image.lockFocus()
        glyph.draw(in: NSRect(origin: .zero, size: glyph.size))
        text.draw(in: NSRect(x: glyph.size.width + 2, y: 1, width: text.size().width, height: text.size().height))
        image.unlockFocus()
        image.isTemplate = false
        return image
    }
}

// MARK: - The bridge-side queue view (dumb renderer)

/// One content view rebuilt from each snapshot push. No state of its own
/// beyond the delegate wiring; every value it renders came from the host.
@MainActor
private final class QueueContentView: NSView {
    private unowned let bridge: StatusItemController
    private var handlers: [ActionHandler] = []

    init(bridge: StatusItemController) {
        self.bridge = bridge
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("no nib") }

    /// Discard the old rows and rebuild from the snapshot.
    func rebuild(from snapshot: [String: Any]) {
        for sub in subviews { sub.removeFromSuperview() }
        handlers.removeAll()

        let serving = (snapshot["serving"] as? NSNumber)?.boolValue ?? true
        let state = snapshot["state"] as? String ?? "empty"

        let column = NSStackView(views: [])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)

        // Header
        let header = NSStackView(views: [label("Niles", font: .boldSystemFont(ofSize: 14))])
        header.orientation = .horizontal
        header.distribution = .equalSpacing
        header.translatesAutoresizingMaskIntoConstraints = false
        column.addArrangedSubview(header)

        // Where agents connect — pushed by the host, so the URL follows the
        // running configuration rather than being hardcoded here.
        if let endpoint = snapshot["endpointNote"] as? String {
            column.addArrangedSubview(label(endpoint, font: .monospacedSystemFont(ofSize: 9, weight: .regular), color: .secondaryLabelColor))
        }

        switch state {
        case "queued":
            header.addArrangedSubview(label(
                snapshot["countText"] as? String ?? "◦0",
                font: .systemFont(ofSize: 11),
                color: .secondaryLabelColor
            ))
            let bulk = NSStackView(views: [])
            bulk.orientation = .horizontal
            bulk.spacing = 8
            bulk.addArrangedSubview(button("Approve All", "nilesApproveAll"))
            bulk.addArrangedSubview(button("Deny All", "nilesDenyAll", destructive: true))
            let bulkEnabled = (snapshot["bulkEnabled"] as? NSNumber)?.boolValue ?? true
            for case let b as NSButton in bulk.views { b.isEnabled = bulkEnabled }
            column.addArrangedSubview(bulk)
            if let note = snapshot["expiresNote"] as? String {
                column.addArrangedSubview(label(note, font: .systemFont(ofSize: 9), color: .secondaryLabelColor))
            }
            if let destructive = snapshot["destructiveNote"] as? String {
                column.addArrangedSubview(label(destructive, font: .systemFont(ofSize: 10), color: .systemRed))
            }
            for row in arr(snapshot, "rows") {
                column.addArrangedSubview(rowView(row))
            }

        case "partialFailure":
            header.addArrangedSubview(label("⚠ partial failure", font: .systemFont(ofSize: 11), color: .systemRed))
            for failure in arr(snapshot, "failures") {
                let block = NSStackView(views: [])
                block.orientation = .vertical
                block.alignment = .leading
                block.spacing = 2
                block.addArrangedSubview(label(
                    (failure["title"] as? String ?? "") + " — write_failed",
                    font: .systemFont(ofSize: 12),
                    color: .systemRed
                ))
                if let message = failure["message"] as? String {
                    block.addArrangedSubview(label(message, font: .systemFont(ofSize: 10), color: .secondaryLabelColor))
                }
                if let restage = failure["restageNote"] as? String {
                    block.addArrangedSubview(label(restage, font: .systemFont(ofSize: 9), color: .secondaryLabelColor))
                }
                column.addArrangedSubview(block)
            }
            if let verified = snapshot["verifiedSummary"] as? String {
                column.addArrangedSubview(label(verified, font: .systemFont(ofSize: 10), color: .secondaryLabelColor))
            }
            column.addArrangedSubview(button("Undo all", "nilesUndoAll"))

        default: // empty
            let block = NSStackView(views: [])
            block.orientation = .vertical
            block.alignment = .leading
            block.spacing = 4
            block.addArrangedSubview(label("Queue clear — nothing staged", font: .systemFont(ofSize: 12)))
            block.addArrangedSubview(label(
                "Agents may stage while you watch; the house glyph in the menu bar shows the count.",
                font: .systemFont(ofSize: 9),
                color: .secondaryLabelColor
            ))
            column.addArrangedSubview(block)
        }

        // Serving consent row (same persisted answer the phone writes)
        let servingRow = NSStackView(views: [])
        servingRow.orientation = .horizontal
        servingRow.spacing = 6
        let toggle = NSSwitch()
        toggle.state = serving ? .on : .off
        toggle.target = self
        toggle.action = #selector(servingChanged(_:))
        servingRow.addArrangedSubview(toggle)
        servingRow.addArrangedSubview(label(
            "Allow agents on this Mac",
            font: .systemFont(ofSize: 10),
            color: .secondaryLabelColor
        ))
        column.addArrangedSubview(servingRow)

        // Fixed width, intrinsic height.
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: topAnchor),
            bottomAnchor.constraint(greaterThanOrEqualTo: column.bottomAnchor, constant: 12),
            widthAnchor.constraint(equalToConstant: 360),
        ])
        invalidateIntrinsicContentSize()
    }

    // MARK: - Row

    private func rowView(_ row: [String: Any]) -> NSView {
        let block = NSStackView(views: [])
        block.orientation = .vertical
        block.alignment = .leading
        block.spacing = 3
        block.edgeInsets = NSEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)

        let titleRow = NSStackView(views: [])
        titleRow.orientation = .horizontal
        titleRow.distribution = .equalSpacing
        titleRow.addArrangedSubview(label(row["title"] as? String ?? "", font: .systemFont(ofSize: 12)))
        if let badge = row["badge"] as? String {
            let color: NSColor = badge.contains("applied") ? .systemGreen : (badge == "write_failed" ? .systemRed : .systemOrange)
            titleRow.addArrangedSubview(label(badge, font: .systemFont(ofSize: 9), color: color))
        }
        block.addArrangedSubview(titleRow)

        for bullet in strArr(row, "bullets") {
            block.addArrangedSubview(label("• " + bullet, font: .systemFont(ofSize: 10), color: .secondaryLabelColor))
        }
        if let overflow = i(row, "overflow"), overflow > 0 {
            block.addArrangedSubview(label("+" + String(overflow) + " more", font: .systemFont(ofSize: 9), color: .secondaryLabelColor))
        }
        if row["destructive"] != nil {
            block.addArrangedSubview(label("Destructive", font: .systemFont(ofSize: 9), color: .systemRed))
        }
        if let stale = row["staleNote"] as? String {
            block.addArrangedSubview(label(stale, font: .systemFont(ofSize: 9), color: .systemOrange))
        }
        if let failure = row["failureNote"] as? String {
            block.addArrangedSubview(label(failure, font: .systemFont(ofSize: 9), color: .systemRed))
        }
        if let inFlight = row["inFlight"] as? String {
            block.addArrangedSubview(label(inFlight, font: .systemFont(ofSize: 10), color: .secondaryLabelColor))
        }

        let actions = NSStackView(views: [])
        actions.orientation = .horizontal
        actions.spacing = 8
        let id = row["id"] as? String ?? ""
        let available = strArr(row, "actions")
        if available.contains("approve") {
            actions.addArrangedSubview(button("Approve", "nilesApprove:", payload: id))
            actions.addArrangedSubview(button("Deny", "nilesDeny:", payload: id, destructive: true))
        } else if available.contains("undo") {
            actions.addArrangedSubview(button("Undo", "nilesUndo:", payload: id))
        }
        if !actions.views.isEmpty {
            block.addArrangedSubview(actions)
        }
        return block
    }

    // MARK: - Actions

    @objc private func servingChanged(_ sender: NSSwitch) {
        bridge.send("nilesSetServing:", with: NSNumber(value: sender.state == .on))
    }

    /// A button whose handler forwards to the host delegate by selector.
    @MainActor
    private final class ActionHandler: NSObject {
        weak var target: StatusItemController?
        let selectorName: String
        let payload: Any?
        init(target: StatusItemController?, selectorName: String, payload: Any?) {
            self.target = target
            self.selectorName = selectorName
            self.payload = payload
        }
        @objc func fire(_ sender: NSButton) {
            guard let target else { return }
            if let payload {
                target.send(selectorName, with: payload)
            } else {
                target.send(selectorName)
            }
        }
    }

    private func button(_ title: String, _ selectorName: String, payload: Any? = nil, destructive: Bool = false) -> NSButton {
        let handler = ActionHandler(target: bridge, selectorName: selectorName, payload: payload)
        handlers.append(handler)
        let b = NSButton(title: title, target: handler, action: #selector(ActionHandler.fire(_:)))
        b.bezelStyle = .rounded
        b.controlSize = .small
        b.font = .systemFont(ofSize: 10)
        if destructive { b.contentTintColor = .systemRed }
        return b
    }

    // MARK: - Small builders

    private func label(_ text: String, font: NSFont, color: NSColor = .labelColor) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = font
        l.textColor = color
        return l
    }
}

// MARK: - Host callbacks (send selector names the host registered)

extension StatusItemController {
    func send(_ action: String) {
        sendSelector(NSSelectorFromString(action), name: action, arg: nil)
    }

    func send(_ action: String, with arg: Any) {
        sendSelector(NSSelectorFromString(action), name: action, arg: arg)
    }

    private func sendSelector(_ selector: Selector, name: String, arg: Any?) {
        guard let delegate = hostDelegate else {
            Self.log.error("bridge: no host delegate — action \(name, privacy: .public) dropped")
            return
        }
        if arg != nil {
            delegate.perform(selector, with: arg)
        } else {
            delegate.perform(selector)
        }
    }
}

// MARK: - Snapshot accessors

private func i(_ dict: [String: Any], _ key: String) -> Int? { (dict[key] as? NSNumber)?.intValue }
private func arr(_ dict: [String: Any], _ key: String) -> [[String: Any]] {
    dict[key] as? [[String: Any]] ?? []
}
private func strArr(_ dict: [String: Any], _ key: String) -> [String] {
    dict[key] as? [String] ?? []
}
