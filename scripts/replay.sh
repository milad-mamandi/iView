#!/usr/bin/env bash
# Re-runs recorded interview moments with the current code and prompts, and reports what changed.
#   scripts/replay.sh last                      # detection on every interviewer turn of the last session
#   scripts/replay.sh last --flagged --stage all  # only labeled moments; also regenerate + judge answers
#   scripts/replay.sh <session-id> --model main=anthropic:claude-opus-5-5 --stage answer --flagged
# Builds the app first. Uses your real data folder and API keys unless IVIEW_DATA_DIR / IVIEW_FAKE_LLM=1 are set.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/iView.app/Contents/MacOS/iView"
if [ "${SKIP_BUILD:-0}" != "1" ]; then "$ROOT/scripts/bundle.sh" >/dev/null; fi
exec "$APP" --replay "$@"
