#!/usr/bin/env bash
# Turns interviews transcribed elsewhere (word-timed JSON with speakers) into detection test cases.
#   scripts/import-transcripts.sh transcripts/            # every .json in the folder
#   scripts/import-transcripts.sh transcripts/ --dry-run  # only print what each file gives
#   scripts/eval.sh --suite transcript --kind detection --yes   # then run them
# Makes no model calls. Builds the app first (SKIP_BUILD=1 to skip).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/iView.app/Contents/MacOS/iView"
if [ "${SKIP_BUILD:-0}" != "1" ]; then "$ROOT/scripts/bundle.sh" >/dev/null; fi
exec "$APP" --import-transcript "$@"
