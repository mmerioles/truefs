#!/bin/bash
#
# build.sh — build truefs.app without Xcode.
#
# Produces ./build/truefs.app, ad-hoc signed and ready to run.
# Xcode is fully supported too (see README.md); this script exists so the
# project can be built and verified from a terminal in one step.
#
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="truefs"
BUILD_DIR="build"
APP_BUNDLE="${BUILD_DIR}/${APP_NAME}.app"
MACOS_DIR="${APP_BUNDLE}/Contents/MacOS"
RESOURCES_DIR="${APP_BUNDLE}/Contents/Resources"
DEPLOYMENT_TARGET="13.0"

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

echo "==> Compiling Swift sources"
swiftc \
    -target "arm64-apple-macosx${DEPLOYMENT_TARGET}" \
    -swift-version 5 \
    -O \
    -whole-module-optimization \
    -module-name "${APP_NAME}" \
    -framework AppKit \
    -framework Carbon \
    -framework ServiceManagement \
    -o "${MACOS_DIR}/${APP_NAME}" \
    truefs/*.swift

echo "==> Compiling injected payload"
# Loaded into *target* apps, not into truefs. See inject/truefs-inject.m.
clang -dynamiclib -fobjc-arc -O2 \
    -target "arm64-apple-macosx${DEPLOYMENT_TARGET}" \
    -framework Cocoa \
    -o "${RESOURCES_DIR}/truefs-inject.dylib" \
    inject/truefs-inject.m
codesign --force --sign - "${RESOURCES_DIR}/truefs-inject.dylib" 2>&1 | sed 's/^/    /'

echo "==> Assembling bundle"
cp truefs/Info.plist "${APP_BUNDLE}/Contents/Info.plist"
printf 'APPL????' > "${APP_BUNDLE}/Contents/PkgInfo"

# TCC binds the Accessibility grant to the code signature. An ad-hoc signature
# changes on every build, so macOS sees each build as a different app: the row
# in System Settings still shows "on" while the running binary is not actually
# authorised. Signing with a stable identity is what makes the permission
# survive rebuilds. Fall back to ad-hoc only if no identity exists.
IDENTITY="${TRUEFS_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
                | grep -m1 -o '"[^"]*"' | tr -d '"' || true)"
fi
if [ -n "$IDENTITY" ]; then
    echo "==> Signing as: ${IDENTITY}"
else
    echo "==> Signing (ad-hoc — permission will need re-granting after each rebuild)"
    IDENTITY="-"
fi

codesign --force --deep --sign "$IDENTITY" \
    --options runtime \
    --identifier "com.truefs.app" \
    "${APP_BUNDLE}" 2>&1 | sed 's/^/    /'

echo
echo "Built ${APP_BUNDLE}"
echo "Run with:  open ${APP_BUNDLE}"
echo "Logs with: log stream --predicate 'subsystem == \"com.truefs.app\"' --level debug"
