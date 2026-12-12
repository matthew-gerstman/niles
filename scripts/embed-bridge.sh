#!/bin/bash
# Embeds the macOS-only NilesMenubarBridge bundle into the Catalyst app's
# PlugIns. XcodeGen does not emit an "Embed PlugIns" phase for a macOS bundle
# depended on by a Mac Catalyst target (platform mismatch), so this copies it
# explicitly. The bridge builds into $BUILD_DIR/../Debug (plain macOS products
# live beside the Catalyst products dir); the app depends on the target, so it
# is always built first.
set -euo pipefail

# Locate the built macOS bridge bundle. BUILD_DIR placement varies (it has
# been both the Products root and the per-platform dir), so search under
# Products for the plain-Debug build product.
PRODUCTS_DIR="${BUILD_DIR}"
[ -d "${PRODUCTS_DIR}/Debug" ] || PRODUCTS_DIR="${BUILD_DIR}/.."
SRC=$(find "${PRODUCTS_DIR}/Debug" -maxdepth 1 -name "NilesMenubarBridge.bundle" -type d 2>/dev/null | head -1)
[ -n "${SRC}" ] || SRC=$(find "${PRODUCTS_DIR}" -name "NilesMenubarBridge.bundle" -type d 2>/dev/null | grep -v Debug-maccatalyst | head -1)
DEST_PLUGINS="${TARGET_BUILD_DIR}/${CONTENTS_FOLDER_PATH}/PlugIns"
DEST="${DEST_PLUGINS}/NilesMenubarBridge.bundle"

if [ -z "${SRC}" ] || [ ! -d "${SRC}" ]; then
    echo "error: NilesMenubarBridge.bundle not found under ${PRODUCTS_DIR}" >&2
    exit 1
fi

mkdir -p "${DEST_PLUGINS}"
rm -rf "${DEST}"
ditto "${SRC}" "${DEST}"

# Sanity: the bridge must be a macOS (not macabi) binary.
FILE_OUT=$(file "${DEST}/Contents/MacOS/NilesMenubarBridge")
echo "Embedded NilesMenubarBridge: ${FILE_OUT}"
