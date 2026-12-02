#!/usr/bin/env bash
# Builds iView and installs it as /Applications/iView.app (replacing the copy there), then
# launches it. Use this rather than copying build/iView.app by hand, so the copy you run in an
# interview is the one you just built and tested.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="/Applications/iView.app"
pkill -x iView 2>/dev/null || true
"$ROOT/scripts/bundle.sh"
rm -rf "$DEST"
cp -R "$ROOT/build/iView.app" "$DEST"
echo "Installed $DEST ($(/usr/libexec/PlistBuddy -c 'Print :IViewGitCommit' "$DEST/Contents/Info.plist"))"
open "$DEST"
