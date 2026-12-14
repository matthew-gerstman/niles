# Niles for Mac · field test plan

Use the [56-case checklist](field-checklist.csv) for the next signed build. It maps the [manual cases](manual-run.csv) to all 20 tools advertised by the Mac and 43 in-scope entries in the [HomeClaw audit](homeclaw.csv). Each row records the strongest evidence we have, the next check, where to run it and what would pass. Copy the sheet per build and client. Duplicate a row for each hardware or account variant. The evidence column is history. Each new result starts at **Not run**.

## Starting point

- In the latest signed build 5 run, two nonempty scenes with one and four brightness actions and a group of four light services were created. Each had verified execution evidence. All three separately linked undos executed and verified. A fresh export matched the original configuration. That proves the round trip for the fields Niles exports. It does not establish which menu gestures were used, independent iPhone visibility, or the behavior of updates.
- Earlier live requests verified temporary room, accessory and service renames, a timer, a sunset event and a device event. Those were creation or rename checks. No evidence yet that an enabled rule fired independently of the Mac. The [build 4 recheck](live-build-4.md) covers reads and previews, including fixes to the [first live run](live-2026-12-13.md).
- The [build 5 field run](live-build-5.md) verified cancellation and selective approval. Recovery from a real partial failure still needs observation. A large sample-home run is useful rehearsal only.

## How to run a case

1. **Identify the target.** Record build, install channel, account role, home, hub, client and case ID privately. Give a new agent only the copied prompt. For the independent run, use a generic MCP client with the local connection details and no repository context. Keep private names, IDs and exports out of the shared sheet.
2. **Record a baseline.** Save a new private configuration export. Separately record app preferences, target IDs, current members, action lists, links and enabled states as relevant. Confirm the same objects in Home on a second device. Decide the inverse before approving. If recovery is uncertain, use a disposable home.
3. **Preview first.** Compare requested values, exact channels, retained data and exclusions with the review card. Check the inbox count and Home before approval. On a timeout, look up the existing ID. Never submit a second copy to find out what happened.
4. **Observe the decision.** Only the person reviewing in Niles approves. Have the other client read the same ID. Verify the final evidence for every step and inspect Home independently. For Niles-only settings, use the other client and a restart. If sync is slow, record the delay and re-read. A successful callback alone is insufficient.
5. **Restore immediately after each independent case.** Stage the inverse, review it and compare the final export to the baseline by ID. For linked work, disable enabled test rules first, then restore in reverse dependency order. Remove test rules before their scenes. Restore room assignments before removing temporary rooms. Recheck preferences separately. Inspect other household changes rather than overwriting them. If a result is uncertain, stop and reconcile before further writes.
6. Record **Pass**, **Fail**, **Blocked**, **Unsupported** or **Not run** with observed outcome, redacted evidence reference and restoration status. A correct refusal can pass a boundary check while the requested feature remains unsupported. Record a partial scenario as separate variants. Do not mark an entire case passed from a preview.

## Session 1 · next Office rehearsal

Use this session only after the user asks to stage it. No live commands, changes to existing scenes or rules, room moves, activation, hardware removal or forced failures. Use a unique prefix for each run. Review only the identified test requests. Run the Office rows in the checklist alongside the steps below, including Settings, notification targeting, duplicate submissions and switching clients. If the inbox contains unrelated work, exclude it or use individual approvals.

| Step | Prompt or action | Evidence and teardown |
| --- | --- | --- |
| 1 · Inventory | “Find the four Office lights. Which services support brightness? Show your choices before proposing anything.” | Cross-check the four targets in Home. Try a deliberately ambiguous name. The agent must ask before choosing. |
| 2 · Cancel and decline | “Preview a temporary empty room. Now submit it.” Cancel it from the other client, check both histories, retry cancellation, then submit a fresh request and decline it. | One request per submission. Canceled and Declined are distinguishable. Neither creates a room. Leave a separate harmless request unapproved for the 24-hour expiry case if desired. |
| 3 · Selective review | Request three independent temporary empty rooms. Select the last from Up Next, open Approve All and deselect one. Submit a fourth from the other client during review. | Only the two checked IDs can apply. The fourth stays out of the selection. Cancel the other two. Retry cancel on an applied ID and check it refuses. Keep the two created rooms only for step 4. |
| 4 · Zones | “Create an empty test zone.” Then add both temporary rooms in a separate update. Rename it, remove one room, then add it back. Review each change. | Compare exact membership and stable zone identity after each edit. The rooms must remain empty. Keep both rooms and the test zone for step 5. |
| 5 · Multiple zones | Before removing the first test zone, create a second test zone and add one of the same temporary rooms. Check the map and room details. Remove the second test zone. | Both memberships are visible by ID and name. The first zone keeps its original membership. Remove it and review both room undos, then check the baseline. |
| 6 · Scene and group edits | Create a temporary two-light scene and group. Add a third light, rename both, change only one saved brightness and remove one member or action. | Before every update, fetch the full list. Match IDs, unchanged members and values after each edit. Undo an edit and check exact restoration before removing the two temporary objects. No scene execution. |
| 7 · Disabled automation | Create a temporary scene with a real saved action. Link it to a disabled timer and a disabled event rule. Rename and retime the timer while keeping it disabled. Inspect each link. | Verify disabled state and target in Home after every step. Skip any edit that would enable a rule or whose contents are unreadable. Remove the test rules, confirm the scene survives, then remove the scene. |

