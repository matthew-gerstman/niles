---
name: niles
description: Connect to and use Niles, an iPhone app that runs a Model Context Protocol (MCP) server for an Apple Home on the local network. Covers service discovery, one-time device-flow pairing, MCP session setup, the search-first read model, and the staged-write approval model. Use when an agent needs to read or change HomeKit configuration — scenes, rooms, zones, service groups, triggers, accessories, or characteristic values — through Niles.
---

# Niles — control an Apple Home over MCP

Niles lets you read an Apple Home and **propose** changes to it.

- **Reading** happens right away.
- **Changing** never happens right away. Every change becomes a *proposal*. A person approves or denies it in the Niles app. If nobody answers in 24 hours, nothing happens.
- You cannot approve your own proposals. Do not try.

## Step 1 — Connect

Find the iPhone and pair using the instructions below. Set `MCP_URL` to the discovered HTTP address ending in `/mcp`, and `TOKEN` to the issued token. Include authorization on every request.

**1. Initialize.** Save the `Mcp-Session-Id` header from the response.

```bash
curl -s -D - "$MCP_URL" -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"my-agent","version":"1.0"}}}'
```

**2. Confirm.** Send this once, with the session id.

```bash
curl -s "$MCP_URL" -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -H 'Mcp-Session-Id: <SESSION_ID>' \
  -d '{"jsonrpc":"2.0","method":"notifications/initialized"}'
```

**3. Call tools.** Every tool call looks like this. Change `name` and `arguments`.

```bash
curl -s "$MCP_URL" -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -H 'Mcp-Session-Id: <SESSION_ID>' \
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"search","arguments":{"query":"kitchen"}}}'
```

Responses may start with `event: message` and `data: {...}`. The JSON you want is after `data:`.

## Step 2 — Find things

Never make up an id. Always get ids from these two tools.

| Tool | Use it to | Example arguments |
|---|---|---|
| `search` | Find something by name | `{"query": "lamp"}` |
| `get_details` | See the whole home (no arguments) or one thing in full | `{}` or `{"kind": "scene", "id": "<id>"}` |

`kind` is one of: `home`, `room`, `zone`, `scene`, `group`, `trigger`, `accessory`.

If `search` returns more than one match, **ask the person which one they mean.** Do not pick the first one.

## Step 3 — Propose a change

| Tool | What it proposes |
|---|---|
| `create` | A new room, zone, scene, group, or automation |
| `update` | Change the contents of a scene, group, zone, or automation |
| `rename` | A new name |
| `delete` | Removing something (only when the person asked for it) |
| `execute_scene` | Run a scene |
| `write_characteristic` | Set one device value (turn a light on, set brightness) |
| `set_trigger_state` | Turn an automation on or off |
| `stage_batch` | Several changes as one proposal (up to 20) |
| `undo` | Reverse an approved change |

Ignore any tool whose description says **DEPRECATED**.

Use the returned `id` as `proposalId`. Tell the person the ID and what the request would do.

## Step 4 — Check the result

Call `get_proposal` with the `proposalId`:

```json
{"name": "get_proposal", "arguments": {"proposalId": "<id>"}}
```

Read the returned `state` and `evidence` together.

| Status | Meaning |
|---|---|
| `staged` | Waiting for the person. Nothing has changed yet. |
| `approved` | Approved, running now. |
| `executed` | Check the evidence before reporting success. |
| `denied` | The person said no. Nothing changed. |
| `expired` | Nobody answered in 24 hours. Nothing changed. |
| `failed` | It did not work. Read the error and tell the person. |

Only report success for an executed request with verified evidence. Close the session with an authenticated HTTP DELETE to the MCP URL using the session header.

## Rules you must follow

1. **`update` replaces the whole list.** If a scene has 3 actions and you send 1, the other 2 are deleted. To add one thing: read the object with `get_details`, then send everything it already has **plus** the new thing.
2. **Automations start turned off.** `create` makes them off. Turning one on is a separate `set_trigger_state` proposal. Only turn it on if the person asked.
3. **Warn before physical changes.** `execute_scene` and `write_characteristic` change real devices the moment the person approves. Say so: "Approving this turns the lamp off."
4. **Stop if a trigger is unreadable.** If `get_details` on a trigger shows `"readable": false`, editing it will erase the parts Niles cannot read. Tell the person and do not change it unless they say yes.
5. **Do not propose the same change twice.** Check `get_proposal` instead.
6. **Delete only when asked.**

## When something goes wrong

| What you see | What to do |
|---|---|
| Connection refused on the iPhone | The Niles app is not open on screen. Ask the person to open it. |
| An error about the session id | Your session ended. Do Step 1 again. |
| HTTP 401 | Wrong or missing token (iPhone only). Pair again. |
| An error when proposing | Read the message, fix your arguments, try once more. |
| `"truncated": true` in a reply | The answer was too big. Ask for one smaller thing with `get_details`. |

## Pairing with the iPhone


1. Ask the person to open Niles → Settings and read you the 6-digit code.
2. Send it:

   ```bash
   curl -s http://<iphone-ip>:<port>/pairing \
     -H 'Content-Type: application/json' \
     -d '{"code": "123456", "name": "my-agent"}'
   ```

3. Save the token from the reply as a secret. Never print it.
4. Add `-H 'Authorization: Bearer <TOKEN>'` to every request.

To find the iPhone's address and port, run `dns-sd -B _niles-mcp._tcp` to get its name, then `dns-sd -L "<name>" _niles-mcp._tcp` to get the host and port. The port can change, so look it up every time. The iPhone only answers while Niles is open on its screen.
