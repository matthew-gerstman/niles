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

Pick the address for where you are running:

| You are running on… | Address | Token? |
|---|---|---|
| The Mac where Niles is open | `http://127.0.0.1:8902/mcp` | No |
| Another device, talking to the iPhone | `http://<iphone-ip>:<port>/mcp` | Yes — see "Pairing with the iPhone" |

Most agents use the Mac address. If you are on the Mac, use it.

Start a session with three requests. Copy them exactly.

**1. Initialize.** Save the `Mcp-Session-Id` header from the response.

```bash
curl -s -D - http://127.0.0.1:8902/mcp \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"my-agent","version":"1.0"}}}'
```

**2. Confirm.** Send this once, with the session id.

```bash
curl -s http://127.0.0.1:8902/mcp \
  -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' \
  -H 'Mcp-Session-Id: <SESSION_ID>' \
  -d '{"jsonrpc":"2.0","method":"notifications/initialized"}'
```

**3. Call tools.** Every tool call looks like this. Change `name` and `arguments`.

```bash
curl -s http://127.0.0.1:8902/mcp \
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

Each of these returns a `proposalId`. **Tell the person the `proposalId` and what it will do.**

## Step 4 — Check the result

Call `get_proposal` with the `proposalId`:

```json
{"name": "get_proposal", "arguments": {"proposalId": "<id>"}}
```

The `status` tells you what happened:

| Status | Meaning |
|---|---|
| `staged` | Waiting for the person. Nothing has changed yet. |
| `approved` | Approved, running now. |
| `executed` | Done. The change is in the home. |
| `denied` | The person said no. Nothing changed. |
| `expired` | Nobody answered in 24 hours. Nothing changed. |
| `failed` | It did not work. Read the error and tell the person. |

Only say a change is done when the status is `executed`.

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
| Connection refused on the Mac | Niles is not running, or serving is turned off. Ask the person to open Niles and turn on "Allow agents on this Mac". |
| Connection refused on the iPhone | The Niles app is not open on screen. Ask the person to open it. |
| An error about the session id | Your session ended. Do Step 1 again. |
| HTTP 401 | Wrong or missing token (iPhone only). Pair again. |
| An error when proposing | Read the message, fix your arguments, try once more. |
| `"truncated": true` in a reply | The answer was too big. Ask for one smaller thing with `get_details`. |

## Pairing with the iPhone (only if you are not on the Mac)

The Mac address needs no pairing. Skip this section if you use it.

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
