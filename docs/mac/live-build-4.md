# Mac build 4 · live recheck · December 13, 2026

The nine failures in the [original live run](live-2026-12-13.md) were rechecked with the locally signed Catalyst app, the packaged CLI and a separate Streamable HTTP MCP client. The fixes cover reads, review cards and validation. Physical execution and saved automation behavior require a disposable home.

[Compare the 107 preview probes](previews-build-4.csv). Build 4 returned 65 previews and 42 refusals. The timers used whole-minute fire dates. A separate check verified that a nonzero seconds component was refused. Three expected refusals deserve context. The long name was 70 characters, the display setting was already at default, and the original replacement would collide with an existing action. A second replacement with compatible channels and no collision produced a migration preview.

| Cases | Live evidence |
| --- | --- |
| D04, S02, T04 | Five same-named power services produced five distinct cards in each of direct writes, scene actions and event sources. Every label matched the device map. Omitting the service failed with either the UUID or On. Explicit On worked. Motion and contact writes failed, and sensor event previews worked. |
| S01, T01 | Details for 32 automations matched the exported links, enabled states and event details. All 27 linked rules resolved. The 33 action sets included 12 automation-owned sets with 15 actions. Rename, update, delete, execute and link previews on a sampled owned set all failed. |
| T06 | All 21 automations with no exposed events were marked unreadable. Append and full replacement were refused for each one. A readable automation accepted previews of append and replacement by event ID. A stale ID failed. |
| T02, T07 | The planner named unsupported conditions, time windows, top-level duration, inline actions and enablement during creation. An end-event duration previewed. Invalid end comparisons, zero duration and empty sources failed. Weekday recurrence is included in the exported event detail. Mismatched weekday read-back was tested with a simulated home. |
| M01 | A replacement missing a required channel and a replacement already targeted in the same scene were refused. An eligible replacement previewed. Automation-owned sets are excluded from migration. |

The packaged skill matched the working copy. An independent MCP session found 26 tools. The CLI and MCP returned the same five event cards and rejected the same unsupported time window and read-only sensor write. Browser-origin and unexpected-host requests returned HTTP 403. The listener was bound to IPv4 loopback.

An empty optional scene ID follows the existing convention for an omitted value. The preview explicitly showed a disabled rule with no linked scene. A nonempty unknown ID was rejected.

Both overview forms paged without repeating scenes, groups, zones or automations. Accessory, event-kind and time filters matched the recorded events. Gap markers survive filtering and represent unobserved time. The two earlier test requests were denied with no execution evidence through either client.

No new requests were submitted or approved. The original exported configuration matched after excluding newly exposed automation-owned sets, capability and schedule fields, and the corrected readability flags. The final export also matched the first export from the same build exactly. Room recovery preview found zero moves. These checks cover exported configuration only. A snapshot cannot roll back arbitrary HomeKit changes.

Before release, use the [manual procedure](END-TO-END.md) for a TestFlight install and upgrade, independent Home app verification, exact physical channel checks, automation firing with Niles closed, and interrupted-write recovery. Inline actions, arbitrary conditions and time windows remain unsupported.
