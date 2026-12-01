#!/usr/bin/env bash
# Builds build/iView.app from the Swift package.
#
# Signing: macOS keys privacy permissions (Microphone, System Audio, Screen Recording)
# to the app's code signature. Ad-hoc signatures change on every build, so macOS
# asks again after each rebuild. To keep permissions across rebuilds, run
# scripts/make-signing-cert.sh once and this script will pick up that identity.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${CONFIG:-release}"
APP="$ROOT/build/iView.app"
IDENTITY="${IVIEW_SIGN_IDENTITY:-iView Local Signing}"

cd "$ROOT"
swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/iView"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/iView"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
# Stamp the commit so every session trace records exactly which build produced it.
COMMIT="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)"
git -C "$ROOT" diff --quiet HEAD 2>/dev/null || COMMIT="$COMMIT-dirty"
/usr/libexec/PlistBuddy -c "Add :IViewGitCommit string $COMMIT" "$APP/Contents/Info.plist"
[ -f "$ROOT/Resources/AppIcon.icns" ] && cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "\"$IDENTITY\""; then
  echo "Signing with \"$IDENTITY\""
  codesign --force --options runtime --entitlements "$ROOT/Resources/iView.entitlements" \
    --sign "$IDENTITY" "$APP"
else
  echo "Signing ad-hoc (permissions will be re-requested after each rebuild;"
  echo "run scripts/make-signing-cert.sh once to avoid that)"
  codesign --force --entitlements "$ROOT/Resources/iView.entitlements" --sign - "$APP"
fi

echo "Built $APP"
