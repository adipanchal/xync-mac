#!/usr/bin/env bash
# Builds the official Xync (Release, universal: Apple silicon + Intel, with the trial and license: XYNC_OFFICIAL) and packs it into build/Xync-<version>.dmg: a drag-to-Applications window on
# the setup wizard's galaxy. `--no-build` packs the Release app that's already built; `--app PATH`
# packs that app instead (scripts/release.sh: the Developer ID-signed, notarized one).
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
out=build/dmg
mkdir -p "$out"

app=build/DerivedData/Build/Products/Release/Xync.app
if [[ "${1:-}" == "--app" ]]; then
  app="${2:?--app needs a path}"
elif [[ "${1:-}" != "--no-build" ]]; then
  echo "== building Xync (Release)"
  if ! xcodebuild -project Xync.xcodeproj -scheme Xync -derivedDataPath build/DerivedData -configuration Release \
      -destination 'generic/platform=macOS' build SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) XYNC_OFFICIAL' >"$out/build.log" 2>&1; then
    grep -E "error:" "$out/build.log" | head -20; echo "build FAILED (full log: $out/build.log)"; exit 1
  fi
fi
codesign --verify --deep --strict "$app"
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist")

echo "== background"
swift scripts/dmg/background.swift "$out"
tiffutil -cathidpicheck "$out/background.png" "$out/background@2x.png" -out "$out/background.tiff" 2>/dev/null

echo "== dmg"
venv=build/dmg-venv
if [[ ! -x "$venv/bin/dmgbuild" ]]; then
  python3 -m venv "$venv"
  "$venv/bin/pip" install -q dmgbuild
fi
dmg="build/Xync-$version.dmg"
rm -f "$dmg"
"$venv/bin/dmgbuild" -s scripts/dmg/settings.py -D app="$app" -D background="$out/background.tiff" "Xync" "$dmg"
hdiutil verify "$dmg" >/dev/null
echo "built $dmg ($(du -h "$dmg" | cut -f1))"
