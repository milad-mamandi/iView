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
if [ "$COMMIT" != "unknown" ]; then
  git -C "$ROOT" diff --quiet HEAD 2>/dev/null || COMMIT="$COMMIT-dirty"
fi
/usr/libexec/PlistBuddy -c "Add :IViewGitCommit string $COMMIT" "$APP/Contents/Info.plist"
if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/"
fi

IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
if grep -Fq "\"$IDENTITY\"" <<<"$IDENTITIES"; then
  echo "Signing with \"$IDENTITY\""
  codesign --force --options runtime --entitlements "$ROOT/Resources/iView.entitlements" \
    --sign "$IDENTITY" "$APP"
else
  cat >&2 <<'MSG'
WARNING: signing ad-hoc. macOS ties Microphone and System Audio Recording permission to
this exact build: after every rebuild iView must be allowed again, and until it is the
system audio tap records SILENCE (the interviewer is never heard). Run once:
    scripts/make-signing-cert.sh
then rebuild, so permissions survive rebuilds.
MSG
  codesign --force --entitlements "$ROOT/Resources/iView.entitlements" --sign - "$APP"
fi

echo "Built $APP"
