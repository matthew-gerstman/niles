#!/bin/bash
# Catalyst and native macOS products have separate build directories.
set -euo pipefail
native="${BUILD_DIR}/${CONFIGURATION}"
contents="${TARGET_BUILD_DIR}/${CONTENTS_FOLDER_PATH}"
bridge=NilesMenubarBridge.bundle
test -f "$native/$bridge/Contents/MacOS/NilesMenubarBridge"
test -x "$native/niles"
mkdir -p "$contents/PlugIns" "$contents/Helpers" "$contents/Resources/Skills/niles"
ditto "$native/$bridge" "$contents/PlugIns/$bridge"
ditto "$native/niles" "$contents/Helpers/niles"
ditto "$SRCROOT/SKILL.md" "$contents/Resources/Skills/niles/SKILL.md"
