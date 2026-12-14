# Niles for Mac

Niles is a signed Mac Catalyst menu bar app. The host owns HomeKit and the approval store. An AppKit bundle presents the menu. A sandboxed native command communicates with the host on this Mac. The command and the [skill](../../SKILL.md) ship inside the app.

For release acceptance, follow the [hands-on end-to-end guide](END-TO-END.md) and copy the [manual run sheet](manual-run.csv) for each build.

## Menu bar

The [interactive mockup](menu-preview.html) uses sample data. The popover opens on the oldest pending request. Click any item under **Up Next** to move it to the top. **Approve** applies the current request and shows progress until Apple Home responds.

With multiple eligible requests, **Approve All** opens a checklist. Expand a row to inspect its changes, deselect any rows to skip, then confirm the count. Requests submitted during review stay pending. **Review Undos…** keeps reversals separate. Review automation activation changes individually.

Local agents can withdraw a pending request with `niles cancel ID` or `cancel_proposal`. Any local client with the request ID has this permission. Cancellation leaves the home unchanged. The Mac app supports configuration, including saved scene actions and automations. Use Apple Home for immediate device controls and scene playback.

The gear opens **Settings**. Turn on **Notify me about new requests** to receive alerts. Use **Copy Agent Prompt** in the inbox or **Copy** under **Agent Setup** in Settings. **Back** returns to the inbox.

Open a row under **Recent Activity** for details. **Undo…** and **Review 29 Changes** both prepare a new request for approval. The number reflects the failed step and the skipped steps. **Check Again** reads the current state when Apple Home has yet to confirm a change.

## Build

Use macOS with Xcode, XcodeGen and a development profile that permits HomeKit for the Catalyst host. Regenerate before building. Change Debug to Release for a local optimized build.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodegen generate
xcodebuild -project Niles.xcodeproj -scheme NilesMenubar \
  -configuration Debug -destination 'platform=macOS,variant=Mac Catalyst' \
  -derivedDataPath .build/DerivedData -allowProvisioningUpdates build
```

## Exercise without accessing a real home

Use only a Debug build. The release command ignores the fixture variable. Check the status in the **same shell** as every exercise and stop unless the command returns `fixture=true`. The sample home uses an in-memory store with 40 devices. Quit the sample app when finished. It never attaches an HMHomeManager.

```sh
APP="$PWD/.build/DerivedData/Build/Products/Debug-maccatalyst/Niles.app"
NILES="$APP/Contents/Helpers/niles"
open -n "$APP" --args --fixture
export NILES_FIXTURE=1
"$NILES" status | python3 -c 'import json,sys; assert json.load(sys.stdin)["fixture"] is True' || exit 1
"$NILES" search "Desk Lamp"
"$NILES" preview rename '{"entityId":"office","newName":"Reading Room"}'
"$NILES" propose rename '{"entityId":"office","newName":"Reading Room"}'
```

The proposal must stay staged until a person makes a decision in the sample inbox. Verify a single count increment, copy prompt, disclosure rows, decline, activity, expiry, optional notification and Quit. Start again without fixture arguments only for intentional live QA. Never use a real home for destructive coverage.

### Check the native popover

1. Open the gear from an empty inbox. Check that the Settings title, Back button and switch are visible. Toggle the switch and return to the inbox. In fixture mode the switch stays local to the sample session.
2. With a sample rename staged, check the old and new names and the two inline buttons. Submit another sample request and verify the first card stays in place.
3. Approve a sample rename manually. Look for the queue symbol and spinner, followed by an activity row. Open that row, choose **Undo…**, and check the reverse rename before approving it.
4. Expand a 40-device move. Scroll to the final device, check that the action buttons remain visible, and collapse the list. Check both system appearances.
5. Reopen the menu after visiting Settings. It should open to the inbox with no blank document window.

## Verify the package

Choose an available simulator using `xcrun simctl list devices available`. The SwiftPM suite runs against fake homes. No app test host is required.

```sh
xcodegen generate
(cd NilesCore && xcodebuild test -scheme NilesCore \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -derivedDataPath .build/DerivedData)
```

[Gateway contract coverage](../../NilesCore/Tests/NilesCoreTests/GatewayContractTests.swift) checks the registry against its cases and exercises the MCP sessions. [Mac review coverage](../../NilesCore/Tests/NilesCoreTests/MacReviewTests.swift) checks isolation, targeting, approval, native automation edits, interrupted execution, partial failure and recovery across relaunches. Run the phone app simulator builds in both configurations as described in [AGENTS.md](../../AGENTS.md).

## Archive for TestFlight

```sh
xcodegen generate
xcodebuild -project Niles.xcodeproj -scheme NilesMenubar \
  -configuration Release -destination 'platform=macOS,variant=Mac Catalyst' \
  -derivedDataPath .build/DerivedData -allowProvisioningUpdates \
  -archivePath "$PWD/.build/Niles-Mac.xcarchive" archive
