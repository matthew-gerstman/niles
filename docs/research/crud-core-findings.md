# NilesCore CRUD core, proposal pipeline, and test infrastructure — codebase research findings

Read-only research for the HomeClaw parity spec (art_nM0AhJg8), grounded in the `main` checkout at commit `66881a0` ("docs: add TestFlight beta badge to README (#130)", Dec 10 2026). Every path and symbol below was read directly from the repo this session. No source files were modified.

---

## 1. NilesCore module layout

NilesCore is a real SwiftPM package (`NilesCore/Package.swift`, swift-tools 6.0, `platforms: [.iOS(.v17)]`), producing a **static** library (dynamic linking shipped a device build that died under dyld — see the Package.swift comment). The MCP swift-sdk 0.12.1 is a package-internal dependency; the app target links only the `NilesCore` product, enforced by the build system.

Targets:

| Target | Kind | Notes |
|---|---|---|
| `NilesCore` | library (static) | All pipeline, HomeKit adapter, transport, and store code |
| `NilesCoreTests` | test target | Swift Testing (`import Testing`), fixtures over `FakeHomeKitService`, no `HMHomeManager` |
| `Niles` | app (XcodeGen, `project.yml`) | iOS 17 SwiftUI app, links NilesCore; no test host by policy |

Sources (`NilesCore/Sources/NilesCore/`, ~16k lines total), by concern:

**Models / graph**
- `HomeGraph.swift` (652 ln) — the serializable snapshot every read tool projects and every plan reads: `HomeGraph.Home/Room/Zone/Scene/ServiceGroup/Trigger/Accessory/Service/CharacteristicRef/EventRef`. Rooms group *accessories*; service groups group *services* (kept distinct by design).
- `Stores/NilesModels.swift`, `Stores/NilesViewModels.swift` — app-facing view models.

**Validation + proposal planning (pure)**
- `ProposalPlanner.swift` — `enum ProposalPlanner` with `plan(_ request: WriteRequest, graph: HomeGraph) throws -> Plan`; `PlannerError` carries agent-readable `message` per case. Also defines the default `planFunction` handed to the store.
- Per-domain extensions: `ProposalPlannerRooms/Zones/Scenes/ServiceGroups/Triggers/Accessories/DirectWrites/Support.swift`.
- `ProposalPlannerUnifiedVerbs.swift` — `resolveUnified(tool:arguments:graph:)` rewrites the unified verbs (`create`, `update`, `rename`, `delete`) onto per-type tool calls; the per-type parser does all argument work. **A kind of generated-wrapper pattern already exists here.**
- `WriteRequest.swift` (427 ln) — `WriteRequest` enum, the typed form of one write-tool call; `parse(tool:arguments:)` decodes `[String: ToolArgument]` per tool name.

**Operations vocabulary + HomeKit projection**
- `HomeKitWriting.swift` (303 ln) — `HomeKitOperation` (the *entire* executable mutation vocabulary, ~28 cases, each carrying an explicit `homeId`), the `HomeKitWriting` protocol (`snapshot()` + `perform(_:) throws -> String?`), `HomeKitValue`, `SceneActionSpec`, `TriggerEventSpec`, and `CanonicalTriggerEvent` (the one canonical identity rule for trigger-event diffs).
- `HomeKitService.swift` — the read-side protocol `FakeHomeKitService` and `HomeManagerHomeKitService` both conform.
- `HomeManagerHomeKitService.swift` (339 ln) — live `HMHomeManager` reads → `HomeGraph`.
- `HomeManagerHomeKitServiceWriting.swift` (827 ln) — the device executor: `perform(_:)` per operation, event/predicate construction (`events(_:in:)`), trigger update calls.
- `HomeManagerHomeKitServiceTriggerSerialization.swift` — triggers/events → graph rows, including `HMCharacteristicEvent<NSNumber/NSString/NSNull>` read-side enumeration and `predicate` description.
- `DeviceWriteResolver.swift` (981 ln) — resolves live `HMHomeManager` objects into pure `DeviceHomeView` data before each operation, so `HMHome`/`HMService` types never appear in tests.
- `HomeKitErrorNarrative.swift` — HomeKit errors → human sentences.

