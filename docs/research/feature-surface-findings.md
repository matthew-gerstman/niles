# Niles feature-surface research — what exists today vs. what the HomeClaw parity spec (art_nM0AhJg8) adds

Read-only codebase research on `matthew-gerstman/niles` at `main` (`66881a0`, "docs: add TestFlight beta badge to README (#130)"), Dec 11, 2026. Every claim below was read directly from the checkout on `cmp_Ll0NdAhI`; file paths and symbol names are cited inline. No source files were modified.

Repo layout for orientation: `NilesCore/Sources/NilesCore/` is the shared SwiftPM package (proposal pipeline, HomeKit adapters, LAN MCP transport, agent layer); `Niles/` is the iOS app target; `project.yml` is the XcodeGen spec; `SKILL.md` is the agent-facing tool-surface doc. There is no `docs/` directory today — this file creates it.

---

## 1. W1 — Trigger expressions

### What exists today

**The staged event model** (`NilesCore/Sources/NilesCore/HomeKitWriting.swift`, `TriggerEventSpec`, ~L86): exactly two event kinds an agent can propose —

- `.characteristic(accessoryId:characteristic:value:)` where `value: HomeKitValue?` — nil means any-change, otherwise an exact target value.
- `.presence(atHome: Bool)` — `HMPresenceEvent`, evaluated by HomeKit itself.

A trigger is one event kind per member; mixing presence and characteristic events in one trigger is refused (`DeviceWriteResolver.resolveEvents`, `NilesCore/Sources/NilesCore/DeviceWriteResolver.swift` ~L670: "presence and characteristic events cannot mix").

**The concrete event values** (`DeviceWriteResolver.swift`, `ResolvedTriggerValue` ~L189): `.number(HomeKitValue)`, `.string(String)`, `.anyChange`. Type mismatches are refused at resolve time ("Characteristic X holds numbers, not the string …").

**Predicate construction** (`NilesCore/Sources/NilesCore/HomeManagerHomeKitServiceWriting.swift`, `events(_:in:)` ~L373–415): characteristic events become `HMCharacteristicEvent<NSNumber>` / `<NSString>` / `<NSNull>` with exact trigger values. The **only** predicate ever built is the presence one: `HMEventTrigger.predicateForEvaluatingTrigger(withPresence:)` (~L406). The comparison factory (`predicateForEvaluatingTrigger(withCharacteristic:allowedValues:)` and its operator variants) is never called with anything but presence. One predicate per trigger, never a compound over the event list — the same rule the test fake mirrors (`FakeHomeKitService.predicateDescription`, `NilesCore/Sources/NilesCore/FakeHomeKitService.swift` ~L448).

**Timer triggers**: `HMTimerTrigger(name:fireDate:recurrence:)` only (`HomeManagerHomeKitServiceWriting.swift` ~L162, ~L243). Recurrences are weekday-only date components, validated to one `weekday` key each in `ProposalPlannerSupport.validateEventTriggerRecurrences` (`NilesCore/Sources/NilesCore/ProposalPlannerSupport.swift` ~L140: "Event-trigger recurrences are days of the week — one 'weekday' component (1…7, 1 = Sunday) per entry"). No `HMSignificantEvent`, no time windows, no auto-revert duration.

**Everything else the spec lists as present**: endEvents (state-restore), `executeOnce` (post-add update, HomeKit disables after first fire), declarative-replace `updateEventTrigger` (omitted optionals leave values untouched; relinking the scene is explicit), the create/arm firewall (`enforceBornDisabled` + `setTriggerEnabled` as its own operation), and timer replace-with-restore (`replaceTimerTrigger` preserves linked scenes and the prior enabled state — the only place a device write arms a trigger). Scene targeting via `sceneId` on create and update.

