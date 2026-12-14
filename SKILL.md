---
name: niles
description: Read and configure Apple Home with the Niles Mac app and its bundled CLI. Use for HomeKit inventory, rooms, scenes, service groups, automations and reviewed changes on this Mac.
---

# Niles for Mac

Use the app that supplied the prompt. Set `SKILL` to the absolute path of the bundled `SKILL.md`. If reading a repository copy, get the installed path from **Copy Agent Prompt** in Niles.

```sh
NILES="$(dirname "$SKILL")/../../../Helpers/niles"
"$NILES" status
"$NILES" tools
```

The command opens its own app on demand. No pairing is needed. Wait for `access: ready`. If access is denied, ask the user to allow Home access. If another copy is running, ask them to quit that copy. A fixture is a sample home.

Use Apple Home for immediate device control or running scenes. Niles saves configuration. Only the person using the menu bar can approve changes.

## Find the target

- Start with `"$NILES" search "Desk"`. Use `show` for an overview and `show scene "$ID"` for details. Other kinds are home, room, zone, group, trigger and accessory. Clarify ambiguous matches before choosing an ID.
- Use `schema TOOL` for exact arguments and `call TOOL 'JSON'` for any listed tool. Use `-` for JSON on stdin. For each `nextCursor`, repeat the original `call search` or `call get_details` arguments with `cursor` added. Keep the first overview page when combining rooms.
- Use `map` for all room `zones`, service IDs and channels. Groups contain services. Match the channel's `reviewLabel` and pass its service ID as `service` in actions and events. Ask if the channel is unclear. A read-only channel can supply events.
- `events` shows characteristic changes and reachability observed while Niles was open. A scene's `lastExecutionDate` gives only its latest run. For a fresh lock reading call `get_lock_state` with `homeId`, `accessoryId` and `serviceId`. Treat unavailable readings as unknown.

## Request and verify

For a requested rename, substitute the resolved room ID. Inspect the preview before submitting the same arguments once.

```sh
"$NILES" preview rename '{"entityId":"ROOM_ID","newName":"Office"}'
"$NILES" propose rename '{"entityId":"ROOM_ID","newName":"Office"}'
```

Report the returned `id` and what needs review. Check `"$NILES" request "$ID"` or `"$NILES" wait "$ID" 30`. A timeout returns the current state. If a reply is lost, check the inbox before doing anything else. Never replay a submission automatically.

- `staged` awaits review. `approved` is in progress. `denied` and `expired` apply nothing.
- Report success only for `executed` with verified evidence. Recheck `write_unconfirmed` by ID. For `failed`, inspect each entry for applied, failed and skipped work before planning recovery.
- `cancel "$ID"` withdraws a pending request immediately and returns `denied` with a cancellation reason. Only withdraw on request or to correct your own mistake. `undo "$ID"` submits an available inverse for fresh review.

## Plan safe edits

- Read every page before `update`. Send the full desired list of scene actions, zone rooms or group members. Delete only on explicit request. For replacement hardware, inspect `migrate_actions` without `apply` before proposing a rewrite.
- Use `stage_batch` for up to 100 independent operations in one review. Each entry in `operations` has `tool` and `arguments`. All validate against the starting home. Wait for newly created IDs before referencing them. Execution stops on failure without rolling back earlier steps.
- Create a timer or event automation with a `sceneId`. New rules start disabled. Submit `set_trigger_state` separately for activation or timer changes. Preserve the enabled state on rescheduling and use whole minutes. Apple Home runs saved rules after Niles quits.
- Inspect the trigger and its `linkedSceneIds`. Leave read-only scenes and unreadable rules alone. Never drop a requested condition or substitute a background task. A duration uses `endEvents:[{"durationSeconds":300}]`.
- For event edits, `appendEvents:true` adds events. `replaceEventId` with one event replaces one. Otherwise `events` replaces the list. Refresh IDs after edits. For presence, `everyEntry` and `everyExit` accept `homeUsers` or `currentUser`. Use `homeUsers` for `firstEntry` and `lastExit`.

Before a bulk move, save a private local snapshot. Keep household data out of chat, shared drives and source control.

```sh
SNAPSHOT="$(mktemp -t niles-inventory)"
"$NILES" backup > "$SNAPSHOT"
```

Keep the path for recovery. `"$NILES" restore-rooms < "$SNAPSHOT"` previews differences. Only on request, add `--submit` before the redirect to queue matching room moves. This cannot restore pairing, deleted devices or other settings.
