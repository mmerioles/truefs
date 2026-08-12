#!/bin/bash
#
# truefs-launch.sh — launch an app with the truefs payload injected.
#
#   ./truefs-launch.sh "Obsidian"
#
# The payload must be present from process start, so the app has to be launched
# this way rather than attached to afterwards. If the app is already running it
# is quit first (you will be asked).
#
# Run ./truefs-prepare.sh once per app before using this.
#
set -euo pipefail

cd "$(dirname "$0")"

# Prefer the installed app; fall back to a local build.
DYLIB="/Applications/truefs.app/Contents/Resources/truefs-inject.dylib"
if [ ! -f "$DYLIB" ]; then
    DYLIB="$(pwd)/build/truefs.app/Contents/Resources/truefs-inject.dylib"
fi
[ -f "$DYLIB" ] || { echo "error: payload missing — run ./install.sh first"; exit 1; }

[ $# -ge 1 ] || { echo "usage: $0 <app name or path>"; exit 1; }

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
EXEC_NAME="$(defaults read "$TARGET/Contents/Info" CFBundleExecutable 2>/dev/null || echo "$APP_NAME")"
EXEC_PATH="$TARGET/Contents/MacOS/$EXEC_NAME"
[ -x "$EXEC_PATH" ] || { echo "error: no executable at $EXEC_PATH"; exit 1; }

# Refuse early if the app still has the Hardened Runtime: dyld would silently
# ignore our payload and the user would be left wondering why nothing happened.
if codesign -dv "$TARGET" 2>&1 | grep -q "flags=.*runtime"; then
    echo "error: '$APP_NAME' still has the Hardened Runtime, which blocks injection."
    echo "       Run:  ./truefs-prepare.sh \"$APP_NAME\""
    exit 1
fi

if pgrep -f "$EXEC_PATH" >/dev/null 2>&1; then
    echo "'$APP_NAME' is already running and must be restarted for injection to apply."
    read -r -p "Quit and relaunch it now? [y/N] " reply
    case "$reply" in
        [yY]*) osascript -e "tell application \"$APP_NAME\" to quit" 2>/dev/null || true; sleep 2 ;;
        *) echo "Aborted."; exit 1 ;;
    esac
fi

echo "==> Launching $APP_NAME with truefs payload"
DYLD_INSERT_LIBRARIES="$DYLIB" "$EXEC_PATH" >/dev/null 2>&1 &

sleep 2
echo "Launched. Focus its window and press ⌥⌘F for true fullscreen."
