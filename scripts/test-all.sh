#!/usr/bin/env bash
# Both apps: this repo's tests, then ../xync-android's (if it's checked out next to this one).
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/test.sh
if [ -x ../xync-android/scripts/test.sh ]; then
  ../xync-android/scripts/test.sh
else
  echo "xync-android not found next to this repo; Android tests skipped"
fi
echo "ALL TESTS PASSED"
