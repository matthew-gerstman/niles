import SwiftUI
import NilesCore

/// The ambient home screen — the screen the TV rests on. Reads from across
/// the room in the tvOS top-shelf idiom: three full-width focusable cards
/// (Serving, Queue, Pairing) over a black field, plus a Settings entry.
/// Pressing the Queue card opens the review shelf; a proposal arriving while
/// the TV rests here opens it directly — the newest staged proposal expands
/// into the review pane without a notification to swipe away. The TV's whole
/// job right now is this queue.
struct TVHomeScreen: View {
    @State var store: LiveNilesStore

    /// The review shelf (queue + detail pane), opened by the Queue card or by
    /// a proposal arriving. One presentation for both, so the arrival path and
    /// the tap path share the exact same pane.
    @State private var showQueue = false
    @State private var showSettings = false
    /// Screenshot hook: `-UIProposalDetail <id|tool>` opens the review shelf
    /// directly on that proposal (same fallback chain as the iOS root).
    @State private var detailJump: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 40) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Niles")
                    .font(.system(size: 64, weight: .bold))
                Text(store.dashboard.endpoint)
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 36) {
                TVCardButton {
                    // The status card routes to Settings — the fix path for
                    // a server that is off, the state surface when it is on.
                    showSettings = true
                } label: {
                    TVCardBody(
                        title: "Serving",
                        icon: store.dashboard.serverIsRunning ? "wifi.router" : "wifi.slash",
                        value: store.dashboard.serverIsRunning ? "On" : "Off",
                        detail: store.dashboard.serverIsRunning
                            ? "\(store.dashboard.homeName) · \(store.dashboard.connectedAgents.count) connected"
                            : "Off — enable in Settings"
                    )
                }

                TVCardButton {
                    showQueue = true
                } label: {
                    TVQueueCardBody(queue: store.queue)
                }

                TVCardButton {
                    showSettings = true
                } label: {
                    TVCardBody(
                        title: "Pairing",
                        icon: "numeric",
                        value: store.pairing.pairingCode ?? "—",
                        detail: "Enter this code in your agent to pair it"
                    )
                }
            }

            TVCardButton {
                showSettings = true
            } label: {
                Label("Settings", systemImage: "gearshape")
                    .font(.title3.weight(.semibold))
                    .padding(.vertical, 20)
                    .padding(.horizontal, 36)
            }
        }
        .padding(60)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Arrival surfacing: a proposal staged while the TV rests here opens
        // the review shelf directly. Only when nothing is presented — the
        // user may already be reviewing; the shelf's own focus rules show
        // the newest staged proposal first.
        .onChange(of: store.queue.pendingProposals.count) { _, count in
            guard count > 0, !showQueue, !showSettings else { return }
            showQueue = true
        }
        .task {
            // Screenshot hook: open the review shelf on one proposal directly.
            if let target = LaunchArguments.uiProposalDetail {
                detailJump = target
                showQueue = true
            }
            // Screenshot hook: -UITabSelect settings opens Settings directly
            // (same flag the iOS root uses for tab selection).
            if LaunchArguments.uiTabSelect == "settings" {
                showSettings = true
            }
        }
        .fullScreenCover(isPresented: $showQueue) {
            TVQueueShelf(store: store, initialSelection: detailJump)
        }
        .fullScreenCover(isPresented: $showSettings) {
            TVSettingsScreen(store: store)
        }
    }
}

// MARK: - Card building blocks

/// A focusable card: the standard tvOS card button style (lift + shine on
/// focus) over an ambient card body. The whole card is one focus target.
struct TVCardButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(action: action) {
            label
        }
        .buttonStyle(.card)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The shared ambient card body: icon + title, a large value line, and a
/// detail line — legible from across the room.
struct TVCardBody: View {
    let title: String
    let icon: String
    let value: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(title, systemImage: icon)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 54, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.4)
            Text(detail)
                .font(.headline)
                .foregroundStyle(.secondary)
        }
        .padding(28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28))
    }
}

/// The Queue card body: pending count as the big value; the newest staged
/// proposal's title as the detail line, so a resting TV shows what needs a
/// decision without being touched. An empty queue says what an empty queue
/// means.
struct TVQueueCardBody: View {
    let queue: LiveQueueStore

    private var newest: NilesProposal? {
        queue.pendingProposals.first
    }

    var body: some View {
        TVCardBody(
            title: "Queue",
            icon: "tray.full",
            value: queue.pendingProposals.isEmpty
                ? "Clear"
                : "\(queue.pendingProposals.count) awaiting review",
            detail: newest?.title ?? "Staged changes appear here for your approval"
        )
    }
}

#Preview("Home") {
    TVHomeScreen(
        store: LiveNilesStore(
            coordinator: ServerCoordinator(homeKitService: FakeHomeKitService(graph: .demoFixture)),
            notifier: .disabled
        )
    )
}
