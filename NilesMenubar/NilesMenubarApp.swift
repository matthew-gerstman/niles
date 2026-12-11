#if os(macOS)
import SwiftUI
import NilesCore

/// The W6 menubar app (spec art_nM0AhJg8): the approval queue in the menu
/// bar. A MenuBarExtra popover over the same `LiveNilesStore` the phone
/// uses — it stages nothing on its own and applies nothing without
/// approval; every decision routes through the proposal pipeline's core.
///
/// This target builds ONLY for Mac Catalyst (`SUPPORTS_MACCATALYST` in
/// project.yml; build with
/// `-destination 'platform=macOS,variant=Mac Catalyst'`). The `os(macOS)`
/// guard is true under Catalyst and keeps the file compiling on any
/// iOS-host build of the target, where `MenuBarExtra` does not exist.
/// Provisioning rides the existing `com.gerstman.niles` App ID with the
/// HomeKit entitlement (the Dec 10 Catalyst spike's verified combination).
@main
struct NilesMenubarApp: App {
    @State private var store: LiveNilesStore

    init() {
        _store = State(initialValue: MenubarEnvironment.shared)
    }

    var body: some Scene {
        MenuBarExtra {
            MenubarQueueView(store: store)
                // Launch handoff: start the poll loop and serve per the
                // persisted consent answer — the same gate the phone's
                // scene phase uses. The popover's Serving toggle is the
                // consent surface on the Mac.
                .task { await store.handleScene(isActive: true) }
        } label: {
            MenubarLabel(count: store.queue.pendingProposals.count)
        }
        .menuBarExtraStyle(.window)
    }
}

/// The menu-bar item: queue state at a glance. A count when proposals are
/// staged; the house glyph alone when the queue is clear.
struct MenubarLabel: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Label("\(String(count))", systemImage: "house.fill")
        } else {
            Label("Niles", systemImage: "house")
        }
    }
}
#endif
