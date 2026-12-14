import AppKit

@MainActor
final class InboxViewController: NSViewController {
    private enum Page: Equatable { case inbox, settings, activity, request(String), bulk }
    private var page = Page.inbox
    private var back = Page.inbox
    private var inbox = Inbox()
    private var expanded = Set<Int>()
    private var pinnedID: String?
    private var review: [Inbox.Request] = []
    private var excluded = Set<String>()
    private var opened = Set<String>()
    private var copied = false
    private var copyReset: Task<Void, Never>?
    private let width: CGFloat = 396
    private var document: NSView?
    private var scrolls: [String: NSScrollView] = [:]
    var send: ((InboxAction) -> Void)?
    var resize: ((NSSize) -> Void)?

    override func loadView() {
        view = NSView(frame: .init(x: 0, y: 0, width: width, height: 180))
        rebuild()
    }

    func update(_ next: Inbox) {
        guard inbox != next else { return }
        let previous = inbox
        inbox = next
        if let pinnedID, request(pinnedID)?.pending != true { self.pinnedID = nil }
        if page == .bulk && (next.busyID != nil || review.contains(where: { request($0.id) != $0 })) {
            page = .inbox
            resetReview()
        }
        if let id = next.focusID {
            back = .inbox
            navigate(.request(id))
            return
        }
        if let id = previous.busyID, next.busyID == nil {
            expanded.removeAll()
            if page == .inbox, request(id)?.needsAttention == true {
                back = .inbox
                page = .request(id)
            } else if page == .request(id), previous.busyAction == .decline || previous.busyAction == .approve,
                      let row = request(id), !row.pending, !row.needsAttention {
                page = .inbox
            }
        }
        if page == .inbox && pinnedID == nil && previous.pending.last?.id != next.pending.last?.id { expanded.removeAll() }
        if isViewLoaded { rebuild() }
    }

    func prepareToShow() {
        if isViewLoaded { rebuild() }
    }

    func didClose() {
        page = .inbox
        back = .inbox
        resetReview()
        expanded.removeAll()
    }

    private func request(_ id: String) -> Inbox.Request? { inbox.requests.first { $0.id == id } }
    private func navigate(_ destination: Page) {
        if destination != .bulk { resetReview() }
        page = destination
        expanded.removeAll()
        if isViewLoaded { rebuild() }
    }

    private var pageTitle: String {
        switch page {
        case .inbox: "Niles"
        case .bulk: review.first?.isUndo == true ? "Review Undos" : "Review Requests"
        case .settings: "Settings"
        case .activity: "Recent Activity"
        case .request(let id): request(id)?.pending == true ? "Review" : "Activity"
        }
    }