**The read side** (`NilesCore/Sources/NilesCore/HomeGraph.swift`, `Trigger.Detail.EventDetail` ~L470): events as `[EventRef]`, `predicate: String?` (raw `HMEventTrigger.predicate?.description`, serialized in `HomeManagerHomeKitServiceTriggerSerialization.trigger(from:)` ~L30), `endEvents`, `executeOnce`, structured `presence`, and a `readable: Bool` flag — false when the trigger has a **foreign predicate** Niles did not write. This is the honest-read hook a threshold predicate would initially surface through: today any non-presence predicate reads as `readable == false` and a declarative edit against it would discard the parts the read cannot show.

### What is missing for W1

- **Threshold operators** (`<, <=, >, >=, !=`, between): no operator field anywhere in `TriggerEventSpec`, `ResolvedEvent`, or `ResolvedTriggerValue`; the predicate factory's comparison operators are never invoked.
- **Sunrise/sunset windows**: no `HMSignificantEvent` reference anywhere in the repo (grep for `sunrise|sunset|SignificantEvent` returns only a UI asset name in `NilesViewModels.swift`).
- **Auto-revert duration on timers**: timer triggers carry fireDate + recurrence only; endEvents exist on event triggers but not as a timed revert on a timer.
- **Duration/stability conditions** (fire only after a value holds): nothing — HomeKit's predicate system has no direct "stable for N seconds" primitive, so this is a design question the spec will need to answer, not just plumbing.
- **Where predicate evaluation lives**: it doesn't — HomeKit evaluates predicates on-device. What W1 adds is predicate *construction* (in `HomeManagerHomeKitServiceWriting.events(_:in:)`), predicate *representation* in the staged model (`TriggerEventSpec` / `ResolvedEvent` gain an operator field), predicate *validation* at stage time (refuse ordered operators on non-numeric characteristics — the format check already exists as `DeviceHomeView.ValueKind` derived from metadata format in `DeviceWriteResolver.ValueKind.init(format:)`), and predicate *serialization* back out in `HomeManagerHomeKitServiceTriggerSerialization` + `HomeGraph.EventDetail` so `readable` can become true for Niles-written threshold predicates.

---

## 2. W2 — Home structure and the selector convention

### What exists today

**Full CRUD on structure, all staged** (`HomeKitOperation` in `NilesCore/Sources/NilesCore/HomeKitWriting.swift` ~L104+; executor cases in `HomeManagerHomeKitServiceWriting.swift` ~L100–160):

- Rooms: `addRoom`, `renameRoom`, `removeRoom` — with duplicate-name and name-violation pre-checks in `DeviceWriteResolver` (`HomeKitWriteError.duplicateName`).
- Zones: `createZone`, `renameZone`, `removeZone`, `setZoneRooms` (add/remove room lists, pre-diffed).
- Service groups: `addServiceGroup` (with a named-refusal wrapper on member adds so evidence says which service and which group failed), `updateServiceGroupMembers` (add/remove), `renameServiceGroup`, `removeServiceGroup`.
- Accessories: `renameAccessory`, `identifyAccessory`, `assignAccessoryToRoom`, `unblockAccessory`, `removeAccessory`.

**Undo** is real and conflict-checked: `RevertPlan` (`NilesCore/Sources/NilesCore/RevertPlan.swift`) captures paired reverts at execution time with member-restore lists and prior-name reservations; `ProposalStore.undo(proposalId:)` (`NilesCore/Sources/NilesCore/ProposalStore.swift` ~L390) stages the revert as a normal forward-only proposal, throws `notRevertable` / `undoConflict` (with named divergences) when unsafe, and there is no undo of an undo.

**Multi-home**: reads thread `homeId`/`homeName` through every search hit (`ReadToolRegistry.swift` ~L293–330); every write operation carries `homeId` as its first argument and resolves the home by UUID (`HomeManagerHomeKitServiceWriting.home(_:in:)`). Write-side scoping is by explicit id — there is no name-based home resolution and no default-home config.

### Selectors — the honest answer

