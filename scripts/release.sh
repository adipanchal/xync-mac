#!/usr/bin/env bash
# Builds a release of Xync (universal: Apple silicon + Intel) that updates itself through Sparkle:
#   build → DMG → Sparkle appcast signed with the EdDSA key.
# Output in build/release/: Xync-<version>.dmg and appcast.xml, both to attach to a GitHub release
# tagged v<version> on adipanchal/xync-mac. The app's SUFeedURL reads the appcast of the latest release.
#
# Signing: with a "Developer ID Application" certificate in the keychain, the app and DMG are signed,
# notarized and stapled (opens without warnings). Without one (for now: no paid Apple account), the
# build is ad-hoc signed and NOT notarized: a downloaded DMG needs System Settings → Privacy & Security
# → "Open Anyway" once. Sparkle updates clear the quarantine flag themselves, so they open normally.
# XYNC_SIGN=adhoc forces the ad-hoc build even when a certificate is present.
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
identity=""
if [[ "${XYNC_SIGN:-}" != "adhoc" ]]; then
  identity=$(security find-identity -v -p codesigning | grep -o '"Developer ID Application: [^"]*"' | head -1 | tr -d '"' || true)
fi
if [[ -n "$identity" ]]; then
  team=$(sed -E 's/.*\(([A-Z0-9]{10})\)$/\1/' <<<"$identity")
  echo "== signing as: $identity (notarized)"
  xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 \
    || die "notarytool profile \"$PROFILE\" missing or not working (xcrun notarytool store-credentials $PROFILE …)"
else
  echo "== no Developer ID certificate: ad-hoc signed, NOT notarized"
fi

if [[ ! -x "$sparkle/generate_appcast" ]]; then
  xcodebuild -project Xync.xcodeproj -scheme Xync -derivedDataPath build/DerivedData -resolvePackageDependencies >/dev/null
fi
"$sparkle/generate_keys" --account "$SPARKLE_ACCOUNT" -p >/dev/null 2>&1 \
  || die "no Sparkle signing key (account \"$SPARKLE_ACCOUNT\") in the keychain; restore it with generate_keys --account $SPARKLE_ACCOUNT -f <backup>"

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
if [[ -n "$identity" ]]; then
  echo "== archiving (Release)"
  if ! xcodebuild -project Xync.xcodeproj -scheme Xync -configuration Release \
      -derivedDataPath build/DerivedData -archivePath "$out/Xync.xcarchive" archive \
      CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$identity" DEVELOPMENT_TEAM="$team" \
      ENABLE_HARDENED_RUNTIME=YES OTHER_CODE_SIGN_FLAGS=--timestamp \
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

  # Every piece of code inside must carry our team and the hardened runtime, or notarization fails.
  codesign --verify --deep --strict "$app"
  while IFS= read -r f; do
    info=$(codesign -dv "$f" 2>&1) || continue
    grep -q "TeamIdentifier=$team" <<<"$info" || die "not signed by $team: $f"
    grep -q "flags=.*runtime" <<<"$info" || die "no hardened runtime: $f"
  done < <(find "$app" -type f -perm -u+x; find "$app" -name "*.framework" -o -name "*.appex" -o -name "*.xpc" -o -name "*.app")

  ditto -c -k --keepParent "$app" "$out/Xync.zip"
  notarize "$out/Xync.zip"
  xcrun stapler staple -q "$app"
  rm "$out/Xync.zip"
  scripts/make-dmg.sh --app "$app"
else
  scripts/make-dmg.sh # Release build, universal, ad-hoc signed
  app=build/DerivedData/Build/Products/Release/Xync.app
fi

version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist")
build=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$app/Contents/Info.plist")
archs=$(lipo -archs "$app/Contents/MacOS/Xync")
[[ "$archs" == *x86_64* && "$archs" == *arm64* ]] || die "not universal: $archs"
echo "== Xync $version ($build), $archs"

dmg="$out/Xync-$version.dmg"
mv "build/Xync-$version.dmg" "$dmg"
if [[ -n "$identity" ]]; then
  codesign --sign "$identity" --timestamp "$dmg"
  notarize "$dmg"
  xcrun stapler staple -q "$dmg"
  spctl --assess --type execute "$app" || die "Gatekeeper rejects the app"
  spctl --assess --type open --context context:primary-signature "$dmg" || die "Gatekeeper rejects the DMG"
fi

# ------------------------------------------------------------------ Sparkle appcast
echo "== appcast"
mkdir -p "$out/updates"
cp "$dmg" "$out/updates/"
if [[ -f "release-notes/$version.html" ]]; then cp "release-notes/$version.html" "$out/updates/Xync-$version.html"; fi
"$sparkle/generate_appcast" --account "$SPARKLE_ACCOUNT" \
  --download-url-prefix "https://github.com/$REPO/releases/download/v$version/" \
  --link "https://github.com/$REPO/releases" \
  -o "$out/appcast.xml" "$out/updates" 2>&1 | grep -v "hdiutil: WARNING" || true
grep -q "sparkle:edSignature" "$out/appcast.xml" || die "appcast has no EdDSA signature"

cat <<EOF

Done: Xync $version ($build)$([[ -n "$identity" ]] && echo ", signed, notarized and stapled" || echo ", ad-hoc signed (not notarized)").
  $dmg
  $out/appcast.xml

Publish: on https://github.com/$REPO/releases/new create tag v$version, attach BOTH files above,
and keep it marked "latest".
Installed copies find the update through the appcast within a day, or at once via "Check for Updates…".
EOF
