#!/bin/bash
#
# install.sh — build, install and launch truefs.
#
#   ./install.sh
#
set -euo pipefail

cd "$(dirname "$0")"

APP="truefs.app"
DEST="/Applications/${APP}"
BUNDLE_ID="com.truefs.app"

echo "==> Building"
./build.sh >/dev/null

# Stop any running copy so the bundle can be replaced cleanly.
pkill -f "${APP}/Contents/MacOS/truefs" 2>/dev/null || true
sleep 1

echo "==> Installing to ${DEST}"
rm -rf "$DEST"
cp -R "build/${APP}" "$DEST"

# Clear any stale grant left by an earlier build. This MUST happen while the
# app exists on disk: tccutil resolves a bundle identifier by looking the app
# up, and fails with "No such bundle identifier" if it was already deleted —
# which is what leaves an orphaned row in Settings that reads "on" but
# authorises nothing. Then give TCC a moment to settle before launching.
tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 || true
sleep 1

echo "==> Launching"
open "$DEST"

echo
echo "truefs is installed and running in the menu bar."
echo "System Settings has been opened for you — switch truefs on."
echo "The setup window closes itself as soon as you do."
echo
echo "Then press ⌥⌘F on any window."
