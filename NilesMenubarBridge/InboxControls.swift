import AppKit

extension NSView {
    func control(with identifier: NSUserInterfaceItemIdentifier) -> NSControl? {
        if let control = self as? NSControl, control.identifier == identifier { return control }
        for child in subviews {
            if let control = child.control(with: identifier) { return control }
        }
        return nil
    }
}

/// A fixed-width document measured top to bottom before the popover is resized.
/// Only documents taller than their allotted space need a scroll view.
@MainActor
final class InboxColumn: NSView {
    override var isFlipped: Bool { true }
    let inset: CGFloat
    var available: CGFloat { bounds.width - 2 * inset }
    private var fill: NSColor?
    private var radius: CGFloat = 0

    init(_ width: CGFloat, inset: CGFloat = 0, fill: NSColor? = nil, radius: CGFloat = 16) {
        self.inset = inset
        self.fill = fill
        self.radius = radius
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 0))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let fill else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        fill.setFill()
        path.fill()
        NSColor.labelColor.withAlphaComponent(0.06).setStroke()
        path.stroke()
    }

    func gap(_ height: CGFloat) { setFrameSize(.init(width: bounds.width, height: bounds.height + height)) }

    func place(_ child: NSView, x: CGFloat, y: CGFloat) {
        child.setFrameOrigin(.init(x: round(x), y: round(y)))
        addSubview(child)
    }

    func append(_ child: NSView, space: CGFloat = 0, centered: Bool = false) {
        gap(space)
        place(child, x: centered ? (bounds.width - child.frame.width) / 2 : inset, y: bounds.height)
        gap(child.frame.height)
    }

    func row(_ height: CGFloat, space: CGFloat = 0) -> InboxColumn {
        let row = InboxColumn(available)
        row.gap(height)
        append(row, space: space)
        return row
    }

    func center(_ view: NSView, x: CGFloat) {
        place(view, x: x, y: (bounds.height - view.frame.height) / 2)
    }

    func trailing(_ child: NSView) { center(child, x: bounds.width - child.frame.width) }

    func limited(to height: CGFloat) -> NSView {
        guard bounds.height > height else { return self }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: bounds.width, height: height))
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = self
        scroll.contentView.scroll(to: .zero)
        return scroll
    }
}

@MainActor
final class InboxButton: NSButton {
    var handler: (() -> Void)?
    var fill: NSColor?
    var radius: CGFloat = 9
    private var hovering = false
    private var tracking: NSTrackingArea?

    @objc func invoke() { handler?() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        if let fill {
            (isEnabled ? fill : NSColor.quaternaryLabelColor).setFill()
            path.fill()
        }
        if isEnabled && (hovering || isHighlighted) {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.14 : 0.07).setFill()
            path.fill()
        }
        super.draw(dirtyRect)
    }
}

@MainActor
extension InboxViewController {
    func label(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular,
               color: NSColor = .labelColor, width: CGFloat? = nil, wrap: Bool = false) -> NSTextField {
        let field = wrap ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
        field.textColor = color
        field.font = .systemFont(ofSize: size, weight: weight)
        field.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
        field.sizeToFit()
        if let width {
            let box = NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
            let height = wrap ? ceil(field.cell?.cellSize(forBounds: box).height ?? field.frame.height) : field.frame.height
            if !wrap && field.frame.width > width { field.toolTip = text }
            field.setFrameSize(.init(width: width, height: height))
        }
        return field
    }

    func symbol(_ name: String, size: CGFloat = 14, color: NSColor = .secondaryLabelColor) -> NSImageView {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "house.fill", accessibilityDescription: nil)!
        let view = NSImageView(image: image)
        view.symbolConfiguration = .init(pointSize: size, weight: .medium)
        view.contentTintColor = color
        view.sizeToFit()
        return view
    }

    func tile(_ name: String, color: NSColor = .systemOrange, side: CGFloat = 39, muted: Bool = false) -> NSView {
        let tile = InboxColumn(side, fill: muted ? color.withAlphaComponent(0.15) : color,
                               radius: muted ? side / 2 : side * 0.29)
        tile.gap(side)
        let glyph = symbol(name, size: side * (muted ? 0.46 : 0.52), color: muted ? color : .white)
        tile.center(glyph, x: (side - glyph.frame.width) / 2)
        return tile
    }

    func button(_ title: String, symbol: String? = nil, color: NSColor = .labelColor,
                action: @escaping (InboxViewController) -> Void) -> InboxButton {
        let button = InboxButton()
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.title = title
        button.font = .systemFont(ofSize: 13, weight: .medium)
        button.identifier = .init(title)
        button.contentTintColor = color
        button.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: color, .font: button.font!])
        if let symbol {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
            button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
            button.imageHugsTitle = true
        }
        button.sizeToFit()
        button.setFrameSize(.init(width: ceil(button.frame.width) + 12, height: 29))
        button.handler = { [weak self] in if let self { action(self) } }
        button.target = button
        button.action = #selector(InboxButton.invoke)
        return button
    }

    func disclosure(in row: InboxColumn, title: String, id: String, open: Bool,
                    leadingInset: CGFloat = 0, action: @escaping (InboxViewController) -> Void) {
        let chevron = symbol(open ? "chevron.down" : "chevron.right", size: 11)
        row.center(chevron, x: row.available - 12 - chevron.frame.width / 2)
        let toggle = button("", action: action)
        toggle.identifier = .init(id)
        toggle.setAccessibilityLabel((open ? "Hide details for " : "Show details for ") + title)
        toggle.setAccessibilityExpanded(open)
        toggle.frame = row.bounds.divided(atDistance: leadingInset, from: .minXEdge).remainder
        row.addSubview(toggle)
    }
}