**Proposal pipeline (the core the spec wraps)**
- `Proposal.swift` — envelope: `ProposalObjectRef`, `ProposalDiffEntry`, `ProposalCardLine`, `ProposalValidation`, `ProposalEvidence`.
- `ProposalState.swift` — state machine: `staged → approved → executed|failed`, `staged → denied|expired`; `canTransition(to:)`, `leftHomeUntouched`.
- `ProposalStore.swift` (598 ln) — the actor at the heart (details §2).
- `ProposalStoreBatching.swift` — `stage_batch` merge (`batchToolName = "stage_batch"`, `merge(_:)`, `batchComposition(of:)`).
- `ProposalStoreFile.swift` — write-through JSON persistence (proposals + staged operations + revert plans).
- `ProposalEvidence.swift` (590 ln) — `ProposalEvidenceCollector.collect(operations:createdIds:graph:ranFlags:failureMessage:)`.
- `RevertPlan.swift` (454 ln) — `RevertPlan`, `RevertPlanBuilder`, `MemberRestore`, `conflicts(in:)`.
- Presentation helpers: `ProposalCardEcho.swift`, `ProposalTitleParts.swift`, `ProposalQueueSummary.swift`, `ActivityLog.swift`.

**Tool registries + agent surface**
- `ReadToolRegistry.swift` (1433 ln), `WriteToolRegistry.swift` (793 ln) — §3.
- `NilesAgentSurface.swift` (619 ln) — the on-device model's compacted six-tool adapter over registry primitives; never appears in the MCP tool list.
- `ToolArgument.swift` — the domain-typed argument currency; MCP `Value` decodes once at the registry boundary.

**Stores (app layer)**
`Stores/` — `LiveQueueStore` (456 ln: decide/undo/approveAll fan-out to the UI), `LiveNilesStore`, `LiveHomeGraphStore`, `LiveDashboardStore`, `LivePairingStore`, `ProposalNotifier`, `ActivityViewModels`, `LiveNilesStoreFixtures` (screenshot fixtures).

**Transport**
`Transport/` — `LANServer`, `MCPGateway` (per-session `StatefulHTTPServerTransport`), `ServerCoordinator` (owns the `ProposalStore`), `NilesServerFactory` (builds the MCP `Server` from the store + both registries), `BearerTokenAuthMiddleware`, `KeychainTokenStore`, `PairingService`/`PairingCodeManager`, HTTP connection runner/parser/writer, `NilesValidationPipeline`.

**Fake**
`FakeHomeKitService.swift` (581 ln) — lives in **Sources**, not Tests: an actor conforming to `HomeKitWriting`, used by tests *and* SwiftUI previews.

---

## 2. Proposal pipeline internals (`ProposalStore.swift`)

**Staging.** `stage(tool:arguments:)` → `homeKit.snapshot()` → `planWith(tool, arguments, graph)` (injected `PlanFunction`; production passes `ProposalPlanner.planFunction` via the convenience init in `ProposalStoreBatching.swift` — unified verbs resolve first, then `WriteRequest.parse` → per-type planner). Planning is eager and pure: every rejection throws before a proposal exists. `stage(plan:)` then:
- runs the lazy `expireSweep()`,
- **dedupes**: a pending proposal with the same tool + identical operations returns unchanged (`pendingMatch(of:)`) instead of stacking duplicate cards,
- assigns `prop_` + 12 hex ids, persists write-through.

**Batching.** `stageBatch(_:)` — 1–20 operations (`batchLimit = 20`), all-or-nothing planning against ONE graph snapshot (per-entry failures collected, nothing staged on any failure), and `set_trigger_state` is rejected outright as a batch member (the create/arm firewall). Members merge into one `Plan` whose card has one section per member.

