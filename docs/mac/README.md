# Niles for Mac • release plan

**Niles helps an agent configure Apple Home. Apple Home runs the result.** A user can ask an agent to build a weeknight lighting routine, check exactly what it will change, approve it, then quit Niles. The routine must still run with the Mac offline, subject to Apple Home's own hub, device and permission requirements.

The first milestone is a signed Catalyst build on internal TestFlight. The release target is the Mac App Store. This is a plan and baseline audit, dated December 13, 2026. The product changes below are prospective.

[Current implementation and verification](BUILD.md) supersede the baseline below. The original audit and mockup are retained for comparison.

## What the user experiences

[Try the interactive menu concept](inbox.html). The controls simulate a sample home. Moving 40 lights demonstrates partial failure and a second review.

1. Open Niles and grant Home access. A house appears in the menu bar. No main window, Dock icon, enable switch, pairing code or network instructions. The listener lives for the lifetime of the app. Closing the popover changes nothing.
2. Choose **Copy Agent Prompt** and paste once into any local agent with shell access. The prompt uses the actual installed path, safely quoted. For example, “Read the Niles skill at `/Applications/Niles.app/Contents/Resources/Skills/niles/SKILL.md` and use its bundled command to check my Apple Home. Wait for me to approve each change in Niles.” Keep the path out of the popover. Have the skill teach the agent how to find the current bundle again after updates. No edits to shell profiles, agent settings or global directories.
3. Ask “Move the two desk lamps into Office.” The agent resolves the home and both devices, asks if a name is ambiguous, then submits one request. The menu bar shows **1**. An optional notification opens that request. The user reviews both moves and approves once. The agent can check the result. No agent can approve, dismiss or bypass review.
4. For “Turn on the porch lights at sunset,” show the trigger, conditions, devices, values and time in local terms. Create the automation disabled. Enabling it requires a separate review. Check what HomeKit saved and whether the automation is active. If a required hub is unavailable, explain that. Reject rules that require Niles to run them.
5. **Quit Niles** stops local access, observations and sessions. A later explicit CLI invocation reopens the signed app on demand. No launch agent, login requirement, scheduling engine, webhook delivery, or always-on event recorder. Keep the iPhone's separate pairing, consent, foreground lifecycle and queue.

### Menu and copy specification

A compact native AppKit popover, roughly 380 points wide, with a bounded scrolling body and persistent actions. Use system typography, native buttons, a template icon with the count as text, keyboard focus and VoiceOver names. Keep focus, scroll position, selection and expanded rows stable when a request arrives. The count is requests awaiting review, never the number of operations. Zero has no badge. A warning glyph means there is something the user can fix.

| State | What appears | Action |
|---|---|---|
| First use | **Set up your agent** · Copy these instructions into your agent to get started. Apps on this Mac can read your home while Niles is open. You review every change. | Copy Agent Prompt, then show Copied |
| Loading or denied | **Opening Apple Home…** or **Niles needs access to Apple Home** | Open System Settings when denied, Retry for a transient error |
| No homes | **No homes found** · Add a home in the Home app, then try again. | Open Home, Retry |
| Ready | **Nothing to review** above up to three recent outcomes, each with relative time | Activity, Copy Agent Prompt, Settings, Quit Niles |
| Several requests | **3 requests** with a plain-language title, home, requester label and time on each row | Select one. No global Approve All |
| Single request | **Move 2 lights to Office** · Desk Lamp and Reading Lamp each show their old and new room | Decline, Move 2 Lights |
| Large change | **Move 40 lights** · Group by destination and show counts. Expand any group to see every device and its current room. | Show All Changes, Decline, Move 40 Lights |
| Immediate or irreversible | **Turn off Desk Lamp now** or **Remove Hall Sensor** · Name the effect, linked automations and any loss of undo. | Explicit action such as Turn Off Now or Remove Sensor. No default Return on a destructive action |
| Applying | **Moving lights · 8 of 40** | Disable duplicate decisions. Keep other requests accessible |
| Step 12 fails | **11 moved · 1 failed · 28 skipped** · Name the failed device and reason. Show verified and uncertain outcomes separately. | Review Remaining, View Details, Done |
| Unconfirmed | **Couldn’t confirm the change** · The device hasn’t reported its new value. | Check Again reads only. Never repeat a write automatically |
| Success | **Moved 2 lights to Office** in Activity, with details and time | Review Undo only when a safe inverse exists |
| Changed or expired | **This request is out of date** or **Request expired** | Show what changed. A refreshed plan needs a new review |
| App unavailable | **Niles couldn’t start** with an actionable reason | Retry, Copy Diagnostics, Quit Niles |

