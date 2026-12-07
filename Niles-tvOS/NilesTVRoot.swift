import SwiftUI
import NilesCore

/// The tvOS root: the first-open serving consent sheet over the ambient home
/// screen. The consent flow is the iOS one in tvOS idiom — same question,
/// same persisted answer, same never-re-prompt rule; the answer (Approve /
/// Not Now) dismisses the sheet by flipping the store state the binding
/// reads. Not interactively dismissible: an unanswered question means the
/// scene guard keeps serving off, and the TV must say why nothing serves.
struct NilesTVRoot: View {
    @State var store: LiveNilesStore

    var body: some View {
        ZStack {
            // Full-bleed ambient background: the TV rests on this screen.
            Color.black.ignoresSafeArea()
            TVHomeScreen(store: store)
        }
        .sheet(isPresented: Binding(
            get: { store.dashboard.needsServingConsent },
            set: { _ in }
        )) {
            TVServingConsentSheet(dashboard: store.dashboard)
                .interactiveDismissDisabled()
        }
    }
}

/// First-open serving consent, tvOS idiom — the iOS sheet's copy and actions
/// over focusable full-width buttons. Plain language by design: the app runs
/// a local server so paired agents on this network can connect, read the
/// home's status, and stage changes for approval. Approve starts serving
/// immediately (the user action the local-network permission prompt anchors
/// to); Not Now records denial and the Serving toggle is the only re-enable
/// path.
struct TVServingConsentSheet: View {
    var dashboard: LiveDashboardStore

    var body: some View {
        VStack(spacing: 28) {
            Image(systemName: "wifi.router")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(.secondary)
                .padding(.top, 40)

            Text("Allow Local Serving?")
                .font(.title.bold())
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .padding(.horizontal, 40)

            Text("Niles runs a local server on this network so paired agents — like your Mac — can connect, read your home's status, and stage changes for your approval. Nothing is shared until you pair an agent, and you can turn serving off anytime from Settings.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)

            Button {
                dashboard.recordServingConsentApproved()
            } label: {
                Text("Approve Serving")
                    .frame(maxWidth: 360)
            }
            .buttonStyle(.card)
            // The app-wide white tint would starve the prominent style of its
            // semantic color; system green is the serving color everywhere.
            .tint(.green)

            Button {
                dashboard.recordServingConsentDenied()
            } label: {
                Text("Not Now")
                    .frame(maxWidth: 360)
            }
            .buttonStyle(.card)
            .padding(.bottom, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
    }
}

#Preview {
    TVServingConsentSheet(dashboard: LiveDashboardStore(coordinator: ServerCoordinator()))
}
