#!/usr/bin/env bash
# Runs the unit tests. With only the Command Line Tools installed, the swift-testing macro
# plugin intermittently fails to load when the test target recompiles ("plugin for module
# 'TestingMacros' not found"). Later attempts succeed, so retry on that specific error.
set -uo pipefail
cd "$(dirname "$0")/.."
# Some Command Line Tools versions ship the plugin in a nested directory SwiftPM misses.
plugin="$(xcode-select -p)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
if [[ -f "$plugin" ]]; then
  set -- -Xswiftc -load-plugin-library -Xswiftc "$plugin" "$@"
fi
for attempt in 1 2 3 4; do
  out="$(swift test "$@" 2>&1)"; code=$?
  if [ $code -eq 0 ] || ! grep -q "plugin for module 'TestingMacros' not found" <<<"$out"; then break; fi
  echo "TestingMacros plugin failed to load (attempt $attempt); retrying…"
done
printf '%s\n' "$out" | grep -v "ld: warning: search path"
exit $code
