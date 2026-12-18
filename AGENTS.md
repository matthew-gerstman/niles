# Niles

## Where to work

- `NilesMenubar` is the only app. It uses Mac Catalyst for signed HomeKit access and accepts framed JSON from native clients on IPv4 loopback while open. No pairing, browser access, live controls, webhook delivery or background automation runner. Apple Home runs saved automations.
- `NilesMenubarBridge` is the AppKit bundle for the status item and review inbox. `MacShared` holds bridge messages and the CLI framing. `NilesCLI` opens its own app on demand. Never retry a submitted command automatically.
- `NilesCore` owns HomeKit, command dispatch, planning and the proposal lifecycle. Keep writes behind human review, including nested batches and undo. Test with `FakeHomeKitService`.
- When commands change, check `LocalCommands`, the planner and the store. Update the [bundled skill](SKILL.md) and exercise the shipped CLI. `scripts/embed-bridge.sh` packages the bridge, CLI and skill.

## Build and verify

Use Xcode and XcodeGen. Edit `project.yml` and regenerate before each build. Keep the generated project and build products out of git. Check local entitlement edits before regenerating.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodegen generate
xcodebuild -project Niles.xcodeproj -scheme NilesMenubar -configuration Debug \
  -destination 'platform=macOS,variant=Mac Catalyst' -derivedDataPath .build/DerivedData \
  -allowProvisioningUpdates build
```

For a signed archive, use a HomeKit-enabled development team and the generic Mac Catalyst destination. With a local Mac destination, Xcode can select native macOS during archiving and fail to import HomeKit.

```sh
xcodegen generate
xcodebuild -project Niles.xcodeproj -scheme NilesMenubar -configuration Release \
  -destination 'generic/platform=macOS,variant=Mac Catalyst' -derivedDataPath .build/DerivedData \
  -allowProvisioningUpdates -archivePath "$PWD/.build/Niles.xcarchive" archive
APP="$PWD/.build/Niles.xcarchive/Products/Applications/Niles.app"
codesign --verify --deep --strict "$APP"
cmp SKILL.md "$APP/Contents/Resources/Skills/niles/SKILL.md"
```

```sh
xcodegen generate
(cd NilesCore && xcodebuild test -scheme NilesCore \
  -destination 'platform=macOS,variant=Mac Catalyst' -derivedDataPath .build/DerivedData)
```

CI runs the package suite on Mac Catalyst. Keep the UIKit target's iOS SDK settings and restrict its supported platforms to macOS.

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

Check launch without a document window, review counts, selection during new arrivals, decline, progress, partial failure and reviewed undo. Quit the fixture when done.

Use disposable data for destructive tests. Real-home writes need explicit scope, a recovery plan and human approval. A configuration export supports room reassignment only. Keep snapshots, household details, credentials, QA logs and mockups out of git.
