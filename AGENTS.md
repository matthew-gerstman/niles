# Niles

## Where to work

- `NilesCore` owns HomeKit, the MCP registries, transport and proposal lifecycle. Keep HomeKit writes behind human review. Test shared behavior with `FakeHomeKitService`.
- `NilesMenubar` is the signed Catalyst host. It owns HomeKit and serves configuration requests on loopback while open. No pairing, live controls, webhook delivery or background automation runner. Apple Home runs saved automations.
- `NilesMenubarBridge` is the native AppKit bundle for the status item and inbox. `MacShared` holds the bridge messages and endpoint constants. `NilesCLI` opens its own app on demand. `scripts/embed-bridge.sh` packages the bridge, CLI and [Mac skill](SKILL.md).
- `Niles` is the iOS app. Its foreground LAN server uses a one-time pairing code and revocable bearer tokens. It has its own review queue and [iPhone skill](skills/niles-ios/SKILL.md).
- When tools change, check both catalogs in `NilesServerFactory`, update the affected skills and exercise the shipped commands. Enforce platform restrictions in the planner and store as well as tool discovery, including nested batches.

## Build and verify

Use Xcode and XcodeGen. Edit `project.yml` and regenerate before each build. Keep the generated project and build products out of git. Check local entitlement edits before regenerating.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodegen generate
xcodebuild -project Niles.xcodeproj -scheme NilesMenubar -configuration Debug \
  -destination 'platform=macOS,variant=Mac Catalyst' -derivedDataPath .build/DerivedData \
  -allowProvisioningUpdates build
```

For a signed Mac archive use `Release` and replace `build` with `-archivePath "$PWD/.build/Niles.xcarchive" archive`. Verify the archived app with `codesign --verify --deep --strict` and compare its `Contents/Resources/Skills/niles/SKILL.md` against the source. Use a HomeKit-enabled development team.

```sh
for config in Debug Release; do
  xcodegen generate && xcodebuild -project Niles.xcodeproj -scheme Niles -configuration "$config" \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/DerivedData \
    CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO build || exit 1
done
xcodegen generate
(cd NilesCore && xcodebuild test -scheme NilesCore \
  -destination 'platform=iOS Simulator,name=iPhone 16' -derivedDataPath .build/DerivedData)
```

CI runs the package suite. Choose an installed simulator with `xcrun simctl list devices available`. App targets use manual QA. For device builds use `generic/platform=iOS` and automatic signing. Select the unlocked phone by UDID from `xcrun devicectl list devices` because display names can repeat.

## Safe QA

Start Mac write checks in the Debug sample home. Release ignores fixture flags. Run the following in one shell and stop unless the fixture check passes.

```sh
APP="$PWD/.build/DerivedData/Build/Products/Debug-maccatalyst/Niles.app"
NILES="$APP/Contents/Helpers/niles"
open -n -g "$APP" --args --fixture
export NILES_FIXTURE=1
for attempt in 1 2 3 4 5; do
  "$NILES" status >/dev/null 2>&1 && break
  sleep 1
done
"$NILES" status | python3 -c 'import json,sys; assert json.load(sys.stdin)["fixture"] is True' || exit 1
"$NILES" preview rename '{"entityId":"office","newName":"Reading Room"}'
```

Check launch without a document window, review counts, selection during new arrivals, decline, progress, partial failure and reviewed undo. Quit the fixture when done. On iOS check pairing, revocation and foreground serving.

Use disposable data for destructive tests. Real-home writes need explicit scope, a recovery plan and human approval. A configuration export supports room reassignment only. Keep snapshots, household details, credentials, QA logs and mockups out of git.
