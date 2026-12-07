import SwiftUI
import NilesCore

/// tvOS Settings: the serving toggle (the consent surface — on records
/// approval, off records denial, per the iOS Server section's contract), the
/// pairing code at TV scale, and the paired agents with revoke. The same
/// store calls as the iOS HomeScreen sections; no new pipeline code.
struct TVSettingsScreen: View {
    @State var store: LiveNilesStore
    @Environment(\.dismiss) private var dismiss

    /// The paired agent awaiting revoke confirmation — the remote's select
    /// button needs a guard rail before a credential dies.
    @State private var pendingRevoke: PairedAgentRow?
    @State private var serverToggle = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 36) {
                HStack {
                    Text("Settings")
                        .font(.largeTitle.bold())
                    Spacer()
                    Button("Done") { dismiss() }
                }

                // Serving: the toggle is the kill switch AND the consent
                // surface. Its binding mirrors the iOS Server section's:
                // flipping it writes the persisted approval either way.
                HStack(spacing: 28) {
                    Image(systemName: store.dashboard.serverIsRunning ? "wifi.router" : "wifi.slash")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Serving")
                            .font(.title2.bold())
                        Text(store.dashboard.serverIsRunning
                            ? "Paired agents on this network can reach \(store.dashboard.endpoint)"
                            : "Off — paired agents cannot connect")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $serverToggle)
                        .labelsHidden()
                        .onChange(of: serverToggle) { _, running in
                            store.dashboard.setServerRunning(running)
                        }
                }
                .padding(28)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))

                // Pairing: the TV is the display, the agent's operator does
                // the typing. Digits at the largest scale in the app.
                VStack(alignment: .leading, spacing: 16) {
                    Text("Pairing code")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if let code = store.pairing.pairingCode {
                        Text(code)
                            .font(.system(size: 96, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    } else {
                        Text("Minting a code…")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    }
                    Text("Enter this six-digit code in your agent to pair it. A new code appears after it expires.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(28)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))

                pairedAgentsSection

                Spacer(minLength: 0)
            }
            .padding(60)
        }
        .onAppear {
            serverToggle = store.dashboard.serverIsRunning
        }
        .onChange(of: store.dashboard.serverIsRunning) { _, running in
            serverToggle = running
        }
        .confirmationDialog(
            "Revoke \(pendingRevoke?.name ?? "this agent")?",
            isPresented: Binding(
                get: { pendingRevoke != nil },
                set: { if !$0 { pendingRevoke = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Revoke", role: .destructive) {
                if let agent = pendingRevoke {
                    Task { await store.pairing.revokeAgent(agent.id) }
                }
                pendingRevoke = nil
            }
            Button("Cancel", role: .cancel) { pendingRevoke = nil }
        } message: {
            Text("The agent loses access immediately and any live session closes.")
        }
    }

    /// Paired agents paired since launch — the iOS list's launch filter, with
    /// revoke behind a confirmation. Empty state names what an empty list
    /// means (nothing paired this session), never a blank block.
    @ViewBuilder private var pairedAgentsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Paired agents")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
            if store.pairing.pairedAgents.isEmpty {
                Text("No agents paired since launch. Pair one with the code above.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.pairing.pairedAgents) { agent in
                    HStack(spacing: 20) {
                        Image(systemName: agent.sessions.isEmpty ? "person.crop.circle" : "person.crop.circle.badge.checkmark")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(agent.name)
                                .font(.title3.bold())
                            Text(agent.sessions.isEmpty
                                ? "Paired \(agent.pairedAt.formatted(date: .abbreviated, time: .shortened))"
                                : "Active · \(agent.sessions.count) session\(agent.sessions.count == 1 ? "" : "s")")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Revoke", role: .destructive) {
                            pendingRevoke = agent
                        }
                        .tint(.red)
                    }
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                }
            }
        }
        .padding(28)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
    }
}
