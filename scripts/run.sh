#!/usr/bin/env bash
# Rebuilds the app bundle and relaunches it.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
pkill -x iView 2>/dev/null || true
"$ROOT/scripts/bundle.sh"
open "$ROOT/build/iView.app"
