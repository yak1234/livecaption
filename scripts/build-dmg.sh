#!/usr/bin/env bash
# Build LiveCaption.app (via build-app.sh) and package it into a signed
# LiveCaption-<version>.dmg at the repo root, with an /Applications shortcut.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/LiveCaption.app"

"$ROOT/scripts/build-app.sh"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="$ROOT/LiveCaption-$VERSION.dmg"

STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT
ditto "$APP" "$STAGING/LiveCaption.app"
ln -s /Applications "$STAGING/Applications"

rm -f "$DMG"
hdiutil create -volname "LiveCaption" -srcfolder "$STAGING" -ov -format UDZO "$DMG"

IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')"
if [ -n "$IDENTITY" ]; then
    codesign --force --sign "$IDENTITY" "$DMG"
    codesign --verify --strict "$DMG"
    echo "Built $DMG (signed with: $IDENTITY)"
    # Notarize when a notarytool keychain profile exists
    # (create once: xcrun notarytool store-credentials notary).
    NOTARY_PROFILE="${NOTARY_PROFILE:-notary}"
    if xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
        xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$DMG"
        spctl -a -t open --context context:primary-signature -vv "$DMG"
        echo "Notarized and stapled $DMG"
    else
        echo "Skipped notarization: no notarytool profile '$NOTARY_PROFILE'"
    fi
else
    echo "Built $DMG (unsigned: no Developer ID Application identity found)"
fi