**There is no selector convention.** Services and characteristics are addressed by UUID (`uniqueIdentifier.uuidString`) with a name *fallback at resolution time only*:

- `DeviceWriteResolver.characteristicMatches` (~L712): a characteristic matches by case-insensitive type UUID **or** metadata name — "Agents spell the target either way the read side exposes it."
- Scene actions take an optional `service` (name or type) that "defaults to the accessory's primary service" (`WriteToolRegistry.swift` schema ~L590).
- `DeviceWriteResolver.resolveAction` resolves service name-or-type filters; `HomeManagerHomeKitServiceWriting.service(_:in:)` is UUID-only.

Nothing addresses a **specific gang** of a multi-gang accessory: no `service_index`, no `ServiceLabelIndex` usage anywhere (grep confirms), no candidate-listing on ambiguity. The read side (`HomeGraph.AccessoryService`: `id`, `name`, `serviceType`, `characteristics`) exposes services in list order but carries no index or label concept. `NilesAgentSurface.serviceTypeWords` (`NilesAgentSurface.swift` ~L225) is a search-keyword map (HAP short code → query words like "light", "switch"), not a selector.

**W2's real work is therefore**: add `rename_service` + `set_display_as` (verify the HomeKit API surface for Display As — nothing in-repo touches it today), and introduce the `service_index`/`service_id`/`service_name` selector convention with candidate-listing ambiguity failures, then thread it through every accessory-targeting schema in both registries.

---

## 3. W3 — Programmable buttons

**Nothing exists.** Grep for `programmable|ProgrammableSwitch|input_event|button` across `NilesCore` and `Niles` returns only: UI `Button(` SwiftUI calls, a comment about "swipe buttons" in `LiveQueueStore.swift`, and — the one relevant hit — `NilesAgentSurface.serviceTypeWords` mapping the HAP service codes `"00000096"` (Stateful Programmable Switch) and `"000000cc"` (Stateless Programmable Switch) to the search keyword `"switch"` (`NilesAgentSurface.swift` ~L241–242). So an agent can *find* a button accessory via `search`, but there is no event kind, no `HMCharacteristicEvent` on `programmable_switch_event`, no press-type model, and no migration tooling anywhere. W3 is greenfield on top of W2's selectors: `TriggerEventSpec` gains a `.programmableSwitch` case, `DeviceWriteResolver.resolveEvents` learns the ServiceLabelIndex disambiguation, and `migrate_actions` is a new read-only planner + staged apply (the planner layer — `ProposalPlanner*.swift` files — is the natural home; there is no existing cross-object rewrite tool to extend).

---

## 4. W4 — Event log and webhooks

### What exists today

**No HomeKit observation at all.** `HomeManagerHomeKitService` (`NilesCore/Sources/NilesCore/HomeManagerHomeKitService.swift` ~L30) owns an `HMHomeManager` and builds `HomeGraph` snapshots **on demand** (`snapshot()` ~L37, with per-read characteristic value reads). There is no `HMHomeManagerDelegate`, no `HMAccessoryDelegate`, no characteristic-change notification handling anywhere in the repo (grep for delegate conformance returns nothing). The app is poll-based end to end — `LiveNilesStore` polls at a 1-second interval (`Stores/LiveNilesStore.swift` ~L43, `pollInterval: Duration = .seconds(1)`).

**Persistence stack — plain JSON files, no database:**

- `ProposalStoreFile.swift` (`NilesCore/Sources/NilesCore/ProposalStoreFile.swift`): JSONEncoder/JSONDecoder over Application Support (`FileManager.default.urls(for: .applicationSupportDirectory, ...)` ~L47), one file rewritten per save.
- `ActivityLog.swift` (`NilesCore/Sources/NilesCore/ActivityLog.swift`): an **append-only audit log** — but of *proposal lifecycle events only* (`staged`, `decided`, `executed`, `expired`, `undone`), written through to one JSON file (`activity-log.json`), with the comment "one file rewritten per append stays fast for years of use at this scale." This is proposal history, **not** home-event history: nothing records what the *house* did (characteristic changes, reachability, scene executions by HomeKit).
- `UserDefaults` for serving-approval state only (`Stores/LiveDashboardStore.swift` ~L120).
- No SQLite, SwiftData, or CoreData anywhere.

