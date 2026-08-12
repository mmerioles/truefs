#!/bin/bash
#
# fetch-frida.sh — download the frida-inject binary truefs ships with.
#
# Kept out of git because it is ~55 MB. build.sh calls this automatically if
# vendor/frida-inject is missing.
#
set -euo pipefail

cd "$(dirname "$0")"

VERSION="17.17.0"
ARCH="$(uname -m)"
case "$ARCH" in
    arm64) ASSET="frida-inject-${VERSION}-macos-arm64.xz" ;;
    x86_64) ASSET="frida-inject-${VERSION}-macos-x86_64.xz" ;;
    *) echo "error: unsupported architecture $ARCH"; exit 1 ;;
esac

URL="https://github.com/frida/frida/releases/download/${VERSION}/${ASSET}"

mkdir -p vendor
echo "==> Downloading ${ASSET}"
curl -fsSL -o /tmp/frida-inject.xz "$URL"

# macOS has no xz(1), but Python's lzma is always present.
echo "==> Extracting"
python3 -c "
import lzma, shutil
with lzma.open('/tmp/frida-inject.xz') as src, open('vendor/frida-inject','wb') as dst:
    shutil.copyfileobj(src, dst)
"
rm -f /tmp/frida-inject.xz
chmod +x vendor/frida-inject
codesign --force --sign - vendor/frida-inject >/dev/null 2>&1

echo "Ready: vendor/frida-inject ($(du -h vendor/frida-inject | cut -f1))"
