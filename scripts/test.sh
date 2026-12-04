#!/usr/bin/env bash
# Mac repo tests: shared-copy check, protocol + Python reference, Mac unit/interop tests (XCTest).
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

echo "== shared protocol/ and tools/"
scripts/check-shared.sh

echo "== protocol + Python reference"
tools/run_tests.sh

echo "== Mac unit tests (fixtures, vectors, Swift <-> Python interop)"
log="$(mktemp)"
if xcodebuild -project Xync.xcodeproj -scheme Xync -derivedDataPath build/DerivedData test >"$log" 2>&1; then
  grep -E "Executed [0-9]+ tests" "$log" | tail -1
else
  grep -E "error:|failed" "$log" | head -20; echo "Mac tests FAILED (full log: $log)"; exit 1
fi
echo "MAC TESTS PASSED"