**Outbound HTTP — none.** Grep for `URLSession|dataTask|URLRequest` across the repo returns zero hits. All existing HTTP code is *inbound server* plumbing: the LAN MCP transport (`NilesCore/Sources/NilesCore/Transport/` — `LANServer`, `HTTPRequestParser`, `HTTPResponseWriter`, `BearerTokenAuthMiddleware`, `KeychainTokenStore` for per-agent bearer tokens). The transport is a hand-rolled HTTP/1.1 server over Network.framework, foreground-only, advertised as `_niles-mcp._tcp`.

**Foreground-only constraint, already documented**: `HomeManagerHomeKitService`'s doc comment states "iOS suspends HomeKit apps in the background, so this service runs while Niles is foregrounded — the same constraint the MCP server lives under," and SKILL.md tells agents "The server is foreground-only."

**W4's real work**: a brand-new observation layer (delegate conformances or characteristic monitors — none exist), a new event store (the JSON-file pattern is the in-repo precedent but a cap+prune policy is spec-required and untested at this scale), `get_events` as a new read tool, and the first-ever outbound HTTP client plus its circuit breaker. The Keychain token store (`Transport/KeychainTokenStore.swift`) is the existing credential-handling precedent for webhook token auth.

---

## 5. W5 — Device map and write verification

### What exists today

**Semantic-ish search, not a device map.** `NilesAgentSurface.swift` has:

- `accessoryMatches(_:name:roomName:serviceTypes:)` (~L208): multi-term AND matching over accessory name, room name, and service-type keywords.
- `serviceTypeWords` (~L225): HAP short code → query words, "confirmed against live captures" for the common ones.
- `serviceTypeCode(_:)` (~L261): normalizes full UUID / short hex / 0x-prefixed forms.

`HomeGraph` already carries the raw material a device map needs: `Accessory.category` (HAP category string, "the stable identity, not the localized description"), `AccessoryService.serviceType`, `CharacteristicMetadata` (format, units, min/max/step, validValues), room/zone membership, and `reachable`/`bridged` flags. `get_details`/`search` expose all of it, paginated.

**What's missing**: no alias layer (no user-defined names anywhere — grep for `alias|displayAs|displayName|semantic` returns nothing functional), no per-service `display_as` categories, no one-call compact whole-home projection (the lean `get_details` summary is the closest thing). W5's `get_device_map` is a new read tool over existing graph data plus a new staged `alias` resource.

**Write verification**: Niles captures read-back evidence per operation — `ProposalEvidenceCollector.collect` (`NilesCore/Sources/NilesCore/ProposalEvidence.swift`) builds one `ProposalEvidence` (`NilesCore/Sources/NilesCore/Proposal.swift` ~L77: `claim`, `observed`, `confirmed: Bool`, `notRun: Bool`) per operation from the post-execution graph, with created-id matching so a same-named pre-existing object can't false-confirm, and forward-only abort re-stamping. **The three-state vocabulary does not exist**: there is no `verified` / `write_failed` / `write_unconfirmed` distinction — evidence is a boolean `confirmed` computed from the graph after execution. There is no "fresh confirming read within a window" concept, so `write_unconfirmed` (accepted, no confirming read) is genuinely new state machine work, not a rename: the executor currently either reads back (confirmed/not) or records the HomeKit error. W5 also must block the "applied" badge on unconfirmed in every client — the queue UI lives in `Stores/LiveQueueStore.swift` + `Niles/Views/QueueListRow.swift`/`ProposalDetailSheet.swift`.

---

## 6. W6 — Catalyst menubar app

