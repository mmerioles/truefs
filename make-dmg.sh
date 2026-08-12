#!/bin/bash
#
# make-dmg.sh — build truefs.app and package it as a drag-to-install .dmg.
#
# Produces ./build/truefs.dmg containing the app plus an /Applications
# shortcut, so installing is "open the disk image, drag the icon across".
#
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="truefs"
VOL_NAME="truefs"
BUILD_DIR="build"
APP_BUNDLE="${BUILD_DIR}/${APP_NAME}.app"
DMG_PATH="${BUILD_DIR}/${APP_NAME}.dmg"

./build.sh

echo "==> Staging disk image contents"
STAGING="$(mktemp -d)"
trap 'rm -rf "${STAGING}"' EXIT

cp -R "${APP_BUNDLE}" "${STAGING}/"
ln -s /Applications "${STAGING}/Applications"

# A .background folder would let us set a custom window image; skipped on
# purpose to keep this dependency-free and reproducible.

echo "==> Creating disk image"
rm -f "${DMG_PATH}"
hdiutil create \
    -volname "${VOL_NAME}" \
    -srcfolder "${STAGING}" \
    -ov \
    -format UDZO \
    -quiet \
    "${DMG_PATH}"

SIZE="$(du -h "${DMG_PATH}" | cut -f1 | tr -d ' ')"

echo
echo "Built ${DMG_PATH} (${SIZE})"
echo
echo "To install:  open ${DMG_PATH}"
echo "             then drag truefs onto the Applications folder."
