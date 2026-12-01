#!/usr/bin/env bash
# Runs the saved test cases (made from your flags and ratings) against the current code and prompts.
#   scripts/eval.sh --from-flags        # first turn new labels into cases, then run everything
#   scripts/eval.sh --kind detection    # cheap: detection cases only
# Exit code 3 means some cases fail. Builds the app first (SKIP_BUILD=1 to skip).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/iView.app/Contents/MacOS/iView"
if [ "${SKIP_BUILD:-0}" != "1" ]; then "$ROOT/scripts/bundle.sh" >/dev/null; fi
exec "$APP" --eval "$@"
