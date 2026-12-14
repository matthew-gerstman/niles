[![TestFlight Beta](https://img.shields.io/badge/TestFlight-Join_the_Beta-blue?logo=testflight)](https://testflight.apple.com/join/tJcPZYMv)

# Niles

Niles lets an agent read Apple Home and propose changes. You review each request before anything changes. Apple Home runs saved automations after Niles quits.

## Mac

1. Open the signed Niles app and grant Home access. Click the house in the menu bar.
2. Choose **Copy Agent Prompt** and paste it into an agent with shell access on this Mac. The prompt points to the [bundled skill](SKILL.md).
3. Review requests in the menu bar. Expand a group to inspect individual changes. Approve or decline the exact set. Click a request under **Up Next** to bring it to the top. **Approve All…** lets you inspect and select pending changes. Undos and automation switches have separate reviews.

Mac requests configure Apple Home. Use Home for live device controls and running scenes. Agents can withdraw a pending request with `niles cancel ID`. Any native process on the Mac with the request ID can cancel it. Agents cannot approve requests.

While open, Niles accepts reads and proposals from **any native process on this Mac**. The app listens only on IPv4 loopback and rejects browser-originated requests. Client names are self-reported. No pairing, background service, login item or webhook delivery is required. Quit closes the listener. The bundled command opens its own copy of Niles on demand.

### Recover a change

Open **Recent Activity** and choose **Review Undo** where available. Niles checks for conflicting edits before applying an inverse. A failed batch stops at the first error. For independent moves, review the remaining changes or undo the confirmed moves. If an operation was interrupted, check its current state before requesting anything again.

For a major room reorganization, keep a private local inventory. The first command exports configuration, the second previews differences and the third requests review. Use a new file each time.

```sh
NILES="/Applications/Niles.app/Contents/Helpers/niles"
umask 077
SNAPSHOT="$(mktemp -t niles-inventory)"
"$NILES" backup > "$SNAPSHOT"
"$NILES" restore-rooms < "$SNAPSHOT"
# Only when recovery is wanted
"$NILES" restore-rooms --submit < "$SNAPSHOT"
```

The export contains private household names, IDs, layout and readable rules. Keep it out of source control and shared storage. Room recovery uses matching IDs and names, skips new devices, and refuses missing or renamed targets. It cannot re-pair devices, reconstruct deleted HomeKit objects with their old IDs, or reverse physical effects. Treat removal as irreversible.

See the [Mac build and QA notes](docs/mac/BUILD.md) and [original release plan](docs/mac/README.md). The iPhone beta link above covers iPhone only.

## iPhone

The iPhone app provides MCP on the local network while in the foreground. It has its own queue. Pair each agent with the code shown in Settings and keep its revocable bearer token private. See the [iPhone skill](docs/iphone-skill.md).

## How it works

- **Transport.** A stateful Streamable-HTTP MCP server (official [swift-sdk](https://github.com/modelcontextprotocol/swift-sdk)) served by the app on the local network, advertised over Bonjour as `_niles-mcp._tcp` with TXT records `mcp=/mcp` and `pairing=v1`. Serving is foreground-only; the display stays awake while the server runs.
- **Auth.** One 256-bit bearer token per paired agent, stored in the iOS Keychain and compared in constant time. Tokens never expire; revoking one in Settings immediately closes its bound gateway sessions.
- **Reads** answer in-band from the live home graph — no approval, no gating.
- **Writes** stage proposals: validated at staging against the same view the executor uses, rendered as a review card (diff, affected objects by name, severity), approved or denied in Niles, then executed forward-only with read-back evidence. Denied and expired proposals apply nothing; proposals expire after 24 hours.
- **Device-immediate** operations (`execute_scene`, `write_characteristic`) change physical state the moment a human approves — the review card says so, with current value → target value.
- **Safety rules.** Triggers are created disabled; arming one is its own approval. Destructive operations preview every reference that will dangle. Errors name the object and the reason, never a bare code.

## Building

Install Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen). Generate the project before each build. See [AGENTS.md](AGENTS.md) for device provisioning and simulator verification.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodegen generate
open Niles.xcodeproj
```

## License

Niles is source-available under the [PolyForm Noncommercial License 1.0.0](LICENSE). You may freely fork, modify, use, and redistribute it for any noncommercial purpose — including distributing it free of charge through the App Store. You may not sell it. See [LICENSE](LICENSE) for the full terms.
