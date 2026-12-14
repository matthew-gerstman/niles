# What Niles can configure on Mac

The signed build 6 CLI and MCP client expose the same 20 tools. The table distinguishes changes that other HomeKit clients can observe from information Niles keeps locally.

| Tool | What it does | Limits |
| --- | --- | --- |
| `search`, `get_details`, `get_device_map` | Read the [HomeKit home](https://developer.apple.com/documentation/homekit/hmhome) and organize the results for agents. | The map is a Niles view. A room can belong to [multiple zones](https://developer.apple.com/documentation/homekit/hmzone). Use the complete `zones` collection. The old singular field appears only for one zone. |
| `get_lock_state` | Request a current reading from a specific lock service. | No lock control. Live testing still needs a suitable test lock. |
| `create`, `update`, `rename`, `delete`, `assign_accessory_to_room`, `rename_service` | Manage supported rooms, zones, scenes, service groups, automations and existing accessories. | Each object supports a different subset. [Service groups](https://developer.apple.com/documentation/homekit/hmservicegroup) group services for Siri. A single tile in Apple Home is not guaranteed. Pairing new hardware is outside this workflow. |
| `set_display_as` | Set the [associated service type](https://developer.apple.com/documentation/homekit/hmservice/updateassociatedservicetype%28_%3Acompletionhandler%3A%29) of an eligible outlet or switch. | Niles offers light, fan or default. Changing the association adds no hardware capabilities. |
| `set_trigger_state` | Change a timer schedule or enable or disable a native automation. | Activation requires its own review. Apple Home runs enabled rules. Native execution with the Mac shut down still needs a dedicated field test. |
| `get_events` | Read local observations from [HomeKit callbacks](https://developer.apple.com/documentation/homekit/hmaccessorydelegate). | The Mac observes characteristic changes and reachability while open. It has no full execution history. Scene details can include Apple's [last execution date](https://developer.apple.com/documentation/homekit/hmactionset/lastexecutiondate). |
| `migrate_actions` | Find references to an accessory and propose rewriting supported scene actions and event sources. | Niles composes individual edits. It cannot swap hardware, carry over pairing, rewrite every hidden action or guarantee a complete migration. Re-read IDs after edits. |
| `status`, `preview`, `stage_batch`, `get_proposal`, `cancel_proposal` | Handle readiness, planning and local review. | Approval belongs to the user. A batch can stop partway through. Undo is a reviewed inverse when available. |
| `export_configuration` | Save a private snapshot of what Niles can read. | Room recovery proposes device moves. The snapshot cannot restore a whole home or recover pairing. |

## Build 6 findings

- Removed Niles-only nicknames from both clients, the shared planner, search and exports. Native accessory and service renames still work. Old activity is retained. Unapplied nickname requests and mixed batches containing one are canceled on upgrade.
- Fixed a single-zone assumption in the map and room details. Overlapping membership was tested in the package, and all room memberships in the live home reconciled with the export.
- Removed a Mac scene-execution filter whose data source existed only in the phone app. The signed Mac refused the unsupported filter and accepted reachability queries.
- The [build 5 trial](live-build-5.md) found that relinking a rule can change an event ID even when its source and value stay the same. Fetch the rule again before editing by ID.
- Two follow-ups remain. A batch preview can warn about a linked rule that an earlier step removes. The room planner also needs to distinguish Apple's [immutable default room](https://developer.apple.com/documentation/homekit/hmhome/rooms) from user-created rooms before offering a rename or deletion.
