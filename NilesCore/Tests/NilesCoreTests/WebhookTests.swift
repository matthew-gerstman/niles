import Foundation
import Testing
@testable import NilesCore

/// W4 webhooks: matching and delivery, the staged-write path (the card shows
/// URL + trigger list + token presence, never the token), and the circuit
/// breaker's grip on delivery. Everything runs over `FakeHomeKitService` —
/// the same executor the pipeline uses in CI.
@Suite struct WebhookTests {

    private var t0: Date { Date(timeIntervalSince1970: 1_800_000_000) }

    // MARK: - Recording transport

    private final class RecordingTransport: WebhookTransport, @unchecked Sendable {
        struct Request: Equatable {
            let url: URL
            let headers: [String: String]
            let body: String
        }

        private let lock = NSLock()
        private var requests: [Request] = []
        var failNextCount = 0

        func post(url: URL, headers: [String: String], body: Data) async throws {
            let request = Request(url: url, headers: headers, body: String(decoding: body, as: UTF8.self))
            let shouldFail = lock.withLock {
                let shouldFail = failNextCount > 0
                if shouldFail { failNextCount -= 1 }
                requests.append(request)
                return shouldFail
            }
            if shouldFail {
                throw WebhookDeliveryError.endpointStatus(500)
            }
        }

        var allRequests: [Request] {
            lock.withLock { requests }
        }
    }

    // MARK: - Fixtures

    private struct Harness {
        let fake: FakeHomeKitService
        let store: ProposalStore
        let tokens: InMemoryWebhookTokenStore
        let breaker: CircuitBreaker
        let transport: RecordingTransport
        let dispatcher: WebhookDispatcher
    }

    private func makeHarness() -> Harness {
        let fake = FakeHomeKitService()
        let tokens = InMemoryWebhookTokenStore()
        let transport = RecordingTransport()
        let breaker = CircuitBreaker(failureThreshold: 3)
        let dispatcher = WebhookDispatcher(
            configurationSource: { await fake.webhookConfigurations() },
            tokens: tokens,
            breaker: breaker,
            transport: transport
        )
        let store = ProposalStore(homeKit: fake, webhookTokens: tokens)
        return Harness(
            fake: fake, store: store, tokens: tokens, breaker: breaker,
            transport: transport, dispatcher: dispatcher
        )
    }

    private func webhookEvent(_ kind: HomeEvent.Kind, accessoryId: String? = "acc-1") -> HomeEvent {
        HomeEvent(at: t0, kind: kind, accessoryId: accessoryId, valueDescription: "1")
    }

    private func configuredHarness(_ harness: Harness, token: String? = nil) async throws -> Proposal {
        try await harness.store.stageWebhook(call: WebhookCall(
            kind: .create,
            url: "https://hooks.example.com/niles",
            eventTypes: ["characteristic-change"],
            accessoryId: nil,
            token: token
        ))
    }

    // MARK: - Staging (the safety line)

