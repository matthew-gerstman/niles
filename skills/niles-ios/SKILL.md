---
name: niles-ios
description: Connect to the Niles iPhone app over local network MCP. Use for iPhone pairing, Apple Home reads, and HomeKit requests reviewed on the phone.
---

# Niles for iPhone

Keep Niles in the foreground on the iPhone with **Serving** on. Use the endpoint from **Home → Pairing → Copy Prompt** or **Home → Endpoint**. The phone and agent must share a trusted local network. The Mac app has a separate inbox and CLI.

## Connect

Reuse the token for this phone and agent. If the address changed, resolve the intended phone with Bonjour using `dns-sd -B _niles-mcp._tcp` and `dns-sd -L "INSTANCE" _niles-mcp._tcp`. Confirm the device if several appear. The MCP URL ends in `/mcp`.

For first pairing, use the current six-digit code from **Pairing**. Keep leading zeros. POST JSON `{"code":"SIX_DIGITS","name":"AGENT_NAME"}` to `/pairing` on the same host and port, replacing `/mcp`. Store the returned `access_token` as a secret for that agent. Never log the response, code or token. If the code expired, request a fresh one. Never guess.

Use a Streamable HTTP MCP client with `Authorization: Bearer TOKEN` on every MCP request. For a raw client, send POSTs to `/mcp` with `Content-Type: application/json` and `Accept: application/json, text/event-stream`.

1. Initialize and save the response header `Mcp-Session-Id`. Send that header on all subsequent requests.

   ```json
   {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"my-agent","version":"1.0"}}}
   ```

2. Send each of these as a separate request. The notification can return an empty response.

   ```jsonl
   {"jsonrpc":"2.0","method":"notifications/initialized","params":{}}
   {"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}
   {"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"search","arguments":{"query":"kitchen"}}}
   ```

3. Match replies by ID. For SSE, join each event's `data:` lines, skip empty events and parse the JSON. Check RPC `error` and `result.isError` even on HTTP 200. Prefer `result.structuredContent`, otherwise inspect `result.content` for text. Use a fresh ID for each call.
4. Close with HTTP DELETE to `/mcp` using the authorization and session headers. If a session ends, initialize again. On HTTP 401, check the token and confirm permission before pairing again.

## Read and propose

- Follow the live `tools/list` schemas. Prefer current tools over deprecated wrappers. Use `get_details` with `{}` for an overview, `search` to resolve names and `get_details` with `{"kind":"scene","id":"SCENE_ID"}` to inspect a target. Other kinds include home, room, zone, group, trigger and accessory. Clarify ambiguous matches. Never guess IDs.
- Repeat paged reads with the same arguments plus `cursor` from `nextCursor` until absent. Use `get_device_map` to distinguish service IDs from accessory IDs. Identify the exact channel before targeting it. Keep household details private.
- To propose a rename, call `rename` with `{"entityId":"ROOM_ID","newName":"Office"}` using the resolved ID. Use `create` or `update` for configuration. Read the full object first. Preserve existing list entries unless removal was requested. Stop if any rule or action is unreadable. Delete only on explicit request.
- New automations start disabled. Use a separate `set_trigger_state` proposal to enable one when requested. For a timer schedule change preserve its enabled state.
- For a requested `execute_scene` or `write_characteristic`, explain the physical effect before review. Approval can change real devices immediately.
- `stage_batch` takes an `operations` array of 1–100 independent `{"tool":"…","arguments":{}}` entries. Validate against existing IDs. Keep trigger state changes and migrations separate. Failure can leave earlier steps applied.

## Check the outcome

Give the person the returned `id` and a short description to review in the iPhone queue. Only the user approves. Call `get_proposal` with `{"proposalId":"RETURNED_ID"}`. Never resubmit after a timeout. If the ID was lost, check the queue with the user.

- `staged` awaits review and `approved` is in progress. `denied` and `expired` apply nothing.
- For `executed`, check each evidence entry. Report only verified effects. Poll the same ID again for `write_unconfirmed`. For `failed`, report applied, failed and skipped steps separately.
- For a requested undo, call `create` with `{"kind":"undo","proposalId":"EXECUTED_ID"}` if a reversal is available. It requires a new approval.
