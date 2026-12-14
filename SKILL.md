---
name: niles
description: Read and configure Apple Home on this Mac with the Niles CLI. Find devices, edit scenes, create native automations and request changes for human review.
---

# Niles for Mac

Niles configures Apple Home. You can save scene actions and automation rules. For immediate device control or running a scene, direct the user to Apple Home.

Use the signed command bundled with this skill. Set SKILL to the absolute path of this file, preserving spaces. From its directory, the command is three levels up under Helpers.

```sh
NILES="$(dirname "$SKILL")/../../../Helpers/niles"
"$NILES" status
"$NILES" tools
```

A normal command opens Niles if needed. No pairing, installations or server settings. If access is denied, ask the user to grant Home access. Wait for ready before working. If another copy is running, ask the user to quit that copy.

## Read first

- `"$NILES" show` lists homes and summaries. `"$NILES" search "Desk"` finds named items. Clarify ambiguous matches with the user. Never invent IDs.
- `"$NILES" show accessory "$ID"` reads a device. Other kinds include home, room, zone, scene, group and trigger. Use `map` for a compact inventory. Check every entry in a room's `zones` array. A room can belong to multiple zones. Groups contain service IDs, which can differ from accessory IDs.
- `events` reports characteristic changes and reachability observed by Niles while open. Gaps are unobserved time. For a scene, check `lastExecutionDate` in its details when available. It gives only the most recent execution.
- `"$NILES" schema TOOL` gives exact arguments. `"$NILES" call TOOL '{"key":"value"}'` calls any tool. Use a single dash in place of JSON to read stdin. Follow nextCursor by passing cursor with the original arguments. The overview lists scenes, groups, zones and automations on the first page. Later pages continue the rooms. Never replace a list using incomplete results.

## Request a change

Use the correct ID from search. For example, after the user asks to rename a room, substitute that room's ID below.

```sh
"$NILES" preview rename '{"entityId":"ROOM_ID","newName":"Office"}'
"$NILES" propose rename '{"entityId":"ROOM_ID","newName":"Office"}'
```

Preview is read-only. Propose returns `id` and `state`. Tell the user what needs review in the Niles menu bar. You cannot approve. Never submit a duplicate after a timeout. Use `"$NILES" wait "$ID" 30` or `"$NILES" request "$ID"`. A wait timeout returns the current state.

- staged or approved means waiting or in progress. Denied and expired apply nothing. Failed may mean some steps ran. Check each evidence entry.
- Only report success for executed changes with verified evidence. With write_unconfirmed, check the request again without repeating the write.
- `"$NILES" cancel "$ID"` withdraws a pending request by ID. Cancellation returns `denied` with `cancellationReason` and applies nothing. Only withdraw requests the user has asked to cancel or ones you submitted in error.
- `"$NILES" undo "$ID"` requests review of a safe inverse if available.
- Use create, update, rename, delete and the task-specific tools listed by tools. Delete only on explicit request. Preserve all existing actions, members or events when replacing lists. Refuse to rewrite unreadable automations.
- For a device with multiple channels, match the reviewLabel in map and pass the exact service ID as `service` in scene actions and events. If the label does not identify the physical channel, ask the user. A channel marked `writable:false` can be an event source but cannot be used as a scene action.
- Use stage_batch with an operations array of {tool, arguments} for related changes (up to 100). Submit one review for the entire set. Enabling an automation always needs a separate set_trigger_state request. Apple Home runs saved rules after Niles quits. Never install a background task to implement an automation.

## Native automations and recovery

- Use `get_details` on the specific automation before an edit. Use `rename` to change its name. To move a timer, pass the existing enabled state and the new fireDate or recurrence to `set_trigger_state`. Use whole minutes for timer fire dates (seconds must be zero). Keep enablement separate from creation.
- Follow `linkedSceneIds` to inspect what a rule runs. Leave `readOnly` scenes, including automation-owned action sets, in Apple Home. Stop on missing links, incomplete actions or unreadable events.
- Use `sceneId` for an automation target. For a duration use `endEvents:[{"durationSeconds":300}]`. Inline actions, conditions and time windows are unsupported. Never drop a requested constraint to get a preview.
- For an event automation, `update` with `appendEvents:true` extends the list. To replace just one event pass `replaceEventId` and one entry in `events`. Without either option, `events` replaces the entire list. Check the existing predicate, service, and scene links. If a part cannot be read or identified, stop.
- Presence values everyEntry and everyExit accept users homeUsers or currentUser. First arrival (firstEntry) and last departure (lastExit) apply to homeUsers. The Mac never needs to run the automation.
- Use `get_lock_state` with homeId, accessoryId, and serviceId for a current lock read. Unknown or unavailable is never proof of security. Use `set_display_as` with accessoryId, serviceId, and displayAs light, fan, or default for an eligible outlet or switch.
- Before a bulk move, save a private local configuration snapshot with `(umask 077 && "$NILES" backup > "$NEW_FILE")` using an unused path. Keep it off shared drives and out of source control. Never paste a household inventory into chat.
- `"$NILES" restore-rooms < "$NEW_FILE"` previews differences. After the user requests recovery, `"$NILES" restore-rooms --submit < "$NEW_FILE"` sends matching room moves to the review inbox. This cannot restore deleted devices, pairing, other settings, or physical effects. Never automatically retry an interrupted change.