APP="$PWD/.build/Niles-Mac.xcarchive/Products/Applications/Niles.app"
codesign --verify --deep --strict "$APP"
cmp SKILL.md "$APP/Contents/Resources/Skills/niles/SKILL.md"
```

Verify the archive includes both architectures, the AppKit bundle and the CLI. Check HomeKit and inbound networking on the host, outbound networking on the helper and sandboxing on both. Distribution signing, App Store Connect validation, TestFlight installation and Mac App Store acceptance are separate steps. Use a disposable test home for write QA. In particular, verify the saved schedule, action links and activation on a real home hub after Quit. Check the installed helper can reopen the exact app and that the status item never presents a blank document window.

## Verification record

On December 13, 2026, 225 tests in 24 NilesCore suites passed on the iOS simulator. Debug and Release iOS simulator builds also passed. The [gateway inventory](gateway-audit.csv) separates the original findings from current coverage and records which 20 tools are available on Mac. Legacy phone wrappers are absent from the Mac listing.

A signed Catalyst release archive was verified on this development Mac. The app, bridge and helper contained both arm64 and x86_64 binaries. On this Mac, opening from the CLI and reopening the app left the native scene window offscreen. The [build 4 live recheck](live-build-4.md) used only reads and previews. Both test requests from build 3 were denied. No HomeKit writes were approved or executed during either acceptance run.

Build 5 was installed locally from the signed Catalyst archive. The CLI and an independent MCP connection reported the same 23 tools. Home access was ready, review was required and configuration-only mode was active. The saved configuration export matched the pre-upgrade snapshot. No visible app window appeared during startup. The live check used reads, previews and an unknown cancellation ID. Successful cancellation was tested in the sample home. The native menu was exercised with sample requests, including a 31-item checklist and selections changed during review. The [subsequent live run](live-build-5.md) exercised bulk approval. TestFlight installation remains unverified.

Build 6 removed device aliases, corrected room membership across multiple zones and restricted the Mac event catalog to observations it collects. See the [HomeKit capability audit](HOMEKIT-SCOPE.md). The signed build was checked against the existing home through the bundled CLI and a separate MCP client. Debug and Release iOS simulator builds passed.

## Implementation status

- **Verified on a signed Mac build.** Cold launch from the command, loopback binding, denial of browser requests, the menu-only lifecycle, a local configuration export, room comparison and read-only home and event queries. Independent agents exercised the packaged skill and MCP against the simulated home.
- **Verified on simulated homes.** Generic reads and staged tools, single-channel targeting within a multi-switch device, a 40-move request, stopping at 12, restoring 11 or proposing the remaining 29, and preventing replay after interruption. There is no general HomeKit rollback. See [recovery limits](../../README.md#recover-a-change).
- **Remaining work.** The [HomeClaw audit](homeclaw.csv) records baseline and current coverage separately. Outstanding areas include persistent home visibility preferences, advanced predicates and native threshold ranges, calendar and time-window rules, editing automation-owned action sets, and migrations involving multiple replacements. The app refuses unsupported edits it cannot represent. Webhook delivery and continuous automation execution by Niles are out of scope.