**The Dec 10 spike is not in this repo.** Grep for `homeclaw|spike|Catalyst|menubar|catalyst` across all tracked files, all branches (`git branch -a` — ~40 remote branches, none spike-related), and the full git log returns nothing. The spike lives on the Mac Studio per the spec's own account; nothing in-repo references it.

**What W6 would build on, in-repo:**

- **Packaging**: `NilesCore` is a local SwiftPM static library ("the app links only this product" — `project.yml` ~L11–13, `NilesCore/Package.swift` ~L23). A Catalyst target links the same product; the proposal pipeline, stores, and registries carry no UIKit dependency except three `#if canImport(UIKit)` guards for haptics in `Stores/LiveDashboardStore.swift`, `LiveHomeGraphStore.swift`, `LiveQueueStore.swift` — each already commented "the package compiles for platforms without them (tvOS)." That pattern extends to macOS directly.
- **Entitlements**: `Niles/Niles.entitlements` carries `com.apple.developer.homekit` plus a keychain access group for `com.gerstman.niles`; `project.yml` mirrors it in the target's entitlements properties. A Catalyst target reuses the same App ID per the spec.
- **XcodeGen**: `project.yml` declares one `Niles` application target (iOS 17, Swift 6, `DEVELOPMENT_TEAM: DVM2MJ6Z3Q`). W6 adds a second target here — the spec's "add the Catalyst target to the existing XcodeGen project" — with `platform: macOS` + Catalyst or a native macOS target, per whatever the spike scaffold used.
- **Build/QA conventions**: `AGENTS.md` documents the Mac build procedure (`xcodegen generate`, `DEVELOPER_DIR` mandatory, generic-iOS destination, DerivedData in-repo, paired-device UDIDs). No macOS build notes exist yet.
- **tvOS precedent for multi-platform**: the package declares `platforms: [.iOS(.v17)]` and PR #128 established tvOS compile/test support; the app-layer platform guards are the established pattern for platform-conditional code.

---

## 7. MCP tool-surface inventory (both registries, as of `main`)

Read tools (`NilesCore/Sources/NilesCore/ReadToolRegistry.swift`, `toolNames` ~L40 + definitions):

| Tool | Status |
|---|---|
| `search` | current (consolidated) |
| `get_details` | current (consolidated) |
| `get_homes`, `get_rooms`, `get_zones`, `get_scenes`, `get_service_groups`, `get_triggers` | DEPRECATED per-type reads, still registered |

Write tools (`NilesCore/Sources/NilesCore/WriteToolRegistry.swift`, `toolDefinitions`):

| Tool | Status |
|---|---|
| `create`, `update`, `rename`, `delete` | current — unified verbs, dispatch by id/kind |
| `stage_batch` | current — 1–20 ops (`ProposalStore.batchLimit = 20`, `ProposalStore.swift` ~L54), all-or-nothing planning, no `set_trigger_state` members |
| `execute_scene`, `write_characteristic` | current — device-immediate on approval |
| `set_trigger_state` | current — arm/disarm, never absorbed into `update` |
| `identify_accessory`, `unblock_accessory`, `assign_accessory_to_room` | current |
| `get_proposal` | current — the poll/read-back surface |
| `create_room`, `rename_room`, `delete_room` | DEPRECATED per-type |
| `create_zone`, `rename_zone`, `delete_zone`, `set_zone_rooms` | DEPRECATED per-type |
| `create_scene`, `rename_scene`, `delete_scene`, `set_scene_actions` | DEPRECATED per-type |
| `create_service_group`, `rename_service_group`, `delete_service_group`, `set_service_group_members` | DEPRECATED per-type |
| `create_timer_trigger`, `create_event_trigger`, `update_event_trigger`, `delete_trigger` | DEPRECATED per-type |
| `rename_accessory`, `remove_accessory` | DEPRECATED per-type |