**Approval / apply.** `approve(id:)` runs inside a decision critical section (`isDeciding` + `CheckedContinuation` waiters — actor-reentrancy guard so one decision's operations + read-back is a unit; added after device QA F3). The state transition is reserved *before* the first await so a second decision cannot double-execute. Execution:
- operations run **in order** via `homeKit.perform(_:)` — the only place HomeKit is touched (`HomeManagerHomeKitService.perform` on device, `FakeHomeKitService.perform` in tests),
- **forward-only, no rollback** (HomeKit has none): a mid-list failure marks the proposal `.failed`, records the HomeKit error via `HomeKitErrorNarrative`, and still reads back what applied,
- `ranFlags` + `createdIds` prevent false-confirming: never-run entries are stamped not-run rather than confirmed off the graph alone, and creations are matched by returned id (name match only a fallback),
- `memberRestore` re-applies member operations against the fresh id a re-create returned, inside the same run and read-back,
- evidence is collected by `ProposalEvidenceCollector` against a **fresh post-execution snapshot** — every operation yields one claim/observed/`confirmed` entry. There is no read-back *window* and no three-state vocabulary today: evidence is a boolean `confirmed` plus a `notRun` flag. (W5's `verified / write_failed / write_unconfirmed` is genuinely absent.)

**Undo bookkeeping.** On a clean `.executed`, `RevertPlanBuilder.plan(operations:createdIds:preGraph:postGraph:)` builds the paired revert from the pre-execution snapshot (a read failure costs undo coverage, never execution) and it persists with the store. `undo(proposalId:)`:
- requires `.executed` + a plan, else `notRevertable` (scene execution has no inverse; no undo of an undo — plans are spent on use),
- runs `plan.conflicts(in: currentGraph)` — divergence → `undoConflict` naming what moved, nothing applied,
- **the revert stages as a normal forward-only proposal and the Undo tap approves it** (`approve(id: revert.id, memberRestore:)`), linked back via `revertsProposalId`. This is exactly the shape the spec's `create(.undo, proposalId)` resource models — it already exists.

**Deny** is terminal, applies nothing.

**`approveAll()` already exists in the core store** — sequential `approve` over every staged proposal, destructive included, each reaching its own terminal state with per-item undo afterwards. `LiveQueueStore.approveAll` wraps it for the UI. The spec's W6 "Approve All is a bulk operation, not a bypass" matches what the store does today; W6's remaining work is the Catalyst surface, not the store logic.

**Expiry.** 24 h TTL (`lifetime`, injectable), lazy: no timer — every read/decision sweeps staged-past-TTL proposals into `.expired` and drops their operations. The init loads persisted state and sweeps there too; past-TTL-at-load proposals surface once via `takeProposalsExpiredAtLoad()` for activity recording.

**Launch revalidation.** `revalidateAtLaunch()` — one graph read, idempotent; every staged proposal whose first diffed non-create object has vanished gets a named error (`missingTargetReason`) but is never dropped and never auto-executed; approval still re-checks against the live graph. `ServerCoordinator.start()` calls it before serving.

**Device-immediate exceptions.** `write_characteristic` and `execute_scene` stage like everything else but their operation applies to the device the moment the proposal executes — the tool descriptions and review cards say so. Nothing writes without approval.

**What does not exist:** no event observation anywhere (no `HMCharacteristic` notification handling, no reachability observation, no event store) — W4 is a true gap; no webhooks, no aliases, no device map; no `HMSignificantEvent` (sunrise/sunset); no auto-revert duration; no threshold/comparison predicates (see §6).

---

## 3. Tool registries and the generation question

**ReadToolRegistry** (struct over `any HomeKitService`): static `toolDefinitions: [Tool]`; `call(name:arguments:)` dispatches by name, with `search`, `get_details`, `get_rooms` special-cased (optional arguments don't fit the no-argument projection table) and the rest served through a projections table. Contains real pagination machinery — `unitBudget`, `largestFittingPrefix`, paged `PageUnit` projections with continuation hints — worth reusing for `get_device_map`/`get_events`.

**WriteToolRegistry** (struct over `ProposalStore`): `toolDefinitions` = 4 unified verbs (`create`, `update`, `rename`, `delete`) + `stage_batch` + `get_proposal` + ~20 per-type tools now marked **DEPRECATED — prefer create(kind:)/update(entityId:)/…**, still registered and functional. Shared description constants (`createDescription`, `stagingSuffix`, …) are projected to both the MCP listing (with the staging suffix appended) and the on-device agent's instructions (plain text, suffix stripped). `call()` decodes MCP `Value` → `ToolArgument` once at the boundary; everything downstream speaks `ToolArgument`. Every failure is an `isError` result with a fix-it message — never a thrown error. `get_proposal` is the poll; `stage_batch` decodes `{tool, arguments}` entries.

**What generation would take.** The ingredients for spec-style generated wrappers already exist separately; what's missing is a single registry as source of truth:
- Tool definitions are already declarative data (`[Tool]` statics with schema helpers `objectSchema`/`stringProperty`/`triggerEventsProperty`).
- Argument parsing is already centralized (`WriteRequest.parse`, one case per tool name) and the unified-verb layer already proves the "named wrapper rewrites onto a canonical target" mechanic (`resolveUnified` → per-type parse).
- The dispatch funnel is single: registry `call` → `store.stage` → `planWith` → `WriteRequest.parse` → planner.
A resource registry (kind → patch type, validation refusals, card text) would replace the hand-written per-type `Tool` entries + `parse` cases + planner functions with one table each generated from; the wrapper-adapter test the spec wants ("a name registry test fails the build if a core resource lacks a wrapper") maps onto the existing `resolveUnified` + `toolNames` machinery. The per-type DEPRECATED tools are the migration's receipt: they show the surface can grow wrappers without changing the pipeline.

---

## 4. Test infrastructure

- **Framework:** Swift Testing (`@Suite`, `@Test`, `#expect`, `#expect(throws:)`) — not XCTest.
- **Seam:** `FakeHomeKitService` (actor, in Sources) is the only home data source tests see; seed with a `HomeGraph`, swap mid-test with `setGraph(_:)`. It executes `HomeKitOperation`s with HomeKit's observable semantics: deleted rooms hand accessories to a "Default Room", duplicate names rejected, created objects get generated ids, triggers born disabled, enabling a trigger with no action sets refused, event-trigger updates mirror the device executor's declarative-replace (including nil-means-keep for endEvents/executeOnce).
- **Pipeline tests** build a `ProposalStore(homeKit: fake)` (nil persistence → in-memory; plan function injectable), stage via `store.stage(plan:)` or tool-level `stage(tool:arguments:)`, and assert on proposal state, evidence, and the fake's graph. `UndoSubmissionTests` is a representative read: stage → approve → assert `.executed` → undo → assert revert executed and linked via `revertsProposalId` → assert no undo-of-undo.
- **Staging-validation tests** (`StagingValueValidationTests`, `ServiceGroupStagingHardeningTests`) assert eager refusals throw before a proposal exists. Value-validation against characteristic metadata happens at staging (PR #104).
- **Scope:** 66 tests across 8 files on main — card echo, queue summary, title parts, scene deletion card, service-group membership reads + staging hardening, staging value validation, undo submission. There is **no core contract test** of the spec's shape (per-resource list/get/create/update/delete round-trips, or a "write verbs stage, never apply" assertion) — that's new surface for the CRUD-core PR.
- **How tests run:** `xcodebuild test -scheme NilesCore -destination 'platform=iOS Simulator,…'` from `NilesCore/` — HomeKit is not in the macOS SDK, so there is no Mac-host run. `.github/workflows/ci.yml` runs exactly this on `macos-15` (installs xcodegen, runs `xcodegen generate` to keep `project.yml` honest, greps for `** TEST SUCCEEDED **`). Note: PR #128 added a tvOS CI matrix entry — **on branch `tvos`, not on main**; main's ci.yml has no tvOS lane.
- ⚠️ **AGENTS.md is stale on this point:** it states "there is no CI … nothing runs in GitHub Actions" except the package tests — but ci.yml exists and runs the NilesCore suite on every push/PR. The device-QA policy statement stands; the "no CI" claim does not (unless it predates ci.yml and was never updated).

---

## 5. Multi-home write scoping

- Every `HomeKitOperation` case carries an explicit `homeId`, and the device executor resolves the `HMHome` from it (`Self.home(homeId, in: homes)`).
- **Creates require an explicit `homeId` argument** (unified `create` schema: `required: ["kind", "homeId", "name"]`; per-type `create_*` likewise).
- **Mutations resolve the home from the target entity id**: `rename(entityId:)` → `entity(of:in:)` scans every home for the id (throwing on kind ambiguity); per-type planners (`renameRoom(roomId:)` etc.) resolve the owning home from the id. Entity ids are HomeKit `uniqueIdentifier` UUIDs, globally unique in practice.
- Reads thread `homeId`/`homeName` through every row (spec table's "Have" verdict holds).
- So the spec's W2 checklist item "every write tool must accept an explicit `homeId` or resolve unambiguously from the target entity" is **already the implemented rule**: explicit home for creates, entity-derived home for everything else. What's missing is a per-service/selector story (§6b), not home scoping.

---

## 6. Answers to the spec's open questions

### (a) Trigger edit-in-place and UUID preservation — answered by the code paths

- **Event triggers edit in place on the same `HMEventTrigger` object.** `updateEventTrigger` resolves the live trigger and calls the HomeKit in-place mutators — `trigger.updateEvents`, `updatePredicate`, `updateEndEvents`, `updateRecurrences`, `updateExecuteOnce` (`HomeManagerHomeKitServiceWriting.swift` ~L764–805) — never removing or re-adding the trigger. The `HMEventTrigger` instance's `uniqueIdentifier` is therefore untouched by construction; Niles's design already assumes and relies on identity preservation for event-trigger edits. Caveat: whether HomeKit *internally* preserves Siri references across these update calls is Apple-side behavior no repo test can prove — but nothing in Niles's path destroys the trigger, which is the part Niles controls. The spec's fallback ("delete-and-recreate, say so on the card") is only live for timers.
- **Timer triggers are already delete-and-recreate.** `HMTimerTrigger.fireDate` is read-only, so a schedule change runs `replaceTimerTrigger` (`DeviceWriteResolver.swift` L162, L602): build a new `HMTimerTrigger`, remove the old, re-add the linked action sets, restore the prior enabled state (the one sanctioned arm-on-write), return the **new** id. The card/evidence flow records this as a new trigger id — the "the proposal card must say so" requirement the spec worries about is half-met: the mechanics exist and are commented; a card line that explicitly warns "Siri references break" is not present.
- **Predicate reality (W1 gap confirmed):** `events(_:in:)` builds `HMCharacteristicEvent<NSNumber/NSString/NSNull>` (exact value or anyChange) plus presence events, and the only predicate ever constructed is `predicateForEvaluatingTrigger(withPresence:)`. The comparison-operator factory (`predicateForEvaluatingTrigger(withCharacteristic:allowedValues:)` with `<`/`>`/…) is never called; there is no operator field anywhere in `TriggerEventSpec`. Multiple ANDed conditions don't exist — a trigger carries at most one predicate (the last presence event wins). `FakeHomeKitService.predicateDescription` mirrors this: equality-style descriptions only.

### (b) Display As / per-service rename — absent

- `grep -i "displayAs|display as|displayName"` over NilesCore sources: **zero hits**. No `rename_service` tool, no write path to `HMService.name` anywhere. `renameServiceGroup` renames a *service group* (a Niles/HomeKit group object), not a service.
- Services are addressable today only by name-or-type string (`SceneActionSpec.service`), resolved by the shared lookup `HomeGraph.Accessory.characteristic(_:service:)` (case-insensitive name or serviceType match, first service wins when no selector). There is no `service_index`/`service_id` selector convention, no ServiceLabelIndex disambiguation, and no round-trip warning on ambiguous gang targeting — the read side renders services with names where available, but nothing warns when a spelled service matches more than one.
- Confirms the spec's W2 gap as a true gap, and its open question stands: nothing in-repo indicates whether Display As is a public HomeKit write.

---

## 7. XcodeGen layout and Catalyst

`project.yml` (the single project spec; `Niles.xcodeproj` is generated, never committed):
- One target: **`Niles`**, `type: application`, `platform: iOS`, deployment target 17.0, sources `Niles/`, entitlements `Niles/Niles.entitlements` (`com.apple.developer.homekit: true`, keychain access group `$(AppIdentifierPrefix)com.gerstman.niles`), bundle id `com.gerstman.niles`, team `DVM2MJ6Z3Q`, Swift 6.
- Depends on the local `NilesCore` package; the app scheme (`Niles`) is build-only — no test action (tests live in the package scheme).
- **No Catalyst/macOS target exists in-repo.** No `platform: macOS`, no destination variants. The Dec 10 Catalyst spike lives outside the repo (the `homeclaw-spike` checkout on the Mac Studio). W6's plan to "add the Catalyst target to the existing XcodeGen project" therefore starts from zero in `project.yml` terms — the reusable artifacts are the spike's provisioning notes and `NilesCore`'s iOS-only platforms line (which the spike evidently worked around, since Package.swift still says `iOS(.v17)` with a comment that "there is no meaningful Mac-host build of this package" — a statement W6 will need to revisit or bracket).

---

## Surprises and contradictions with the spec

1. **The CRUD core is closer to existing reality than the spec implies.** Unified verbs `create/update/rename/delete` + `stage_batch` already exist as the *preferred* surface (per-type tools are DEPRECATED wrappers), they already dispatch through one funnel (`resolveUnified` → `WriteRequest.parse` → pure planner → staged proposal), and undo is *already* a staged, approved revert (`create(.undo)`'s shape). The CRUD-core refactor is mostly: promote these to a typed resource protocol in NilesCore, make the resource kinds explicit (adding `webhook`, `alias`, `device-map`, `event-query`, `scene-execution` as resources), and move the registries to generated wrappers — not invent staging-inside-the-core, which `ProposalStore` already is.
2. **`approveAll()` exists in the core store today** (sequential, forward-only, per-item undo). The spec's W6 mock presents Approve All as new; only the Catalyst surface is new.
3. **Spec's tool table is slightly stale:** it lists `create_scene`, `set_zone_rooms`, `update_event_trigger` etc. as "today's names" without noting they're deprecated in favor of the unified verbs on main.
4. **AGENTS.md says "no CI"; ci.yml runs the NilesCore suite on every push/PR** (macos-15, iOS Simulator destination). The tvOS CI lane from PR #128 is on branch `tvos`, unmerged — likewise PR #129 (the Apple TV app) was **closed, not merged**. Any spec statement leaning on "PRs #128/#129 landed" should say: #128 merged to branch `tvos` (not main), #129 closed.
5. **Write verification is a boolean today** (`confirmed` + `notRun`), with no read-back window and no `write_unconfirmed` concept — W5's vocabulary is a real addition, and the collector's ranFlags/createdIds discipline is the seam it extends.
6. **Evidence of a subtle existing rule the spec should preserve:** `update_event_trigger` never touches `isEnabled` (the create/arm firewall is enforced in three places — planner, fake, device executor — and `stage_batch` rejects `set_trigger_state` outright). Any CRUD-core redesign must keep this three-layer enforcement, not just the tool-level rule.
7. **Read pagination machinery exists** (unit budgets, fitting prefixes, continuations) — the spec's `get_device_map` "one call" acceptance criterion may collide with the response caps the read side already enforces; the paged-projection helpers are the natural implementation path.
8. **Timer edits already do delete-and-recreate with state restore** (`replaceTimerTrigger`), which the spec's W1 open question treats as a hypothetical — the mechanism exists and returns a new trigger id; only the explicit card warning about broken Siri references is missing.

---

*Research artifacts: all findings from direct reads of the checkout at `66881a0` on sandbox `cmp_Ll0NdAhI`, plus `gh pr list/view` for PR states (#128 merged into `tvos`, #129 closed, #130 merged).*
