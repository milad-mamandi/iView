#!/usr/bin/env bash
# Builds iView and installs it as /Applications/iView.app (replacing the copy there), then
# launches it. Use this rather than copying build/iView.app by hand, so the copy you run in an
# interview is the one you just built and tested.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="/Applications/iView.app"

gui_pids() {
  local pids pid args out=""
  pids=$(pgrep -x iView 2>/dev/null || true)
  for pid in $pids; do
    args=$(ps -o args= -p "$pid" 2>/dev/null || true)
    case "$args" in
      *--mcp*|*--replay*|*--eval*|*--costs*|*--import-transcript*|*--extract*|*--audio-check*) ;;
      *) out="$out $pid" ;;
    esac
  done
  echo "${out# }"
}
if [ -n "$(gui_pids)" ]; then
  osascript -e 'tell application id "com.local.iview" to quit' 2>/dev/null || true
fi
for _ in 1 2 3 4 5; do
  [ -z "$(gui_pids)" ] && break
  sleep 0.1
done
remaining="$(gui_pids)"
if [ -n "$remaining" ]; then
  kill $remaining 2>/dev/null || true
  for _ in 1 2 3 4 5; do
    [ -z "$(gui_pids)" ] && break
    sleep 0.1
  done
fi

"$ROOT/scripts/bundle.sh"

STAGE="/Applications/.iView.app.new.$$"
BACKUP="/Applications/.iView.app.old.$$"
cleanup_install() {
  if [ ! -e "$DEST" ] && [ -e "$BACKUP" ]; then
    mv "$BACKUP" "$DEST" 2>/dev/null || true
  fi
  rm -rf "$STAGE"
}
trap cleanup_install EXIT INT TERM
rm -rf "$STAGE" "$BACKUP"
ditto "$ROOT/build/iView.app" "$STAGE"
if [ -e "$DEST" ]; then
  mv "$DEST" "$BACKUP"
fi
if mv "$STAGE" "$DEST"; then
  rm -rf "$BACKUP"
else
  [ -e "$BACKUP" ] && mv "$BACKUP" "$DEST" || true
  rm -rf "$STAGE"
  exit 1
fi
echo "Installed $DEST ($(/usr/libexec/PlistBuddy -c 'Print :IViewGitCommit' "$DEST/Contents/Info.plist"))"
open "$DEST"