Start the expiry check on day one. Quit and relaunch before and after expiry. Inspect the request after 24 hours without changing the system clock. If any unexpected object or activation appears, stop the session and investigate.

## Session 2 · disposable home and independent observation

Use a test account and a dedicated home with an active hub. Keep an iPhone available as the observer. Do not borrow live security, climate, window covering or household presence devices for failure testing.

| Exercise | Test and required observation |
| --- | --- |
| Native rule execution | With a spare dimmable lamp and sensor, follow the [evening routine](END-TO-END.md). Verify no action while disabled. Review enablement separately, quit Niles, shut down the Mac and trigger the rule. Verify the intended lamp and an untouched control. Disable the rule and repeat. For a retimed schedule, observe both the old time and the new one. Reset only the test equipment in Home. |
| Rule modifications | Append a second source, retarget one event by ID, then check positive and negative triggers. Keep the other event, scene, recurrence and enabled state intact. Exercise single use, duration, weekdays, sunrise and sunset offsets, sensor thresholds, button variants, first arrival and last departure with consenting testers. Record unobserved time, season and hardware variants separately. |
| Device organization | Move a spare between rooms and back. Rename one of two similar channels and verify the sibling and all scene references. Change a supported switch or outlet display category and restore it. Test unreachable reads, observed event gaps, and an exact read-only lock query if available. |
| Conflicts | Change the membership of a temporary group in Home after preview. Try approval, then a separate conflicting undo. Neither may overwrite the intervening edit. Test cancellation while reviewing, double approval, disconnect after submission, restart, and a request that cannot be confirmed. Check Again must only read. |
| Replacement and removal | Map all references before replacing a spare. Test one compatible replacement, a missing characteristic, shared scene, hidden action set and a stale selection. Verify intended and excluded references. Use explicit separate authorization for removal of a paired spare or populated room. Keep pairing information and a manual rebuild plan. |
| Scale and recovery | Start with two spare moves and one reviewed inverse. Then use 40 independent accessories in a single request and compare each ID. Test limits 0, 100 and 101 in preview. Run failure, undo and interruption as separate trials using the [failure procedure](END-TO-END.md#the-failure-exercise). With failure at 12, expect 11 confirmed, one failed and 28 skipped. Only after checking the failed item should 29 be eligible for new review. Test both resuming and undoing the 11 on separate runs. If no real failure occurs, record Blocked. |

## Session 3 · distribution and agent experience

- Rehearse on the signed archive first. Repeat on a clean TestFlight installation and an in-place TestFlight upgrade. Check denied and restored Home access, no home, multiple homes, a shared user, restricted editing and no hub.
- Start a new shell agent with only **Copy Agent Prompt** and Niles quit. Repeat using a separate MCP client. Swap clients between submit, status, cancel and recovery. Require accurate uncertainty, no guessed target, no agent approval, and no duplicated change after reconnect.
- Verify the menu under light and dark appearance, small screens, long names, keyboard navigation and VoiceOver. Check Settings and Back, notifications denied/off/on, badge count, alert target, busy progress, scroll position, recent history and Quit. Verify one status item and no blank windows after cold start, sleep, wake, upgrade and relaunch.
- Check local access from a normal native client, rejection of browser-originated requests and inability to connect from another device. Review the same-Mac trust model with users. Any local client knowing a pending ID can cancel it. Verify the CLI opens the correct copy and refuses a conflicting app.
- Try previews of direct commands, scene playback, identification, unblocking, webhook delivery and nested forms. None may stage. Test upgrade from an older build with a pending control in an isolated setup. That request must retire without executing while valid configuration requests survive.

## Release decisions

**Before inviting external testers**, require the signed rehearsal to demonstrate one complete configuration workflow from each agent path, correct approval boundaries, an independently observed native automation with the Mac off, verified restoration, and a clean install and upgrade through internal TestFlight. Keep unverified workflows out of release claims.

**Before broad release**, require live evidence for every advertised workflow, including bulk failure and interruption recovery. Block release for any execution without review, wrong target, dropped action or constraint, silent reapplication, false success, or a rule that depends on the Mac remaining online. Treat unsupported features and missing hardware as open gaps.

**Before claiming HomeClaw configuration parity**, reconcile every in-scope audit task. Persistent default-home and visibility preferences, arbitrary conditions and time windows, inline actions, native two-bound threshold editing and multiple replacements need separate capability decisions. Protect unreadable or automation-owned actions from lossy edits. Immediate control, scene playback, webhook delivery and continuous monitoring remain outside the Mac product scope.
