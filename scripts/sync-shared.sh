#!/usr/bin/env bash
# Copies the master protocol/ and tools/ from this repo into ../xync-android.
# Run after every protocol change, then commit both repos.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
other="$here/../xync-android"
[ -d "$other/.git" ] || { echo "no xync-android checkout at $other"; exit 1; }
for d in protocol tools; do
  rsync -a --delete --exclude .venv --exclude __pycache__ --exclude '*.pyc' "$here/$d/" "$other/$d/"
done
echo "synced protocol/ and tools/ into xync-android"
(cd "$other" && git status --short protocol tools)
