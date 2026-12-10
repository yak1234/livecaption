#!/usr/bin/env bash
# Build LiveCaption.app at the repo root and sign it with the Developer ID
# certificate in the keychain (ad-hoc if there isn't one).
# MLX compiles Metal shaders, so this needs: xcodebuild -downloadComponent MetalToolchain
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/LiveCaption.app"

cd "$ROOT/app"
# SwiftPM release builds can omit the mounted Metal toolchain unless TOOLCHAINS includes it.
if [ -z "${TOOLCHAINS:-}" ]; then
    METAL_TC="$(xcodebuild -showComponent MetalToolchain 2>/dev/null | awk -F': ' '/^Toolchain Identifier:/ {print $2; exit}')"
    if [ -n "$METAL_TC" ]; then
        export TOOLCHAINS="$METAL_TC com.apple.dt.toolchain.XcodeDefault"
    fi
fi
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/LiveCaption" "$APP/Contents/MacOS/LiveCaption"
cp "$ROOT/app/Info.plist" "$APP/Contents/Info.plist"
cp -R "$BIN_DIR"/*.bundle "$APP/Contents/Resources/"

IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')"
IDENTITY="${IDENTITY:--}"
# Developer ID builds get hardened runtime + a secure timestamp so they can be notarized.
if [ "$IDENTITY" = "-" ]; then
    SIGN_OPTS=(--timestamp=none)
else
    SIGN_OPTS=(--timestamp --options runtime)
fi
for bundle in "$APP"/Contents/Resources/*.bundle; do
    codesign --force --sign "$IDENTITY" "${SIGN_OPTS[@]}" "$bundle"
done
codesign --force --sign "$IDENTITY" "${SIGN_OPTS[@]}" --identifier com.yakub.livecaption \
    --entitlements "$ROOT/app/LiveCaption.entitlements" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP (signed with: $IDENTITY)"
