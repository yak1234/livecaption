#!/usr/bin/env bash
# Build a deterministic, ad-hoc-signed LiveCaption package from an explicit profile.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROFILE="${1:-nemotron-only}"
case "$PROFILE" in
  nemotron-only|multi-asr) ;;
  *) echo "Unknown package profile: $PROFILE" >&2; exit 2 ;;
esac

BUILD_ROOT="$ROOT/dist/$PROFILE"
APP="$BUILD_ROOT/LiveCaption.app"
RUNTIME="$APP/Contents/Resources/livecaption"
STAGE="$BUILD_ROOT/dmg-root"
METADATA="$BUILD_ROOT/metadata"
DMG="$BUILD_ROOT/LiveCaption-$PROFILE.dmg"
REPORT="$BUILD_ROOT/package-report.json"
BUNDLE_ID="${BUNDLE_ID:-com.yakub.livecaption}"

rm -rf "$BUILD_ROOT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$RUNTIME" "$STAGE" "$METADATA"

uv run "$ROOT/scripts/package-profile.py" prepare --profile "$PROFILE" --output "$METADATA"

PYTHON_SOURCE="$ROOT/experiments/mlx/.venv/bin/python"
if [ ! -x "$PYTHON_SOURCE" ]; then
  echo "Missing declared MLX Python runtime: $PYTHON_SOURCE" >&2
  exit 1
fi
PYTHON_HOME="$($PYTHON_SOURCE -c 'import pathlib,sys; print(pathlib.Path(sys.executable).resolve().parents[1])')"
if [ ! -x "$PYTHON_HOME/bin/python3.12" ]; then
  echo "Missing embeddable Python 3.12 runtime: $PYTHON_HOME/bin/python3.12" >&2
  exit 1
fi

echo "Building Swift release for $PROFILE..."
(cd "$ROOT/app" && swift build --configuration release)
cp "$ROOT/app/.build/release/LiveCaption" "$APP/Contents/MacOS/LiveCaption"
cp "$ROOT/app/Info.plist" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString 0.1.0" "$APP/Contents/Info.plist" || true
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion 1" "$APP/Contents/Info.plist" || true

cp "$ROOT/sidecar.py" "$RUNTIME/"
cp -R "$ROOT/asr" "$RUNTIME/asr"
cp "$ROOT/langmap.py" "$ROOT/segmenter.py" "$ROOT/aligner.py" "$ROOT/translate_sidecar.py" "$RUNTIME/"
mkdir -p "$RUNTIME/config" "$RUNTIME/models/manifests" "$RUNTIME/notices"
cp "$METADATA/asr-backends.json" "$RUNTIME/config/asr-backends.json"
cp "$ROOT/LICENSE" "$RUNTIME/LICENSE"
cp "$ROOT/notices/PACKAGE-README.txt" "$APP/Contents/Resources/README.txt"

echo "Copying embedded Python and declared MLX packages..."
rsync -a --delete "$PYTHON_HOME/" "$RUNTIME/python/"
SITE_PKGS="lib/python3.12/site-packages"
mkdir -p "$RUNTIME/experiments/mlx/.venv/$SITE_PKGS"
rsync -a --delete \
  --exclude '__pycache__' --exclude '*.pyc' \
  --exclude '_virtualenv.pth' --exclude '_virtualenv.py' \
  "$ROOT/experiments/mlx/.venv/$SITE_PKGS/" \
  "$RUNTIME/experiments/mlx/.venv/$SITE_PKGS/"

while IFS=$'\t' read -r asset_id local_path manifest_path; do
  echo "Copying declared model asset $asset_id..."
  mkdir -p "$RUNTIME/$(dirname "$local_path")"
  rsync -a --delete --exclude '.cache' "$ROOT/$local_path/" "$RUNTIME/$local_path/"
  cp "$ROOT/$manifest_path" "$RUNTIME/models/manifests/$asset_id.json"
done < <(python3 -c 'import json,sys; p=json.load(open(sys.argv[1])); [print(a["id"],a["localPath"],a["manifest"],sep="\t") for a in p["assets"]]' "$METADATA/package-plan.json")

while IFS= read -r notice; do
  cp "$ROOT/$notice" "$RUNTIME/notices/$(basename "$notice")"
done < <(python3 -c 'import json,sys; p=json.load(open(sys.argv[1])); [print(n) for a in p["assets"] for n in a["notices"]]' "$METADATA/package-plan.json")

find "$APP" -type d -name '__pycache__' -prune -exec rm -rf {} +
find "$APP" -type f -name '*.pyc' -delete

if command -v codesign >/dev/null 2>&1; then
  echo "Applying ad-hoc signature (no Apple Developer account required)..."
  codesign --force --deep --sign - "$APP"
fi

uv run "$ROOT/scripts/package-profile.py" report \
  --profile "$PROFILE" --app "$APP" --output "$REPORT"

cp -R "$APP" "$STAGE/LiveCaption.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "LiveCaption" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
echo "Created $DMG"
echo "Package report: $REPORT"
