#!/bin/bash
#
# uninstall.sh — remove truefs completely.
#
#   ./uninstall.sh
#
set -euo pipefail

cd "$(dirname "$0")"

BUNDLE_ID="com.truefs.app"
BACKUP_DIR="${HOME}/.truefs/backups"

echo "==> Quitting truefs"
pkill -f "truefs.app/Contents/MacOS/truefs" 2>/dev/null || true
sleep 1

# Order matters: tccutil resolves the bundle identifier by looking the app up
# on disk. Clearing after deletion fails and leaves an orphaned row in
# System Settings that shows "on" but authorises nothing.
echo "==> Clearing its Accessibility permission"
tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 || true

echo "==> Removing /Applications/truefs.app"
rm -rf "/Applications/truefs.app"

# Apps that were prepared were re-signed. Offer to put the originals back,
# otherwise they stay modified after truefs is gone.
if [ -d "$BACKUP_DIR" ] && [ -n "$(ls -A "$BACKUP_DIR" 2>/dev/null)" ]; then
    echo
    echo "These apps were prepared by truefs and are still re-signed:"
    ls -1 "$BACKUP_DIR" | sed 's/\.app$//' | sed 's/^/    /'
    echo
    read -r -p "Restore them to their original signatures? [Y/n] " reply
    case "$reply" in
        [nN]*)
            echo "Left as-is. Backups remain in ${BACKUP_DIR}."
            ;;
        *)
            for backup in "$BACKUP_DIR"/*.app; do
                name="$(basename "$backup")"
                target="/Applications/${name}"
                if [ -d "$target" ]; then
                    echo "    restoring ${name}"
                    rm -rf "$target"
                    ditto "$backup" "$target"
                fi
            done
            rm -rf "${HOME}/.truefs"
            echo "Restored."
            ;;
    esac
fi

echo
echo "truefs removed."