    private func rebuild() {
        let focused = (view.window?.firstResponder as? NSControl)?.identifier
        let offsets = scrolls.mapValues { $0.contentView.bounds.origin }
        scrolls.removeAll()
        let root = InboxColumn(width)
        let header = root.row(58)
        if page == .inbox {
            header.center(label("Niles", size: 20, weight: .semibold), x: 19)
            if inbox.access == "ready", inbox.busyID == nil, inbox.reviewable(undos: false).count > 1 {
                let all = button("Approve All…", color: .controlAccentColor) { $0.beginReview(undos: false) }
                all.identifier = .init("Approve All")
                all.setAccessibilityLabel("Approve All")
                all.fill = .controlAccentColor.withAlphaComponent(0.12)
                all.radius = 14
                header.center(all, x: width - all.frame.width - 55)
            }
            let gear = button("", symbol: "gearshape", color: .secondaryLabelColor) { $0.navigate(.settings) }
            gear.setAccessibilityLabel("Settings")
            gear.identifier = .init("Settings")
            gear.toolTip = "Settings"
            gear.fill = .labelColor.withAlphaComponent(0.08)
            gear.radius = 15
            gear.setFrameSize(.init(width: 30, height: 30))
            header.center(gear, x: width - 46)
        } else {
            header.center(button("Back", symbol: "chevron.left", color: .controlAccentColor) { owner in
                if case .request = owner.page { owner.navigate(owner.back) }
                else { owner.navigate(.inbox) }
            }, x: 12)
            let title = label(pageTitle, size: 16, weight: .semibold)
            header.center(title, x: (width - title.frame.width) / 2)
        }

        let body = InboxColumn(width, inset: 12)
        if page == .inbox, let result = inbox.result {
            let row = body.row(28)
            row.center(symbol("checkmark.circle.fill", color: .systemGreen), x: 7)
            row.center(label(result, weight: .medium), x: 30)
            body.gap(8)
        }
        if let problem = inbox.problem, page != .bulk {
            body.append(label(problem, color: .systemRed, width: body.available, wrap: true))
            body.gap(10)
        }
        switch page {
        case .bulk: reviewList(body)
        case .settings: settings(body)
        case .activity: history(body, recent: false)
        case .request(let id):
            if let item = request(id) { body.append(card(item)) }
            else { body.append(label("This request is no longer available.")) }
        case .inbox: overview(body)
        }
        body.gap(12)
        let screenHeight = (view.window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 700
        let height = min(500, max(200, screenHeight - 150))
        root.append(limited(body, height: height, key: pageTitle))
        if page == .inbox { footer(root) }
        if page == .bulk { reviewFooter(root) }

        // Use the measured document size for both AppKit's initial frame and
        // subsequent page transitions. Never size from the previous clip view.
        let size = root.frame.size
        document?.removeFromSuperview()
        document = root
        preferredContentSize = size
        // Once visible, only NSPopover may resize this view. Mutating its
        // frame first makes AppKit skip resizing the enclosing window.
        if view.window == nil { view.setFrameSize(size) }
        view.addSubview(root)
        resize?(size)
        for (key, offset) in offsets {
            if let scroll = scrolls[key] {
                var bounds = scroll.contentView.bounds
                bounds.origin = offset
                scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(bounds).origin)
            }
        }
        if let focused, let control = root.control(with: focused) { view.window?.makeFirstResponder(control) }
    }

    private func limited(_ column: InboxColumn, height: CGFloat, key: String) -> NSView {
        let result = column.limited(to: height)
        scrolls[key] = result as? NSScrollView
        return result
    }

    private func footer(_ root: InboxColumn) {
        let rule = NSBox(frame: .init(x: 0, y: 0, width: width - 12, height: 1))
        rule.boxType = .separator
        root.append(rule, centered: true)
        let row = root.row(49)
        row.center(button(copied ? "Copied" : "Copy Agent Prompt", symbol: copied ? "checkmark" : "doc.on.doc") {
            $0.copyPrompt()
        }, x: 12)
        let quit = button("Quit Niles") { $0.action(.quit) }
        quit.keyEquivalent = "q"
        quit.keyEquivalentModifierMask = [.command]
        quit.isEnabled = inbox.busyID == nil
        row.center(quit, x: width - quit.frame.width - 43)
        row.center(label("⌘Q", size: 12, color: .secondaryLabelColor), x: width - 40)
    }