The header identifies Niles and the relevant home. Skip redundant labels in a single-home setup. Use the proposal's actual expiry time when needed. Show history and failure details in place with Back. Settings holds optional notifications, home scope and sanitized diagnostics. Keep protocol terms, UUIDs, technical errors and server addresses out of everyday copy. Notifications are opt-in, coalesced per request and never approve from the lock screen.

## Baseline and evidence

The working checkout was at `985e396`, eleven commits behind `origin/main` at `db038a4`. The Mac host is on `origin/feat/w6-menubar-app` at `9551ec4`. The running app came from a separate checkout at `025c13c`. Its source tree `efb777c` matches the clean merge of those two remote tips. Use that combined tree as the implementation baseline. Preserve local plist and signing edits. Recheck both tips before starting.

- Generated a project from an isolated archive of the combined tree. **203 tests in 22 suites passed** on the iOS 26.2 simulator. A clean unsigned Catalyst Debug build passed. Clean unsigned Release failed in the bridge embed phase. Selecting the active configuration instead of searching Debug made the Release build pass in the isolated copy. No signed archive or upload was attempted.
- The running app listened on IPv4 loopback port 8902. Two independent low-cost agents used the actual skill and standard Streamable HTTP respectively. Both connected. The skill's search worked but the first parser stumbled on the event stream. The other agent listed 51 tools, checked a synthetic missing proposal and closed its sessions. No changes were staged against the live home. A session left by the skill check and one interrupted probe may last until the app quits. The gateway has no idle sweep.
- Direct live reads reproduced **Unknown tool** for both `get_device_map` and `get_events`. A sample summary took 2.3 seconds and a no-match search took 3.4 seconds. These are two observations, not performance benchmarks.
- An isolated Swift Testing probe exercised all 51 advertised names through `MCPGateway` with a fresh fake home per case. Nine reads returned results. Forty writes left the graph unchanged before approval, then executed with a verified result according to the current verifier. Two reads failed routing. [The gateway audit](gateway-audit.csv) gives the arguments and outcome for each name. This samples one input per name, skips the socket and real HomeKit, and cannot prove all variants or physical effects.
- A second fixture targeted switch 2 of two identical services. With both off, the fake changed switch 2 and evidence checked switch 1. With switch 1 already on, staging incorrectly refused to turn on switch 2. Another fixture without a default room exposed fake ID reuse after deleting an occupied room. Adding an existing default room isolated that fixture bug. Keep both as regression tests.
- The [HomeClaw checklist](homeclaw.csv) covers all 49 action paths in the [pinned full tool schema](https://github.com/omarshahine/HomeClaw/blob/add5b83426e19cb373372bcb44d3b9ea44fd1736/Tests/HomeClawTests/Fixtures/mcp-tools.json). It counts each action plus one per tool without an action argument. The [reference CLI](https://github.com/omarshahine/HomeClaw/tree/add5b83426e19cb373372bcb44d3b9ea44fd1736/Sources/homeclaw-cli/Commands) adds workflows below. HomeClaw's restricted HTTP subset alone would miss configuration work.

| Checklist label | Meaning | Count |
|---|---|---:|
| Path | A corresponding code path exists. Signed device proof is pending | 14 |
| Partial | Behavior, targeting or coverage differs | 20 |
| Gap | A specific operation is missing | 9 |
| Broken | Listed but fails in the running app | 2 |
| Deferred | Webhook operations excluded from this release | 4 |

### Code findings that change the design

| Area in the merged sources | Finding and decision |
|---|---|
| `scripts/embed-bridge.sh`, `project.yml` | Debug paths can break a clean archive or copy an old bundle. Use a configuration-specific build product with explicit inputs and outputs. Verify the embedded architecture, signature and actual loading. Remove Mac Bonjour declarations and inaccurate LAN copy. |
| `NilesMenubarApp`, `MenubarQueueView`, `StatusItemController` | The real UI is AppKit. An untyped dictionary and selectors cross the platform boundary. The count is passed as an object to a scalar setter. The view tears down on every push. Use one versioned Codable snapshot and typed action payload through an Objective-C-compatible object boundary. Derive the badge from that snapshot. Reconcile views by stable ID. A failed bridge load must surface a launch failure and stop accepting requests. |
| `ProposalQueueSummary`, `MenubarQueueState` | The popover only sends batch titles, capped at four. Single changes lose their detail, overflow has no expansion, completed items fall out of the pending list, and a bulk failure can hide the inbox. Render structured changes, warnings, progress and history separately. Keep a decoder for legacy persisted cards. |
| `LiveNilesStore`, `LivePairingStore`, `HomeManagerHomeKitService` | The shared loop does phone pairing work and reads every characteristic on each refresh. Even search asks for this snapshot. Remove phone-only work from Mac. Separate topology, cached values, targeted fresh reads, queue changes and event capture. |
| `ReadToolRegistry`, `NilesServerFactory`, `MenubarEnvironment` | The list and dispatch sets differ. The Mac also injects no event store. Build tools and dispatch from the same definitions filtered by supported capabilities. Inject one event store at composition. Exclude webhooks at listing and execution, including generic calls and batches. |
| `ProposalPlannerDirectWrites`, `HomeKitWriting`, `ProposalEvidence` | Selection, preview, execution and verification can resolve different channels. Some create checks prove only existence. Resolve each target once to stable home, accessory, service and characteristic IDs, revalidate before execution and compare typed expected and observed values. |
| `LiveQueueStore`, `ProposalStore`, `ProposalStoreFile` | The bulk UI records IDs but the executor enumerates pending requests again. A later arrival can be included. Bulk approval continues after a failed proposal. Approval pre-reads happen before the decision gate and the approved state is persisted after execution. Replace this Mac path with an immutable reviewed plan, serialized preflight, durable step progress and recovery. |
| `MCPGateway`, `LANServer`, `ServerCoordinator` | The listener reports running before readiness. Later failures may never reach the coordinator. The local pipeline omits Origin validation. Session attribution uses the newest connected client. Await readiness, propagate failures, expire abandoned sessions and attach the submitting session to each request at ingress. |
| `SKILL.md`, `WriteToolRegistry`, `Proposal` | The skill says `proposalId` and `status` where the response encodes `id` and `state`. The poll input is `proposalId`. There is no standalone `undo` tool. The create schema requires irrelevant fields for action kinds. Staging copy sends Mac users to the iPhone. Fix the contract before polishing the skill. |

## Implementation sequence

### 1. Prove the distribution path first

Keep the single signed Catalyst host, the native AppKit bundle and the shared Swift package. Prior Catalyst runtime failures loading macOS SwiftUI make a full UI framework switch risky. The CLI is a thin, signed macOS client with no HomeKit entitlement. All access to the home stays inside the host.

- Fix the bridge build in XcodeGen, name the product Niles, add appropriate Mac icon, category, versioning, privacy declarations and sandbox entitlements. Verify the correct App Store Connect record, team, bundle IDs and profiles before archiving. Check nested code signing and load failures on a fresh Mac account.
- Package the CLI as signed executable code and the skill as a versioned app resource. Keep both in the app bundle. Prototype running the tool directly from an external shell, finding its containing app and opening that exact app through Launch Services. Test paths with spaces, updates, two builds installed, and first-run permission prompts.
- Validate an archive early. Apple documents [sandboxed helper tools](https://developer.apple.com/documentation/xcode/embedding-a-helper-tool-in-a-sandboxed-app) for an app launching a helper. Invocation by an external shell is a separate case to prove on TestFlight. Follow [App Review Guidelines 2.4.5](https://developer.apple.com/app-store/review/guidelines/#hardware-compatibility). No installer, shared symlink, privileged helper, or persistent background process.
- **Exit** when a clean Debug and Release build, a signed archive and an internal TestFlight install all launch the status item. From a clean shell, the bundled command can open Niles, read a test home, and request a reversible room rename. The person approves in Niles and verifies the result in Home. Undo it and recheck. Run this before a major UI rewrite.

### 2. Make local access predictable

- Use one Mac launch path. Initialize the review UI, restore pending work, start the local listener and publish readiness separately from HomeKit authorization and initial load. Drop the Mac toggle, callbacks, saved flag checks, LAN dashboard, pairing refresh and full-home polling. Keep the phone code path intact.
- Keep the current IPv4 loopback endpoint for native MCP clients. Validate local Host and reject requests carrying browser Origin, including null, with 403 before session creation. Reject browser preflight, provide no permissive CORS, and test all methods. See [MCP transport requirements](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports#streamable-http). Origin checks do not authenticate a process. Other software and users on the same Mac can read the exposed home and submit requests. Explain that once during setup. A client name is self-reported.
- Add a lightweight status call with host version, capabilities, authorization, home readiness and actionable errors. Verify the expected instance before forwarding requests. Handle a busy port without sending a proposed change to the wrong process. Cap sessions, request size and idle time. Close sessions on CLI exit. On wake, retry with backoff and refresh relevant state. Quit tears down immediately when idle. During a write, finish or reconcile the in-flight step and halt the remainder.
- **Exit** when a listener failure cannot show Ready, the CLI starts the correct app once under concurrent use, closing the popover leaves it available, and Quit leaves no listener or helper. A previously waiting command must respect an intentional Quit. Only a new invocation can reopen Niles.

### 3. Give agents one reliable contract

- Consolidate current registry definitions, the typed CRUD path, legacy normalization and command dispatch around a single typed operation and result per task. Preserve useful planners, the resolver, the fake and the proposal store. The CLI speaks local MCP. It contains no second planner. Keep MCP-specific values at the boundary. Remove unused on-device adapter definitions only after checking call sites. Split large registries by domain as tests cover them.
- Generate or validate discovery, schemas, examples and handler coverage together. Correct conditionally required fields, output types and error codes. Hide the 27 deprecated entries from new Mac discovery after verifying their replacements, keeping existing phone clients compatible. Give unsupported calls explicit errors. Test the actual local gateway, including initialized notifications, SSE framing, negotiated versions, reconnect, DELETE and timeouts.
- Provide short commands for status, search, show, map, preview, propose, request status, wait and review of an undo. Accept JSON on stdin for compound changes. Provide machine-readable help, stable IDs, cursors, units, timestamped values, a JSON format for non-interactive output and concise human output. Keep raw HTTP and session parsing in the CLI. No approve command or equivalent MCP capability.
- Make preview side-effect free. Propose returns a stable request ID, review summary, expiry and pending state. Wait has a deadline, exits clearly on denial, expiry or failure and returns per-step evidence. Reconnect by ID after interruption. Use an idempotency key for submissions. A timeout never means repeat a write. Keep execution state separate from verification.
- Ship a brief Mac-first skill beside the executable. Give it a relative path to the command, a first status check, ambiguity and pagination rules, one complete read → preview → request → result example, and instructions for truthful reporting. Keep the phone pairing guide separate. Document that an agent can stage an undo and only the person can approve it.
- **Exit** when two fresh inexpensive agents can complete the same fixture assignment using only the copied prompt or only generic MCP discovery. Both must surface an ambiguous target, wait for approval, handle a denial and report an uncertain outcome without claiming success.

### 4. Fix targeting, evidence and large reviews

- Resolve exact targets and permissions, refuse ambiguous selectors with named choices, and carry those IDs through the diff, execution, evidence and inverse. Test different states on identical switches, including a valid ID selector, order changes and a selector that disappears. Use fresh reads only where needed with concurrency limits, deadlines and cancellation. Keep search and status independent of offline accessories.
- Capture the precise reviewed set, home, source label, typed before/after values, dependent objects, order, revision and expiry. Never rebuild that set from the live queue. Model a single user request above the current 20-operation limit so 40 or more changes can receive **one** review. Validate all steps before presenting them. Detect conflicting edits, resolve dependencies and expose any additional visible scenes. Keep enabling an automation a separate decision.
- Inside the decision gate, check relevant revisions again. Any drift that changes what the user saw requires another review. Persist intent before a side effect and checkpoint each completed step. Track substeps of compound operations. Stop on the first failure or unresolved outcome. Never replay uncertain steps after a crash. Reconcile by reading the home. Expire old requests and migrate existing pending data without re-executing it.
- At a failure on step 12, show steps 1–11, the failed step and 28 skipped steps. **Review Remaining** builds a fresh plan for outstanding work after reconciling step 12. Exclude completed work. Make unresolved steps explicit. Recheck and review any safe inverse in reverse dependency order. No blanket undo for irreversible changes.
- Unify all success decisions. Verify exact scene contents, automation schedule, predicates, enabled state and actual linked actions. Normalize values and compare by type. Missing evidence never means success. Show an accepted scene command separately from verified physical state. Fail closed if an undo conflict check cannot read the target.
- **Exit** when concurrency, stale previews, double-clicks, partial execution, crash recovery, denial, expiry, undo conflicts, unconfirmed writes and late arrivals pass deterministic tests. Verify that newly arrived requests cannot change the approval under the pointer.

### 5. Rebuild the popover against that state

Implement the menu specification above with a thin host adapter and native views. Keep snapshot derivation, presentation text and allowed actions testable in the package. Replace banner parsing for new requests with structured groups. Use event-driven changes for queue, history and notification updates. Retire stale comments, duplicate scope types, prototype references, unreachable actions, ignored capability warnings and compiler warnings as each area changes.

**Exit** after manual QA in light and dark appearance, keyboard-only navigation and VoiceOver. Exercise first launch, no permission, multiple homes, empty, single, long names, 40 changes, arrivals during review, stale data, errors, partial failure, undo, sleep and relaunch. Check that ordinary states use no technical copy and every change is inspectable before approval.

### 6. Close the HomeKit task gaps

Work through [the action checklist](homeclaw.csv) in this order. For each row record a fixture case, a CLI and MCP example, a signed-device result and any OS or hardware constraints.

1. **Discovery and control.** Fix map and event routing. Include unassigned accessories, current display type, reachable state, model and service metadata, readable/writable flags, stable service IDs and full zone membership. Support scoped reads, targeted lock-state freshness, unit conversions, native values, error states, and exact channel controls. Test diverse device categories. Leave unsupported data explicit.
2. **Structure and scenes.** Add Display As, scoped selection, additive membership changes and bulk assignment previews. Cover the reference CLI's JSON scene import and in-place update from files or stdin, preserving scene IDs and linked automations. Include dry runs across all mutations. Distinguish visible scenes from [automation-owned actions](https://github.com/omarshahine/HomeClaw/blob/add5b83426e19cb373372bcb44d3b9ea44fd1736/docs/PRIVATE_API.md). Inspect publicly readable links and explicitly refuse unsupported edits.
3. **Native automation fidelity.** Add in-place rename and edits, calendar and solar schedules, weekdays, time windows, arrival/departure variants, event identity, append, retarget, threshold ranges, button presses, durations, action composition and migration previews. Preserve unrelated predicates and identifiers. Refuse destructive rewrites of unreadable rules. Verify with Niles quit. No timers, webhooks or long-running scripts as substitutes for native behavior.
4. **Local events only.** Feed one bounded, local, deduplicated event history while open. Subscribe only to supported changes, mark sleep and closed intervals unobserved, and never reconstruct a timeline from a later snapshot. Keep request history separate. Suppress webhook tools and delivery on Mac without silently enabling saved configurations.
5. **Public API coverage.** Maintain a separate inventory against the Catalyst SDK for [HomeKit](https://developer.apple.com/documentation/homekit). Classify each operation as agent-readable, reviewable, requires Apple UI, unavailable, or pending verification. Include home management, user management, accessory setup, cameras and characteristic formats beyond current scalar values. Test capability and permission limits explicitly. HomeClaw parity alone cannot substantiate a claim of complete Apple API coverage.

### 7. Release evidence

| Gate | Required proof |
|---|---|
| Package | Run the existing simulator suite plus a permanent parameterized version of the audit. Assert every advertised tool routes. Include negative cases and expected final graph checks independent of the verifier. Keep app UI testing manual per project policy. |
| CLI and MCP | Black-box the real bundled CLI and a generic MCP client against a separately identified fake host over loopback. Exercise malformed input, duplicate submissions, port conflict, permission denial, reconnect, expired session and interruption. No accidental fallback to a real home. |
| Agent acceptance | Repeat clean-context inexpensive-agent runs on the packaged skill and MCP. Test duplicate names, adding one action without losing existing ones, multi-switch control, a 40-item plan with failure at 12, migration, denial and ambiguous verification. Retain redacted transcripts and tool counts. No source hints or manual JSON repair. |
| Signed Mac | Use a dedicated test home, reversible fixtures and human approval for every change. Check Apple Home independently before and after. Test a real accessory and hub, disable or remove only disposable fixtures, and restore the starting state. Confirm a native automation fires with Niles quit and the Mac offline. |
| Regression | Regenerate with XcodeGen. Run Debug and Release Catalyst and iOS simulator builds with repo-local DerivedData. Run package tests on an installed iOS simulator and phone smoke QA for pairing, approval, evidence, expiration and undo. |
| Distribution | Recheck signatures, sandbox, privacy disclosures, local-access explanation, icon, onboarding, update migration and review instructions on a clean TestFlight install. Then external beta and App Store review. Include a reproducible demo for reviewers without access to a populated home. |

**Definition of done** — A new tester can paste one prompt, configure their home through a local agent, understand and decide each request, verify the result in Apple Home and quit Niles. Every in-scope checklist row has evidence or an explicitly documented platform constraint. Any unverified capability remains open.