    @Test func stagingShowsURLTriggersAndTokenPresenceButNeverTheToken() async throws {
        let harness = makeHarness()
        let token = "super-secret-token-0xDEADBEEF"
        let proposal = try await configuredHarness(harness, token: token)

        #expect(proposal.state == .staged)
        // The card shows the URL, the trigger list, and token PRESENCE.
        let cardText = proposal.card.map(\.text).joined(separator: "\n")
        #expect(cardText.contains("https://hooks.example.com/niles"))
        #expect(cardText.contains("characteristic-change"))
        #expect(cardText.contains("Token: configured"))
        // The token's value is nowhere on the proposal.
        #expect(!cardText.contains(token))
        #expect(!proposal.entries.contains {
            ($0.before ?? "").contains(token) || ($0.after ?? "").contains(token)
        })
        // ...and the token went to the credential store, keyed by endpoint.
        #expect(harness.tokens.token(for: "https://hooks.example.com/niles") == token)
        // Nothing is saved until approval: the executor holds no config yet.
        #expect(await harness.fake.webhookConfigurations().isEmpty)
    }

    @Test func serializedProposalJSONNeverContainsTheToken() async throws {
        let harness = makeHarness()
        let token = "wire-secret-CAFEBABE"
        let proposal = try await configuredHarness(harness, token: token)
        let encoder = JSONEncoder()
        let data = try encoder.encode([proposal])
        let serialized = String(decoding: data, as: UTF8.self)
        #expect(!serialized.contains(token))
    }

    @Test func approvalSavesTheConfigurationAndEvidenceConfirmsTheReadBack() async throws {
        let harness = makeHarness()
        let proposal = try await configuredHarness(harness, token: "signing-secret-1234")
        let approved = try await harness.store.approve(id: proposal.id)

        #expect(approved.state == .executed)
        #expect(approved.evidence.first?.confirmed == true)
        let configs = await harness.fake.webhookConfigurations()
        #expect(configs.count == 1)
        #expect(configs.first?.url.absoluteString == "https://hooks.example.com/niles")
    }

    @Test func denyLeavesNothingConfigured() async throws {
        let harness = makeHarness()
        let proposal = try await configuredHarness(harness, token: "never-delivered-TOKEN")
        _ = try await harness.store.deny(id: proposal.id)
        #expect(await harness.fake.webhookConfigurations().isEmpty)
    }

    @Test func updateRefusesAnUnknownWebhookId() async {
        let harness = makeHarness()
        do {
            _ = try await harness.store.stageWebhook(call: WebhookCall(
                kind: .update, webhookId: "wh_nope"
            ))
            Issue.record("expected an unknown-webhook refusal")
        } catch {
            // Refused in-band with a named id.
        }
    }

    @Test func webhooksAreRefusedAsBatchMembers() async {
        let harness = makeHarness()
        do {
            _ = try await harness.store.stageBatch([
                BatchOperation(tool: "create_webhook", arguments: [
                    "url": .string("https://hooks.example.com/x"),
                    "events": .array([.string("reachability")]),
                ])
            ])
            Issue.record("expected a batch refusal")
        } catch {
            // The firewall refused — webhook configuration is its own proposal.
        }
    }

    // MARK: - Delivery

    @Test func matchingEventsArePOSTedAsStateOnlySignedPayloads() async throws {
        let harness = makeHarness()
        let token = "delivery-secret-9876"
        _ = try await configuredHarness(harness, token: token)
        _ = try await harness.store.approve(id: harness.store.allProposals().first!.id)

        await harness.dispatcher.deliver(webhookEvent(.characteristicChange))

        let requests = harness.transport.allRequests
        #expect(requests.count == 1)
        let request = requests[0]
        #expect(request.url.absoluteString == "https://hooks.example.com/niles")
        #expect(request.headers["X-Niles-Signature"]?.hasPrefix("sha256=") == true)
        // State only — and never the token, in the body OR the headers.
        #expect(request.body.contains("characteristic-change"))
        #expect(!request.body.contains(token))
        for (name, value) in request.headers where name != "X-Niles-Signature" {
            #expect(!value.contains(token), "header \(name) leaked the token")
        }
        #expect(request.headers["X-Niles-Signature"]! != token)
    }

    @Test func nonMatchingEventsAreNotDelivered() async throws {
        let harness = makeHarness()
        let proposal = try await configuredHarness(harness)
        _ = try await harness.store.approve(id: proposal.id)

        await harness.dispatcher.deliver(webhookEvent(.sceneExecution))
        #expect(harness.transport.allRequests.isEmpty)
    }

    @Test func unsignedWebhooksCarryNoSignatureHeader() async throws {
        let harness = makeHarness()
        let proposal = try await configuredHarness(harness, token: nil)
        _ = try await harness.store.approve(id: proposal.id)

        await harness.dispatcher.deliver(webhookEvent(.characteristicChange))
        let request = harness.transport.allRequests[0]
        #expect(request.headers["X-Niles-Signature"] == nil)
        #expect(request.headers["Content-Type"] == "application/json")
    }

    // MARK: - The breaker's grip on delivery

    @Test func repeatedFailuresStopDeliveryUntilManualReset() async throws {
        let harness = makeHarness()
        harness.transport.failNextCount = 3 // threshold: 3
        let proposal = try await configuredHarness(harness)
        _ = try await harness.store.approve(id: proposal.id)

        for _ in 0..<3 {
            await harness.dispatcher.deliver(webhookEvent(.characteristicChange))
        }
        #expect(harness.transport.allRequests.count == 3)
        #expect(await !harness.breaker.allowsDelivery())

        // Tripped: events keep arriving but nothing is POSTed.
        await harness.dispatcher.deliver(webhookEvent(.characteristicChange))
        #expect(harness.transport.allRequests.count == 3)

        // Manual reset is the only way back — then delivery resumes.
        await harness.dispatcher.resetBreaker()
        await harness.dispatcher.deliver(webhookEvent(.characteristicChange))
        #expect(harness.transport.allRequests.count == 4)
    }

    @Test func aDeletedWebhookRemovesItsToken() async throws {
        let harness = makeHarness()
        let token = "deleted-with-config-TOKEN"
        let create = try await configuredHarness(harness, token: token)
        _ = try await harness.store.approve(id: create.id)

        // Deleting by proposal id is refused: webhook ids come from the
        // executor's configuration list, never the proposal queue.
        do {
            _ = try await harness.store.stageWebhook(call: WebhookCall(
                kind: .delete, webhookId: harness.store.allProposals().first(where: { $0.tool == "create_webhook" })?.id ?? ""
            ))
            Issue.record("staging a delete with a proposal id was accepted")
        } catch {
            // The refusal is the expected path.
        }

        // Now a real deletion of the config (by its webhook id, not proposal
        // id): re-stage through the executor's config list.
        let configId = await harness.fake.webhookConfigurations().first!.id
        let realDelete = try await harness.store.stageWebhook(call: WebhookCall(kind: .delete, webhookId: configId))
        _ = try await harness.store.approve(id: realDelete.id)

        #expect(await harness.fake.webhookConfigurations().isEmpty)
        #expect(harness.tokens.token(for: "https://hooks.example.com/niles") == nil)
    }

    @Test func deleteStagesWithNoUndoPath() async throws {
        let harness = makeHarness()
        let create = try await configuredHarness(harness)
        _ = try await harness.store.approve(id: create.id)
        let configId = await harness.fake.webhookConfigurations().first!.id

        let delete = try await harness.store.stageWebhook(call: WebhookCall(kind: .delete, webhookId: configId))
        #expect(delete.isDestructive)
        // The delete's card says there is no undo — the honest consequence.
        let cardText = delete.card.map(\.text).joined(separator: "\n")
        #expect(cardText.contains("token is removed"))
        // Approve, then undo is refused: no revert exists for a delete whose
        // prior configuration no snapshot holds.
        _ = try await harness.store.approve(id: delete.id)
        do {
            _ = try await harness.store.stageUndo(proposalId: delete.id)
            Issue.record("expected notRevertable")
        } catch {
            // Refused — the right honest answer.
        }
    }
}