    private func copyPrompt() {
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(inbox.prompt, forType: .string) else { return }
        copied = true
        rebuild()
        copyReset?.cancel()
        copyReset = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.copied = false
            self?.rebuild()
        }
    }

    private func overview(_ body: InboxColumn) {
        if inbox.access != "ready" {
            accessCard(body)
            body.gap(10)
        }
        // Oldest first keeps the decision under the pointer stable as other
        // requests arrive. Keep the approved item here until read-back finishes.
        let undos = inbox.reviewable(undos: true)
        if inbox.access == "ready", inbox.busyID == nil, undos.count > 1 {
            let row = body.row(32)
            row.center(label("\(undos.count) pending undos", weight: .medium), x: 8)
            row.trailing(button("Review Undos…", color: .controlAccentColor) { $0.beginReview(undos: true) })
            body.gap(8)
        }
        let active = inbox.busyID.flatMap(request) ?? pinnedID.flatMap(request) ?? inbox.pending.last
        if let active {
            body.append(card(active))
            let waiting = inbox.pending.reversed().filter { $0.id != active.id }
            if !waiting.isEmpty {
                section("Up Next", in: body)
                let list = InboxColumn(body.available)
                for item in waiting { activityRow(item, in: list) }
                body.append(limited(list, height: 144, key: "waiting"))
            }
        } else if inbox.access == "ready" {
            let empty = panel()
            let row = empty.row(32)
            row.center(tile("checkmark", color: .systemGreen, side: 31, muted: true), x: 0)
            row.center(label("Nothing to review", size: 15, weight: .semibold), x: 41)
            if inbox.requests.isEmpty {
                empty.append(label("Copy the prompt below and paste it into your agent on this Mac.",
                                   color: .secondaryLabelColor, width: empty.available, wrap: true), space: 10)
            }
            empty.gap(15)
            body.append(empty)
        }
        if expanded.isEmpty { history(body, recent: true) }
    }

    private func beginReview(undos: Bool) {
        guard inbox.busyID == nil else { return }
        review = inbox.reviewable(undos: undos)
        guard !review.isEmpty else { return }
        navigate(.bulk)
    }

    private func resetReview() {
        review.removeAll()
        excluded.removeAll()
        opened.removeAll()
    }

    private var selection: [Inbox.Request] { review.filter { !excluded.contains($0.id) } }

    private func reviewList(_ body: InboxColumn) {
        let count = selection.count
        let row = body.row(32)
        row.center(label("\(count) of \(review.count) selected", weight: .semibold), x: 8)
        row.trailing(button(count == review.count ? "Deselect All" : "Select All", color: .controlAccentColor) { owner in
            owner.excluded = owner.excluded.isEmpty ? Set(owner.review.map(\.id)) : []
            owner.rebuild()
        })
        let list = panel()
        for (index, item) in review.enumerated() {
            let checked = !excluded.contains(item.id)
            let open = opened.contains(item.id)
            let title = item.rename.map { $0.before + " → " + $0.after } ?? item.title
            let text = label(title, weight: .medium, color: item.destructive ? .systemRed : .labelColor,
                             width: list.available - 58, wrap: true)
            let row = list.row(max(38, text.frame.height + 20), space: index == 0 ? 0 : 12)
            let check = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleSelection(_:)))
            check.tag = index
            check.identifier = .init("select-" + item.id)
            check.state = checked ? .on : .off
            check.setAccessibilityLabel(title)
            check.sizeToFit()
            row.center(check, x: 0)
            row.place(text, x: 29, y: 0)
            row.place(label(item.client, size: 12, color: .secondaryLabelColor, width: text.frame.width),
                      x: 29, y: text.frame.height + 2)
            row.center(symbol(open ? "chevron.down" : "chevron.right", size: 11), x: row.available - 16)
            let disclosure = button("") { owner in
                if open { owner.opened.remove(item.id) } else { owner.opened.insert(item.id) }
                owner.rebuild()
            }
            disclosure.identifier = .init("details-" + item.id)
            disclosure.setAccessibilityLabel((open ? "Hide details for " : "Show details for ") + title)
            disclosure.frame = row.bounds.divided(atDistance: 26, from: .minXEdge).remainder
            row.addSubview(disclosure)
            if open {
                for group in item.groups {
                    for line in ([group.title] + group.lines) where !line.isEmpty {
                        list.append(label(line, size: 12, color: .secondaryLabelColor,
                                          width: text.frame.width, wrap: true), space: 5, centered: true)
                    }
                }
            }
        }
        list.gap(13)
        body.append(list, space: 9)
    }

    @objc private func toggleSelection(_ sender: NSButton) {
        guard page == .bulk, review.indices.contains(sender.tag) else { return }
        let id = review[sender.tag].id
        if sender.state == .on { excluded.remove(id) } else { excluded.insert(id) }
        rebuild()
    }

    private func reviewFooter(_ root: InboxColumn) {
        let selected = selection
        let destructive = selected.contains(where: \.destructive)
        let undoing = review.first?.isUndo == true
        if destructive {
            root.append(label("Includes removals. Review the highlighted items.", size: 12, color: .systemRed,
                              width: width - 40, wrap: true), centered: true)
        }
        let row = root.row(58)
        let verb = undoing ? "Undo" : "Approve"
        let noun = undoing ? "Change" : "Request"
        let title = "\(verb) \(selected.count) \(noun)\(selected.count == 1 ? "" : "s")"
        let confirm = button(title, color: .white) { owner in
            guard owner.page == .bulk, owner.selection == selected, owner.inbox.busyID == nil else { return }
            owner.navigate(.inbox)
            owner.send?(.init(kind: .approveAll, id: nil, ids: selected.map(\.id)))
        }
        confirm.fill = destructive ? .systemRed : .controlAccentColor
        confirm.radius = 16
        confirm.isEnabled = !selected.isEmpty && inbox.access == "ready" && inbox.busyID == nil
        confirm.setFrameSize(.init(width: width - 32, height: 33))
        row.center(confirm, x: 16)
    }

    private func accessCard(_ body: InboxColumn) {
        let box = panel()
        let failed = inbox.access == "failed"
        let empty = inbox.access == "empty"
        let loading = inbox.access == "loading"
        let title = loading ? "Opening Apple Home…" : failed ? "Niles couldn’t start" :
            empty ? "No homes found" : "Allow access to Apple Home"
        box.append(label(title, size: 15, weight: .semibold))
        if !loading {
            let hint = failed ? "Quit any other copy of Niles and try again." :
                empty ? "Add a home in Apple Home, then try again." : "Turn on Home access for Niles in Privacy & Security."
            box.append(label(hint, color: .secondaryLabelColor, width: box.available, wrap: true), space: 6)
            let row = box.row(29, space: 8)
            if !failed {
                row.center(button(empty ? "Open Home" : "Open System Settings", color: .controlAccentColor) { _ in
                    let id = empty ? "com.apple.Home" : "com.apple.systempreferences"
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                        NSWorkspace.shared.openApplication(at: url, configuration: .init())
                    }
                }, x: 0)
            }
            row.trailing(button("Try Again", color: .controlAccentColor) { $0.action(.retry) })
        }
        box.gap(15)
        body.append(box)
    }

    private func history(_ body: InboxColumn, recent: Bool) {
        let items = inbox.requests.filter { !$0.pending && $0.id != inbox.busyID }
        guard !items.isEmpty else { return }
        if recent {
            let heading = section("Recent Activity", in: body)
            if items.count > 2 {
                let show = button("Show All", symbol: "chevron.right", color: .controlAccentColor) { $0.navigate(.activity) }
                show.imagePosition = .imageTrailing
                heading.trailing(show)
            }
        }
        for item in items.prefix(recent ? 2 : items.count) { activityRow(item, in: body) }
    }

    private func activityRow(_ item: Inbox.Request, in body: InboxColumn) {
        let row = body.row(48)
        let name = item.needsAttention ? "exclamationmark.triangle.fill" : item.symbol
        let color: NSColor = item.needsAttention ? .systemRed : name == "moon.stars.fill" ? .systemPurple : .systemOrange
        row.center(tile(name, color: color, side: 31, muted: true), x: 9)
        let time = label(timestamp(item), size: 12, color: .secondaryLabelColor)
        let x = row.available - time.frame.width - 27
        let summary = item.rename.map { $0.before + " → " + $0.after } ?? item.title
        let title = item.pending ? summary : item.activityTitle
        row.center(label(title, weight: .medium, width: x - 54), x: 49)
        row.center(time, x: x)
        row.center(symbol("chevron.right", size: 10), x: row.available - 18)
        let overlay = button("") { owner in
            if item.pending && owner.page == .inbox {
                guard owner.inbox.busyID == nil else { return }
                owner.pinnedID = item.id
                owner.scrolls.removeAll()
                owner.navigate(.inbox)
            } else {
                owner.back = owner.page
                owner.navigate(.request(item.id))
            }
        }
        overlay.isEnabled = !item.pending || inbox.busyID == nil
        overlay.identifier = .init(item.id)
        overlay.frame = row.bounds
        overlay.toolTip = title
        overlay.setAccessibilityLabel(title + ", " + timestamp(item))
        row.addSubview(overlay)
    }

    private func timestamp(_ item: Inbox.Request) -> String {
        if item.date.timeIntervalSinceNow > -60 { return "Just now" }
        if Calendar.current.isDateInYesterday(item.date) { return "Yesterday" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: item.date, relativeTo: Date())
    }

    @discardableResult
    private func section(_ title: String, in body: InboxColumn) -> InboxColumn {
        let heading = body.row(32, space: 11)
        heading.center(label(title, weight: .semibold, color: .secondaryLabelColor), x: 8)
        return heading
    }

    private func panel() -> InboxColumn {
        let panel = InboxColumn(width - 24, inset: 15, fill: .labelColor.withAlphaComponent(0.075))
        panel.gap(14)
        return panel
    }

    private func settings(_ body: InboxColumn) {
        let notifications = panel()
        let row = notifications.row(28)
        row.center(tile("bell.fill", color: .systemRed, side: 28), x: 0)
        let title = "Notify me about new requests"
        row.center(label(title, weight: .medium), x: 38)
        let toggle = NSSwitch()
        toggle.sizeToFit()
        toggle.state = inbox.notifications ? .on : .off
        toggle.identifier = .init("Notifications")
        toggle.setAccessibilityLabel(title)
        toggle.target = self
        toggle.action = #selector(toggleNotifications)
        row.trailing(toggle)
        notifications.gap(14)
        body.append(notifications)

        section("Agent Setup", in: body)
        let setup = panel()
        let prompt = setup.row(28)
        prompt.center(tile("terminal.fill", color: .systemGray, side: 28), x: 0)
        prompt.center(label("Agent Prompt", weight: .medium), x: 38)
        prompt.trailing(button(copied ? "Copied" : "Copy", color: .controlAccentColor) { $0.copyPrompt() })
        setup.append(label("Paste the prompt into your agent on this Mac.", color: .secondaryLabelColor,
                           width: setup.available, wrap: true), space: 12)
        setup.gap(14)
        body.append(setup)

        section("Home Access", in: body)
        let home = panel()
        let connection = home.row(28)
        connection.center(tile("house.fill", side: 28), x: 0)
        let status = inbox.access == "ready" ? "Connected" : inbox.access == "loading" ? "Connecting…" : "Unavailable"
        connection.trailing(label(status, size: 12, color: .secondaryLabelColor))
        connection.center(label(inbox.home.isEmpty ? "Apple Home" : inbox.home, weight: .medium, width: 190), x: 38)
        home.append(label("While Niles is open, apps on this Mac can read your home. You approve every change.",
                          color: .secondaryLabelColor, width: home.available, wrap: true), space: 12)
        home.gap(14)
        body.append(home)
    }

    @objc private func toggleNotifications() { action(.notifications) }
    private func action(_ kind: InboxAction.Kind, _ id: String? = nil) { send?(.init(kind: kind, id: id)) }

    private func card(_ item: Inbox.Request) -> NSView {
        let box = panel()
        let working = inbox.busyID == item.id
        let reviewing = item.pending || (working && (inbox.busyAction == .approve || inbox.busyAction == .approveAll))
        let time = label(timestamp(item), size: 12, color: .secondaryLabelColor)
        let title = label(item.title, size: 15, weight: .semibold,
                          width: box.available - time.frame.width - 60, wrap: true)
        let heading = box.row(max(39, title.frame.height + 19))
        heading.center(tile(item.symbol, color: item.destructive ? .systemRed : .systemOrange), x: 0)
        heading.place(title, x: 49, y: 0)
        heading.place(label(item.client, size: 12, color: .secondaryLabelColor, width: title.frame.width),
                      x: 49, y: title.frame.height + 2)
        heading.trailing(time)
        if reviewing { heading.toolTip = "Expires " + item.expiry.formatted(date: .abbreviated, time: .shortened) }
        if !reviewing {
            box.append(label(item.status, weight: .medium, color: item.needsAttention ? .systemOrange : .secondaryLabelColor,
                             width: box.available, wrap: true), space: 12)
        }
        if item.destructive && reviewing && !working {
            box.append(label("Review what will be removed before continuing.", color: .systemRed,
                             width: box.available, wrap: true), space: 10)
        }
        if let note = item.note, !working {
            box.append(label(note, color: .systemRed, width: box.available, wrap: true), space: 9)
        }
        if let rename = item.rename {
            let diff = NSMutableAttributedString(string: rename.before + "  →  ", attributes: [
                .foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 18)
            ])
            diff.append(NSAttributedString(string: rename.after, attributes: [
                .foregroundColor: NSColor.labelColor, .font: NSFont.systemFont(ofSize: 18, weight: .semibold)
            ]))
            let field = NSTextField(wrappingLabelWithString: "")
            field.attributedStringValue = diff
            let area = NSRect(x: 0, y: 0, width: box.available, height: .greatestFiniteMagnitude)
            field.setFrameSize(.init(width: box.available, height: ceil(field.cell?.cellSize(forBounds: area).height ?? 24)))
            box.append(field, space: 15)
        } else if let route = item.route {
            box.append(label(route, size: 15, weight: .medium, width: box.available, wrap: true), space: 12)
        }
        if working {
            workingState(item, in: box)
        } else {
            details(item, in: box)
            decisions(item, in: box)
        }
        box.gap(14)
        return box
    }

    private func details(_ item: Inbox.Request, in box: InboxColumn) {
        let document = InboxColumn(box.available)
        for (index, group) in item.groups.enumerated() {
            if item.rename != nil && group.title.isEmpty { continue }
            if item.route != nil && item.moveCount == 1 && item.pending { continue }
            if !group.title.isEmpty {
                let open = expanded.contains(index)
                let singleGroup = item.pending && item.groups.count == 1 && item.moveCount > 1 && item.route != nil
                let title = singleGroup ? (open ? "Hide Changes" : "Show Changes") : group.title
                let toggle = button(title, symbol: open ? "chevron.down" : "chevron.right", color: .controlAccentColor) {
                    if open { $0.expanded.remove(index) } else { $0.expanded.insert(index) }
                    $0.rebuild()
                }
                toggle.identifier = .init("group-\(index)")
                toggle.toolTip = group.title
                toggle.lineBreakMode = .byTruncatingTail
                toggle.alignment = .left
                toggle.setFrameSize(.init(width: document.available - 10, height: 27))
                document.append(toggle)
                if !open { continue }
            }
            for value in group.lines {
                document.append(label(value, width: document.available - 12, wrap: true), space: 7)
            }
        }
        if document.frame.height > 0 { box.append(limited(document, height: 168, key: item.id), space: 10) }
    }

    private func workingState(_ item: Inbox.Request, in box: InboxColumn) {
        var title: String
        switch inbox.busyAction {
        case .approveAll:
            let verb = item.isUndo ? "Undoing" : "Applying"
            title = "\(verb) \(inbox.bulkIndex + 1) of \(inbox.bulkCount)…"
        case .approve:
            title = item.workingTitle
            if item.moveCount > 1 && item.tracksMoves {
                let bar = NSProgressIndicator(frame: .init(x: 0, y: 0, width: box.available, height: 8))
                bar.isIndeterminate = false
                bar.maxValue = Double(item.moveCount)
                bar.doubleValue = Double(inbox.completedMoves)
                box.append(bar, space: 14)
                title = inbox.completedMoves >= item.moveCount ? "Checking Apple Home…" :
                    "Moving device \(inbox.completedMoves + 1) of \(item.moveCount)…"
            }
        case .decline: title = "Declining…"
        case .undo, .resume: title = "Preparing review…"
        default: title = "Checking Apple Home…"
        }
        let row = InboxColumn(box.available, fill: .labelColor.withAlphaComponent(0.08))
        row.gap(32)
        let text = label(title, weight: .semibold)
        let x = (row.available - text.frame.width) / 2
        row.center(symbol("list.bullet.below.rectangle", size: 14, color: .labelColor), x: x - 25)
        row.center(text, x: x)
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.sizeToFit()
        spinner.startAnimation(nil)
        row.center(spinner, x: x + text.frame.width + 6)
        box.append(row, space: 17)
    }

    private func decisions(_ item: Inbox.Request, in box: InboxColumn) {
        var buttons: [(String, InboxAction.Kind)] = []
        if item.pending {
            buttons.append(("Decline", .decline))
            if item.note == nil && inbox.access == "ready" { buttons.append((item.action, .approve)) }
        } else {
            if item.canUndo { buttons.append(("Undo…", .undo)) }
            if item.canResume {
                let noun = item.remaining == 1 ? "Change" : "Changes"
                buttons.append(("Review \(item.remaining) \(noun)", .resume))
            }
            if item.unconfirmed { buttons.append(("Check Again", .check)) }
        }
        guard !buttons.isEmpty else { return }
        let row = box.row(32, space: 17)
        let width = (row.available + 9) / CGFloat(buttons.count) - 9
        for (index, (title, kind)) in buttons.enumerated() {
            let primary = kind == .approve || kind == .resume
            let control = button(title, color: primary ? .white : .labelColor) { $0.action(kind, item.id) }
            control.fill = primary ? (item.destructive && kind == .approve ? .systemRed : .controlAccentColor)
                : .labelColor.withAlphaComponent(0.10)
            control.radius = 16
            control.isEnabled = inbox.busyID == nil
            control.setFrameSize(.init(width: width, height: 32))
            row.center(control, x: CGFloat(index) * (width + 9))
        }
    }
}
