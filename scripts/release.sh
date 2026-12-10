#!/usr/bin/env bash
# Publish a LiveCaption release to GitHub with a Sparkle appcast.
#
#   ./scripts/release.sh "Release notes text"
#
# Before running: bump CFBundleShortVersionString and CFBundleVersion in
# app/Info.plist (Sparkle compares CFBundleVersion), commit, and push.
#
# Steps: build + notarize the DMG (build-dmg.sh), sign it for Sparkle with the
# EdDSA key in the login keychain (generate_appcast), then create GitHub release
# v<version> with the DMG and appcast.xml attached. Installed apps read
# releases/latest/download/appcast.xml (SUFeedURL), so the newest release wins.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO="yak1234/livecaption"
NOTES="${1:-}"

if [ -n "$(git -C "$ROOT" status --porcelain)" ]; then
    echo "Working tree is dirty; commit and push before releasing." >&2
    exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/app/Info.plist")"
TAG="v$VERSION"
if gh release view "$TAG" -R "$REPO" >/dev/null 2>&1; then
    echo "Release $TAG already exists; bump the version in app/Info.plist first." >&2
    exit 1
fi

"$ROOT/scripts/build-dmg.sh"
DMG="$ROOT/LiveCaption-$VERSION.dmg"
xcrun stapler validate "$DMG"   # refuse to ship an un-notarized DMG

SPARKLE_BIN="$ROOT/app/.build/artifacts/sparkle/Sparkle/bin"
UPDATES="$(mktemp -d)"
trap 'rm -rf "$UPDATES"' EXIT
cp "$DMG" "$UPDATES/"
"$SPARKLE_BIN/generate_appcast" \
    --download-url-prefix "https://github.com/$REPO/releases/download/$TAG/" \
    "$UPDATES"
# Installed apps reject updates without an EdDSA signature.
grep -q 'sparkle:edSignature=' "$UPDATES/appcast.xml" || {
    echo "appcast.xml has no EdDSA signature; is SUPublicEDKey in Info.plist and the key in the keychain?" >&2
    exit 1
}

gh release create "$TAG" -R "$REPO" --target "$(git -C "$ROOT" rev-parse HEAD)" \
    --title "LiveCaption $VERSION" --notes "$NOTES" \
    "$DMG" "$UPDATES/appcast.xml"
echo "Released $TAG"
