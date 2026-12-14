import UIKit
import NilesCore
import UserNotifications

@main
@MainActor
final class NilesMenubarApp: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    static func main() {
        UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv,
                          NSStringFromClass(UIApplication.self), NSStringFromClass(Self.self))
    }

    private let environment = MenubarEnvironment()
    private var bridge: NSObject?
    private var inbox = Inbox()
    private var known = Set<String>()
    private var expiry: Task<Void, Never>?
    private var generation = 0
    private var decisionDates: [String: Date] = [:]
    private var starting = false
    private let notificationsKey = "notifyOnRequest"

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let url = Bundle.main.builtInPlugInsURL?.appendingPathComponent("NilesMenubarBridge.bundle")
        guard let url, let bundle = Bundle(url: url), bundle.load(),
              let type = bundle.classNamed("StatusItemController") as? NSObject.Type else {
            NSLog("Niles could not load its menu bar. Local access remains closed.")
            return false
        }
        let controller = type.init()
        bridge = controller
        let start = NSSelectorFromString("startWithDelegate:")
        guard controller.responds(to: start), controller.responds(to: NSSelectorFromString("render:")) else { return false }
        controller.perform(start, with: self)
        UNUserNotificationCenter.current().delegate = self
        inbox.notifications = !environment.isFixture && UserDefaults.standard.bool(forKey: notificationsKey)
        let skill = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Skills/niles/SKILL.md")
        inbox.prompt = "Read the Niles skill at “\(skill.path)” and use its bundled command to check my Apple Home. I’ll review changes in Niles."
        render()
        Task {
            known = Set(await environment.store.allProposals().map(\.id))
            observeStatus()
            await startHost()
            for await _ in environment.store.changes { await refresh() }
        }
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = NilesMenubarSceneDelegate.self
        return config
    }

    private func startHost() async {
        guard !starting else { return }
        starting = true
        defer { starting = false }
        inbox.problem = nil
        await environment.events.beginCapture()
        await environment.service?.startEventCapture(into: environment.events, subscribe: true)
        await environment.coordinator.start()
        await refresh()
        if let manager = environment.service {
            for _ in 0..<30 {
                let state = await manager.availability()
                if state != "loading" && state != "empty" { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
            await refresh()
        }
    }

    private func observeStatus() {
        withObservationTracking {
            _ = environment.coordinator.status
        } onChange: { [weak self] in
            Task { @MainActor in
                await self?.refresh()
                self?.observeStatus()
            }
        }
    }

    private func refresh() async {
        generation += 1
        let revision = generation
        let store = environment.store
        let proposals = await store.allProposals()
        let undo = await store.undoableIDs
        let resume = await store.resumableIDs
        let progress = await store.moveProgress
        let access = await environment.service?.availability() ?? "ready"
        var home = environment.isFixture ? "Sample Home" : ""
        if let manager = environment.service, access == "ready" {
            home = await manager.homeLabel()
        }
        guard revision == generation else { return }
        if case .failed = environment.coordinator.status { inbox.access = "failed" }
        else { inbox.access = access }
        inbox.home = home
        if let id = inbox.busyID, let count = progress[id] {
            inbox.completedMoves = max(inbox.completedMoves, count)
        }
        let byID = Dictionary(proposals.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        inbox.requests = proposals.map { proposal in
            var row = Inbox.Request(proposal, canUndo: undo.contains(proposal.id), canResume: resume.contains(proposal.id),
                                    original: proposal.revertsProposalId.flatMap { byID[$0] })
            if let decision = decisionDates[row.id], !row.pending { row.date = decision }
            return row
        }.sorted { $0.date > $1.date }
        for request in inbox.pending where known.insert(request.id).inserted && inbox.notifications {
            let content = UNMutableNotificationContent()
            content.title = "Review a change in Niles"
            content.body = request.title
            try? await UNUserNotificationCenter.current().add(.init(identifier: request.id, content: content, trigger: nil))
        }
        expiry?.cancel()
        if let next = inbox.pending.map(\.expiry).min() {
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(max(0.1, next.timeIntervalSinceNow))) } catch { return }
                await self?.refresh()
            }
        }
        render()
    }

    private func render() {
        if let data = try? JSONEncoder().encode(inbox) {
            bridge?.perform(NSSelectorFromString("render:"), with: data as NSData)
            inbox.focusID = nil
        }
    }

    @objc func performAction(_ data: NSData) {
        guard let action = try? JSONDecoder().decode(InboxAction.self, from: data as Data) else { return }
        Task { await handle(action) }
    }

    private func handle(_ action: InboxAction) async {
        let store = environment.store
        switch action.kind {
        case .sleep:
            await environment.events.endCapture()
            return
        case .wake:
            await environment.events.beginCapture()
            await refresh()
            return
        case .quit:
            guard inbox.busyID == nil else { return }
            await environment.coordinator.stop()
            await environment.events.endCapture()
            bridge?.perform(NSSelectorFromString("terminate"))
            return
        case .retry:
            await startHost()
            return
        case .notifications:
            inbox.problem = nil
            if environment.isFixture {
                inbox.notifications.toggle()
                render()
                return
            }
            if inbox.notifications { inbox.notifications = false }
            else {
                inbox.notifications = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true
                if !inbox.notifications { inbox.problem = "Allow Niles notifications in System Settings." }
            }
            UserDefaults.standard.set(inbox.notifications, forKey: notificationsKey)
            render()
            return
        default: break
        }
        guard inbox.busyID == nil else { return }
        inbox.result = nil
        if action.kind == .approveAll {
            guard let ids = action.ids, let first = ids.first, inbox.access == "ready",
                  let row = inbox.pending.first(where: { $0.id == first }) else { return }
            let selection = Set(ids)
            let candidates = inbox.reviewable(undos: row.isUndo)
            guard candidates.filter({ selection.contains($0.id) }).map(\.id) == ids else {
                inbox.problem = "Your selection changed. Review the requests again."
                render()
                return
            }
            await applyReviewed(ids, undoing: row.isUndo)
            return
        }
        guard let id = action.id else { return }
        inbox.busyID = id
        inbox.busyAction = action.kind
        inbox.completedMoves = 0
        inbox.problem = nil
        render()
        do {
            switch action.kind {
            case .approve:
                // Keep the acknowledgement legible even for a fast local write.
                // The store publishes its real result immediately to agents.
                let earliestDismissal = ContinuousClock.now + .milliseconds(550)
                let result = try await store.approve(id: id)
                decisionDates[id] = Date()
                if result.state == .executed {
                    inbox.completedMoves = result.entries.count
                    try? await Task.sleep(until: earliestDismissal, clock: .continuous)
                }
            case .decline:
                _ = try await store.deny(id: id)
                decisionDates[id] = Date()
            case .check: _ = try await store.reconfirm(id: id)
            case .undo: inbox.focusID = try await store.stageUndo(proposalId: id).id
            case .resume: inbox.focusID = try await store.reviewRemaining(id: id).id
            default: break
            }
        } catch {
            inbox.problem = message(for: error)
        }
        inbox.busyID = nil
        inbox.busyAction = nil
        await refresh()
    }

    private func applyReviewed(_ ids: [String], undoing: Bool) async {
        inbox.busyID = ids[0]
        inbox.busyAction = .approveAll
        inbox.bulkCount = ids.count
        inbox.problem = nil
        do {
            let results = try await environment.store.approveReviewed(ids: ids) { [weak self] id, completed in
                await self?.showProgress(id, completed: completed)
            }
            if let last = results.last { decisionDates[last.id] = Date() }
            if let last = results.last, !last.isCleanlyApplied {
                inbox.problem = "Stopped at request \(results.count) of \(ids.count). Check the result before continuing."
                inbox.focusID = last.id
            } else {
                let noun = results.count == 1 ? "request" : "requests"
                inbox.result = "\(results.count) \(noun) \(undoing ? "undone" : "applied")"
            }
        } catch {
            inbox.problem = "Stopped after \(inbox.bulkIndex) of \(ids.count). " + message(for: error)
            inbox.focusID = inbox.busyID
        }
        inbox.busyID = nil
        inbox.busyAction = nil
        inbox.bulkCount = 0
        inbox.bulkIndex = 0
        await refresh()
    }

    private func showProgress(_ id: String, completed: Int) {
        if completed > 0, let previous = inbox.busyID { decisionDates[previous] = Date() }
        inbox.busyID = id
        inbox.completedMoves = 0
        inbox.bulkIndex = completed
        render()
    }

    private func message(for error: Error) -> String {
        switch error {
        case ProposalStoreError.invalidArguments(let detail): return detail
        case ProposalStoreError.undoConflict: return "This change no longer matches Apple Home. Nothing was undone."
        case ProposalStoreError.proposalNotPending, ProposalStoreError.proposalNotFound:
            return "This request is no longer pending."
        case ProposalStoreError.homeReadFailed: return "Couldn’t read Apple Home. Check Home access and try again."
        case ProposalPlanner.PlannerError.noChange(let reason): return "Nothing to change. " + reason
        case let error as ProposalPlanner.PlannerError: return error.message
        default: return "Couldn’t complete the request. Check its status in Recent Activity."
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier
        await openRequest(id)
    }

    private func openRequest(_ id: String) {
        inbox.focusID = id
        render()
        bridge?.perform(NSSelectorFromString("showInbox"))
    }
}