Count: 8 read + 34 write = 42 registered names. Undo is **not** an MCP tool — `ProposalStore.undo(proposalId:)` is invoked from the app's queue UI (`Stores/LiveQueueStore.swift` ~L208); agents see undo only through `get_proposal` state. This matters for the spec's CRUD-core mapping: today's surface is *not yet* generated wrappers over a registry-of-one — `WriteToolRegistry.toolDefinitions` is a hand-written static array, and the unified verbs dispatch through `ProposalStore.stage(tool:arguments:)` into per-tool planner functions (`PlanFunction` registry, `ProposalStore.swift` ~L39). The spec's "one registry entry each" assumption holds against the planner-function layer (each tool maps to one `Plan` builder in `ProposalPlanner*.swift`), but the CRUD-core refactor is real work: today's `HomeKitOperation` enum is operation-shaped, not resource-CRUD-shaped.

---

## Per-workstream have/missing summary

| WS | Have (verified in code) | Missing (the build) |
|---|---|---|
| **W1** | Exact-value + anyChange characteristic events, presence events + presence predicate, endEvents, executeOnce, weekday recurrences, declarative update, born-disabled firewall, `readable` flag for foreign predicates | Operator field on events, comparison predicate construction, non-numeric refusal, significant-event timer boundaries, auto-revert duration, threshold-aware serialization so `readable` covers Niles-written thresholds |
| **W2** | Full staged CRUD on rooms/zones/groups/accessories, conflict-checked undo, pre-diffed membership ops, duplicate-name validation, multi-home by explicit `homeId` | `rename_service`, `set_display_as`, any selector convention (`service_index`/`ServiceLabelIndex` absent entirely), candidate-listing ambiguity failures, name-based home resolution |
| **W3** | Button accessories findable via `search` (service-type keyword map only) | Everything: switch-event trigger kind, press types, gang disambiguation, `migrate_actions` planning + staged apply |
| **W4** | JSON-file persistence pattern (`ProposalStoreFile`, `ActivityLog`), append-only log precedent, Keychain token store, hand-rolled HTTP server (inbound only), foreground-only constraint documented | Any HomeKit observation (zero delegates today), home-event store, `get_events`, outbound HTTP client, webhook config surface, circuit breaker |
| **W5** | Category/serviceType/metadata on the graph, keyword search over service types, boolean read-back evidence with created-id matching and abort re-stamping | Alias layer, `display_as`, one-call device-map projection, three-state verification vocabulary (`write_unconfirmed` is a new state, not a rename), badge gating in clients |
| **W6** | Static-library NilesCore with platform guards, HomeKit entitlement + keychain group, XcodeGen single-target spec, Mac build docs, tvOS multi-platform precedent | Any Catalyst/menubar target in-repo (spike is external), macOS build notes, the approval-queue popover UI |

## Spec assumptions this research confirms or corrects

1. **Confirmed**: the spec's parity matrix matches the code — scene/zone/group deletion, per-type structure mutation, undo with divergence checks, multi-home read threading all exist as claimed.
2. **Confirmed**: "one registry entry each" is achievable at the planner layer; every tool maps to one planner function and one `HomeKitOperation` case.
3. **Correction (nuance)**: the write registry is a hand-written static list, not yet generated from a core registry — the CRUD-core refactor (spec: "the core lands first") is the prerequisite that makes generation true.
4. **Correction (nuance)**: undo is not currently agent-reachable as a tool; the spec's `create(.undo, …)` resource model would *add* agent-facing undo, not wrap an existing verb.
5. **Note for W1**: the `readable == false` foreign-predicate path is the existing honest-read mechanism threshold predicates must integrate with — a Niles-written threshold predicate that serializes back as unreadable would be a parity failure by the spec's own evidence rule.
6. **Note for W4**: the event store's cap+prune requirement has no in-repo precedent — every existing store is either bounded by proposal TTL (24h) or explicitly justified as unbounded-safe (`ActivityLog`).
