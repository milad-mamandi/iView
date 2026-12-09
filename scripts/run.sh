#!/usr/bin/env bash
# Rebuilds the app bundle and relaunches it.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
osascript -e 'tell application id "com.local.iview" to quit' 2>/dev/null || true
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
for _ in 1 2 3 4 5; do
  [ -z "$(gui_pids)" ] && break
  sleep 0.1
done
remaining="$(gui_pids)"
[ -n "$remaining" ] && kill $remaining 2>/dev/null || true
"$ROOT/scripts/bundle.sh"
open "$ROOT/build/iView.app"
