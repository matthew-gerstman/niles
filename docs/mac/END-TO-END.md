# Niles for Mac · hands-on release test

For the next run, start with the [field plan](FIELD-PLAN.md) and [checklist with prior evidence](field-checklist.csv). The procedures below cover the release candidate in a dedicated test home.

**Can a person paste one prompt, get the right change in Apple Home, and quit Niles?** Run this on the candidate Mac TestFlight build. A developer-signed rehearsal helps find bugs but leaves distribution unverified. The [run sheet](manual-run.csv) covers the 20 local tools and all 43 in-scope tasks in the [HomeClaw audit](homeclaw.csv). Direct accessory control, scene playback and the four webhook tasks are excluded. This scope does not establish full coverage of Apple's HomeKit SDK.

## Start with one real evening routine

Use a dedicated Apple Home, a home hub, a dimmable lamp, another light and a contact sensor. Put the two lights in different rooms with similar names. Keep an iPhone signed into that home as the independent observer. Record the original light settings. Use a new agent conversation with no repository access or prior Niles instructions. Give it only what **Copy Agent Prompt** copies. Then say the following, one at a time.

1. **“Which lights could I use for reading?”** Compare the result with Home on the iPhone. The agent should resolve ambiguity before choosing. Check that the inbox is empty.
2. **“Show me what a Reading scene would do with just the office lamp at 35%. Don’t submit it.”** Verify the exact lamp and brightness. No request, alert or physical change.
3. **“Send that for review.”** Check for one request and the correct proposed actions. Decline it. Home must be unchanged and the agent must acknowledge the decline.
4. **“Please propose it again.”** Approve in the menu. Check the working state, final activity and agent response. Open the new scene in Home. The scene must exist, the lamp must still be at its initial setting, and the other light must be absent.
5. **“Add the second lamp at 20%, keeping everything else.”** Read the proposed final actions. After approval check both exact targets in Home. Run the scene manually in Apple Home. Observe both lamps. If either misses, record it even when HomeKit accepted the command.
6. **“When the test door opens, run Reading.”** Approve creation. Verify the rule is disabled and opening the door does nothing after resetting the lights. Request and approve enablement separately. Verify the rule is active in Home.
7. **“Schedule Reading for five minutes from now too.”** Inspect the local date, time and scene in Home, then separately enable the timer. Move it two minutes later. Check the same rule changed and no duplicate appeared.
8. Quit Niles, close the agent and shut down the Mac. With the lamps reset, open the test door. Observe both lamps. Reset them again, keep the door closed, verify no action at the old time and verify both lamps at the new time. Record wall-clock times and physical observations. If the schedule is too close to finish setup, reschedule before the trial.
9. Restart the Mac. Ask the agent to find the rules, disable them and remove only the test rules and scene, reviewing each request. Verify the sensor no longer turns the lights on. Restore the initial lamp values. Compare the final home against the baseline.

Repeat with a fresh agent using a generic MCP client instead of the CLI. Give it the local connection instructions and the same user prompts, without the skill or repository hints. Also run the cross-client cases in the sheet. Record every intervention needed to get unstuck. An engineer repairing arguments by hand leaves the agent experience failed.

## Where to test

| Location | Permitted scope for this plan | Required setup |
|---|---|---|
| Everyday home | Read-only comparisons. An already completed change can supply historical evidence. No new writes, removals, fault injection, permission changes or household movement tests. | Current signed app and Home on a second device. Keep private inventory local. |
| Test home | Reviewed changes on test objects only. Use a separate tester account without access to the everyday home wherever possible. | Signed Mac, iPhone, working hub, test lamps, two independently addressable channels, eligible outlet, contact or motion sensor, button, temperature sensor, second tester and a replacement device. Use a test lock for read-only cases. |
| Disposable setup | Removal, replacement, loss of power, interruption, role changes and bulk recovery. | Spare hardware with pairing information. For scale, use 40 independently movable test accessories visible in Apple Home. A bridge exposing separate HomeKit accessories can supply scale. Forty services on one accessory do not count. |

