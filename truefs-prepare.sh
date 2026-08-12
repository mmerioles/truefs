#!/bin/bash
#
# truefs-prepare.sh — enable TRUE fullscreen (content level with the notch)
#                        for one application.
#
#   ./truefs-prepare.sh "Obsidian"
#   ./truefs-prepare.sh "/Applications/Visual Studio Code.app"
#
# WHAT THIS DOES, AND WHY IT IS NEEDED
# -----------------------------------
# macOS gives no process any way to put ANOTHER app's window into the notch
# strip. AppKit clamps titled windows to the safe area inside the owning
# process, and WindowServer enforces the same rule server-side. Accessibility
# writes and native fullscreen are both clamped. The only way past it is to run
# code inside the target app, which is what truefs-inject.dylib does.
#
# To load that dylib, the app must permit it. Apps ship with the Hardened
# Runtime, which blocks DYLD_INSERT_LIBRARIES. So this script re-signs the app
# WITHOUT the Hardened Runtime, using your own signing identity.
#
# WHAT THAT COSTS YOU — read before running
#   * The app's original signature is replaced. Its Apple-issued signature and
#     any team-restricted entitlements (iCloud, App Groups, DRM, keychain
#     access shared with the vendor) may stop working.
#   * Sandboxed and App Store apps frequently break entirely.
#   * An app update replaces the bundle and reverts everything; re-run this.
#   * System apps (Safari, Finder, TextEdit, Mail) CANNOT be prepared. They
#     live on a sealed system volume / in Cryptexes and cannot be re-signed.
#     Those keep the Accessibility fallback: full width, full height under the
#     Dock, but clamped below the notch.
#   * A backup is made to ~/.truefs/backups so you can always undo:
#       ./truefs-prepare.sh --restore "Obsidian"
#
# This is inherently invasive. It is the same trade-off the Frida approach
# makes; it just avoids needing Frida, Python or a disabled SIP.
#
set -euo pipefail

cd "$(dirname "$0")"

# Prefer the installed app; fall back to a local build.
DYLIB_SRC="/Applications/truefs.app/Contents/Resources/truefs-inject.dylib"
[ -f "$DYLIB_SRC" ] || DYLIB_SRC="build/truefs.app/Contents/Resources/truefs-inject.dylib"
BACKUP_DIR="${HOME}/.truefs/backups"
IDENTITY="${TRUEFS_IDENTITY:--}"   # default: ad-hoc

usage() {
    echo "usage: $0 [--restore] <app name or path>"
    echo "       TRUEFS_IDENTITY=\"Apple Development: you@example.com (TEAMID)\" $0 <app>"
    exit 1
}

RESTORE=0
if [ "${1:-}" = "--restore" ]; then RESTORE=1; shift; fi
[ $# -ge 1 ] || usage

TARGET="$1"
if [ ! -d "$TARGET" ]; then
    if [ -d "/Applications/${TARGET}.app" ]; then
        TARGET="/Applications/${TARGET}.app"
    else
        FOUND="$(mdfind "kMDItemKind == 'Application' && kMDItemDisplayName == '${TARGET}*'" 2>/dev/null | head -1 || true)"
        [ -n "$FOUND" ] && TARGET="$FOUND"
    fi
fi
[ -d "$TARGET" ] || { echo "error: could not find application '$1'"; exit 1; }

APP_NAME="$(basename "$TARGET" .app)"

case "$TARGET" in
    /System/*|/System/Volumes/Preboot/Cryptexes/*)
        echo "error: '$APP_NAME' is a system app on a sealed volume and cannot be prepared."
        echo "       It will keep the Accessibility fallback instead."
        exit 1
        ;;
esac

# ---------------------------------------------------------------- restore ---
if [ "$RESTORE" = "1" ]; then
    BACKUP="${BACKUP_DIR}/${APP_NAME}.app"
    [ -d "$BACKUP" ] || { echo "error: no backup at $BACKUP"; exit 1; }
    echo "==> Restoring original $APP_NAME"
    rm -rf "$TARGET"
    ditto "$BACKUP" "$TARGET"
    echo "Restored. Relaunch the app normally."
    exit 0
fi

[ -f "$DYLIB_SRC" ] || { echo "error: $DYLIB_SRC missing — run ./build.sh first"; exit 1; }

echo "==> Preparing: $TARGET"

# ----------------------------------------------------------------- backup ---
mkdir -p "$BACKUP_DIR"
if [ ! -d "${BACKUP_DIR}/${APP_NAME}.app" ]; then
    echo "==> Backing up to ${BACKUP_DIR}/${APP_NAME}.app"
    ditto "$TARGET" "${BACKUP_DIR}/${APP_NAME}.app"
else
    echo "==> Backup already exists (keeping the original one)"
fi

# --------------------------------------------------------------- re-sign ---
# Preserve existing entitlements where we can, but drop the Hardened Runtime
# so DYLD_INSERT_LIBRARIES is honoured.
ENT_FILE="$(mktemp -t truefs-ent).xml"
if codesign -d --entitlements - --xml "$TARGET" > "$ENT_FILE" 2>/dev/null && [ -s "$ENT_FILE" ]; then
    echo "==> Re-signing with existing entitlements, without Hardened Runtime"
    codesign --force --sign "$IDENTITY" --entitlements "$ENT_FILE" "$TARGET" 2>&1 | sed 's/^/    /'
else
    echo "==> Re-signing (no prior entitlements), without Hardened Runtime"
    codesign --force --sign "$IDENTITY" "$TARGET" 2>&1 | sed 's/^/    /'
fi
rm -f "$ENT_FILE"

echo
echo "Prepared $APP_NAME."
echo "Launch it with injection enabled:"
echo
echo "    ./truefs-launch.sh \"$APP_NAME\""
echo
echo "Then press ⌥⌘F. To undo:  ./truefs-prepare.sh --restore \"$APP_NAME\""
