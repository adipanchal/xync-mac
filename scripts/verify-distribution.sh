#!/usr/bin/env bash
# Check the exported archive and the app as mounted from the final DMG.
set -euo pipefail
app="$1"
team="$2"
die() { echo "error: $*" >&2; exit 1; }
codesign --verify --deep --strict --all-architectures "$app"
for bundle in "$app" "$app/Contents/PlugIns/XyncShare.appex"; do
  for arch in arm64 x86_64; do
    info=$(codesign -dvv --arch "$arch" "$bundle" 2>&1) || die "Missing $arch signature on $bundle"
    grep -Fxq "TeamIdentifier=$team" <<<"$info" || die "Unexpected team on $bundle ($arch)"
    grep -q '^Authority=Developer ID Application:' <<<"$info" || die "Expected Developer ID on $bundle ($arch)"
    grep -q 'flags=.*runtime' <<<"$info" || die "Missing hardened runtime on $bundle ($arch)"
    entitlements=$(codesign -d --arch "$arch" --entitlements - --xml "$bundle" 2>/dev/null)
    plutil -lint - <<<"$entitlements" >/dev/null || die "Cannot check entitlements for $bundle ($arch)"
    if grep -q 'com.apple.security.get-task-allow' <<<"$entitlements"; then
      die "Debug entitlement present on $bundle ($arch)"
    fi
  done
done
while IFS= read -r -d '' file; do
  file -b "$file" | grep -q 'Mach-O' || continue
  for arch in $(lipo -archs "$file"); do
    info=$(codesign -dv --arch "$arch" "$file" 2>&1)
    grep -Fxq "TeamIdentifier=$team" <<<"$info" || die "Unexpected team on $file ($arch)"
    grep -q "flags=.*runtime" <<<"$info" || die "Missing hardened runtime on $file ($arch)"
  done
done < <(find "$app" -type f -print0)