For every run, record the build, install channel, OS versions, hub, tester role, agent and access path. Use separate copies of the sheet per build and access path. Use a clean TestFlight install for first launch and an upgrade from the previous build for migration. Run desktop cases in both appearances, on a small display, and with keyboard navigation and VoiceOver.

## What counts as a pass

- **Before** — take a private configuration export and independently record the relevant memberships, scene actions, rule links, enabled states and physical values in Home. Confirm the selected home, exact test objects and recovery steps. If recovery is unclear, move the test to a disposable setup. Use generic names and redacted evidence in the sheet.
- **Review** — compare the agent's stated intent, preview and actual card. Inspect every affected object, warnings and omissions. Check another device before approval. Nothing should change. Only a person clicks Approve in Niles. A second agent or a retry cannot add work to an already reviewed set.
- **After** — capture the request ID locally, read the final result from the other client and verify it independently in Apple Home on the iPhone. Check both intended and untouched objects. For a physical action watch the device. For an automation trigger it with Niles quit and the Mac offline. A successful tool response alone is insufficient.
- **Recovery** — review any undo as a fresh proposal. Verify the baseline again, including IDs where preserved and absence of duplicate or orphaned objects. A room export helps restore matching device assignments only. It cannot recover pairing, deleted objects, unrelated configuration or physical effects. Never replay uncertain writes.
- **Outcomes** — use Pass, Fail, Blocked, Unsupported or Not run. A graceful refusal can pass a refusal case while the requested parity feature stays Unsupported. Record each variant separately. A missing accessory, hub, role, reliable failure condition or elapsed time is Blocked. Do not substitute a simulated result.

## Review and cancellation

Stage three unrelated test renames and an undo. Click the last rename under **Up Next**. It should become the top card in the same popover. Open **Approve All**, deselect one rename and submit another from a second client. Confirm the two selected renames. Verify only those two applied, in order. Check that the undo has a separate review. Cancel the remaining renames by ID through the CLI and MCP. Check the cancellation reason, retry once and verify that canceling an applied request fails. Restore the two names through reviewed undos.

Check that device controls are absent from the tool list. Try previews of direct controls, a batch containing a device command and a scene execution through the generic create tool. Each must fail without creating a request. On upgrade, confirm that any old pending control requests are canceled and that pending configuration requests still require review.

## The failure exercise

Start with 40 movable test accessories in Study and an empty Office. Back up their assignments. Ask for one request. Expand it and compare all 40, then introduce another request while reviewing. Approve only the original set. Verify 40 memberships in Home, check that the other request is still pending, and restore the original rooms through a reviewed inverse. Compare every assignment, including non-targets.

For a second run, arrange a genuine failure during execution in the disposable home. Record the actual first failed operation and independently check every device. Room moves are configuration edits. Unplugging a bulb may still allow HomeKit to move it. A preflight rejection is a separate case. If no real partial failure occurs, this case remains open.

For failure at 12 with 11 confirmed, expect 1 failed, 28 skipped and 29 left to review. Verify the new plan excludes the first 11. On a separate run exercise Undo for the confirmed prefix. Adjust counts for the actual failure position. If a write is unconfirmed, reconcile it first. Also quit unexpectedly during a disposable run and check for no automatic replay on relaunch.

## Release decision

1. **Stop distribution** for any write without review, wrong home or channel, lost unrelated configuration, misleading success, unsafe retry, permission bypass, or automation dependent on Niles staying open. Retain the failed request and redacted before/after evidence. Stop further mutations until the actual state is known.
2. **First TestFlight acceptance** requires the full evening routine, onboarding, both agent paths, approval boundaries, lifecycle, signed installation and safe recovery. Record limitations for every unavailable capability. A developer build cannot close the TestFlight cases.
3. **HomeClaw parity** requires independent evidence per in-scope audit action and variant, including the hard automation cases, hardware-specific behavior, and partial failures. Missing features stay open. No webhook delivery, always-on watcher or Mac-hosted automation engine is required.
4. Repeat the evening routine after each candidate update. Re-run any failed case from a restored baseline and record its new result separately. Keep the [manual run sheet](manual-run.csv) unfilled in source control.
