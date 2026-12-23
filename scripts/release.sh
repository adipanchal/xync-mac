#!/usr/bin/env bash
# Builds a release of Xync (universal: Apple silicon + Intel) that updates itself through Sparkle:
#   build → DMG → Sparkle appcast signed with the EdDSA key.
# Output in build/release/: Xync-<version>.dmg and appcast.xml, both to attach to a GitHub release
# tagged v<version> on adipanchal/xync-mac. The app's SUFeedURL reads the appcast of the latest release.
#
# Public releases require Developer ID, an explicit team and successful notarization.
# Use make-dmg.sh for local development only.
#
# Before each release: raise CFBundleShortVersionString AND CFBundleVersion (Sparkle compares
# CFBundleVersion) for Xync and XyncShare in project.yml, then run xcodegen.
# Optional release notes: release-notes/<version>.html is shown in Sparkle's update window.
#
# One-time setup (README → "Releasing"):
#   - the Sparkle signing key in the keychain (account "xync"), backed up
#   - for notarized builds: the certificate and
#     xcrun notarytool store-credentials xync-notary --apple-id <id> --team-id <team> --password <app-specific password>
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

REPO=adipanchal/xync-mac
PROFILE="${XYNC_NOTARY_PROFILE:-xync-notary}"
SPARKLE_ACCOUNT=xync
out=build/release
sparkle=build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin

die() { echo "error: $*" >&2; exit 1; }

# ------------------------------------------------------------------ preflight
team="${XYNC_TEAM_ID:-}"
[[ "$team" =~ ^[A-Z0-9]{10}$ ]] || die "Set XYNC_TEAM_ID to the expected ten-character Apple team ID."
identity=$(security find-identity -v -p codesigning | grep -F "($team)" | grep -o '"Developer ID Application: [^"]*"' | head -1 | tr -d '"' || true)
[[ -n "$identity" ]] || die "No Developer ID Application identity for $team. Use scripts/make-dmg.sh for local builds."
xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 \
  || die "notarytool profile $PROFILE missing or unavailable"

if [[ ! -x "$sparkle/generate_appcast" ]]; then
  xcodebuild -project Xync.xcodeproj -scheme Xync -derivedDataPath build/DerivedData -resolvePackageDependencies >/dev/null
fi
"$sparkle/generate_keys" --account "$SPARKLE_ACCOUNT" -p >/dev/null 2>&1 \
  || die "no Sparkle signing key (account \"$SPARKLE_ACCOUNT\") in the keychain; restore it with generate_keys --account $SPARKLE_ACCOUNT -f <backup>"

# Also prepares the Python environment used to verify the update below.
scripts/test.sh
rm -rf "$out"; mkdir -p "$out"

notarize() { # file
  local json id status
  echo "== notarizing $(basename "$1") (usually a few minutes)"
  json=$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --output-format json)
  id=$(plutil -extract id raw - <<<"$json" 2>/dev/null || true)
  status=$(plutil -extract status raw - <<<"$json" 2>/dev/null || true)
  if [[ "$status" != "Accepted" ]]; then
    [[ -n "$id" ]] && xcrun notarytool log "$id" --keychain-profile "$PROFILE" "$out/notary-$id.json" >/dev/null 2>&1 || true
    die "notarization of $(basename "$1"): ${status:-failed} (details: $out/notary-$id.json)"
  fi
}

# ------------------------------------------------------------------ build the app + DMG
echo "== archiving (Release)"
if ! xcodebuild -project Xync.xcodeproj -scheme Xync -configuration Release \
    -destination 'generic/platform=macOS' \
    -derivedDataPath build/DerivedData -archivePath "$out/Xync.xcarchive" archive \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" DEVELOPMENT_TEAM="$team" \
    ENABLE_HARDENED_RUNTIME=YES CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO OTHER_CODE_SIGN_FLAGS=--timestamp \
    SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) XYNC_OFFICIAL' >"$out/archive.log" 2>&1; then
  grep -E "error:" "$out/archive.log" | head -20; die "archive failed (log: $out/archive.log)"
fi
cat >"$out/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
<key>method</key><string>developer-id</string>
<key>teamID</key><string>$team</string>
<key>signingStyle</key><string>manual</string>
<key>signingCertificate</key><string>Developer ID Application</string>
</dict>
</plist>
EOF
echo "== exporting (Developer ID)"
if ! xcodebuild -exportArchive -archivePath "$out/Xync.xcarchive" -exportOptionsPlist "$out/ExportOptions.plist" \
    -exportPath "$out/export" >"$out/export.log" 2>&1; then
  tail -20 "$out/export.log"; die "export failed (log: $out/export.log)"
fi
app="$out/export/Xync.app"

scripts/verify-distribution.sh "$app" "$team"
ditto -c -k --keepParent "$app" "$out/Xync.zip"
notarize "$out/Xync.zip"
xcrun stapler staple -q "$app"
rm "$out/Xync.zip"
scripts/make-dmg.sh --app "$app"

version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist")
build=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$app/Contents/Info.plist")
archs=$(lipo -archs "$app/Contents/MacOS/Xync")
[[ "$archs" == *x86_64* && "$archs" == *arm64* ]] || die "not universal: $archs"
echo "== Xync $version ($build), $archs"

dmg="$out/Xync-$version.dmg"
mv "build/Xync-$version.dmg" "$dmg"
codesign --sign "$identity" --timestamp "$dmg"
notarize "$dmg"
xcrun stapler staple -q "$dmg"
xcrun stapler validate "$dmg"
mount=$(mktemp -d)
trap 'hdiutil detach "$mount" >/dev/null || true; rmdir "$mount" || true' EXIT
hdiutil attach "$dmg" -mountpoint "$mount" -readonly -nobrowse >/dev/null
scripts/verify-distribution.sh "$mount/Xync.app" "$team"
xcrun stapler validate "$mount/Xync.app"
hdiutil detach "$mount" >/dev/null
rmdir "$mount"
trap - EXIT
spctl --assess --type execute "$app" || die "Gatekeeper rejects the app"
spctl --assess --type open --context context:primary-signature "$dmg" || die "Gatekeeper rejects the DMG"

# ------------------------------------------------------------------ Sparkle appcast
echo "== appcast"
mkdir -p "$out/updates"
cp "$dmg" "$out/updates/"
if [[ -f "release-notes/$version.html" ]]; then cp "release-notes/$version.html" "$out/updates/Xync-$version.html"; fi
"$sparkle/generate_appcast" --account "$SPARKLE_ACCOUNT" \
  --download-url-prefix "https://github.com/$REPO/releases/download/v$version/" \
  --link "https://github.com/$REPO/releases" \
  -o "$out/appcast.xml" "$out/updates"
tools/.venv/bin/python scripts/verify-appcast.py "$app/Contents/Info.plist" "$out/appcast.xml" "$dmg" "$REPO"

cat <<EOF

Done: Xync $version ($build), signed, notarized and stapled.
  $dmg
  $out/appcast.xml

Publish: on https://github.com/$REPO/releases/new create tag v$version, attach BOTH files above,
and keep it marked "latest".
Installed copies find the update through the appcast within a day, or at once via "Check for Updates…".
EOF
