#!/bin/bash
# Builds Lantern.app for release and packages it as a DMG.
#
#   Scripts/release.sh 0.2.0            # unsigned DMG (anyone can run this)
#   SIGN=1 Scripts/release.sh 0.2.0     # Developer ID signed, notarized, stapled
#
# Signing needs a "Developer ID Application" certificate in the keychain and notary
# credentials, either a keychain profile (local) or an App Store Connect API key (CI):
#   NOTARY_PROFILE=lantern-notary                       # xcrun notarytool store-credentials …
#   NOTARY_KEY_PATH=… NOTARY_KEY_ID=… NOTARY_ISSUER=…    # CI
set -euo pipefail

VERSION="${1:?usage: Scripts/release.sh <version>}"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
TEAM_ID="${TEAM_ID:-N7AGGR3TBG}"
SIGN="${SIGN:-0}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/release"
ARCHIVE="$OUT/Lantern.xcarchive"
DMG="$OUT/Lantern-$VERSION.dmg"

step() { printf '\n\033[1;33m▸ %s\033[0m\n' "$*"; }

rm -rf "$OUT" && mkdir -p "$OUT"

# The SDK reports this version to the Mac app; a tag that disagrees with it would ship the wrong one.
SDK_VERSION="$(sed -nE 's/.*static let sdkVersion = "([^"]+)".*/\1/p' "$ROOT/Sources/LanternKit/Transport/LanternService.swift")"
if [[ "$SDK_VERSION" != "$VERSION" ]]; then
  echo "Releasing $VERSION, but LanternService.sdkVersion is '$SDK_VERSION'. Update it first." >&2
  exit 1
fi

step "Generating the Xcode project"
(cd "$ROOT/Apps" && xcodegen generate --quiet)

step "Archiving Lantern $VERSION ($BUILD_NUMBER)"
SIGNING_ARGS=(CODE_SIGNING_ALLOWED=NO)
if [[ "$SIGN" == 1 ]]; then
  SIGNING_ARGS=(DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" OTHER_CODE_SIGN_FLAGS=--timestamp)
fi
xcodebuild archive \
  -project "$ROOT/Apps/Lantern.xcodeproj" -scheme LanternMac -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  "${SIGNING_ARGS[@]}" > "$OUT/archive.log" 2>&1 || { tail -30 "$OUT/archive.log"; exit 1; }
[[ -d "$ARCHIVE/Products/Applications/Lantern.app" ]] || { echo "Archive failed"; exit 1; }

APP="$OUT/Lantern.app"
if [[ "$SIGN" == 1 ]]; then
  step "Exporting with Developer ID"
  cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Developer ID Application</string>
</dict></plist>
PLIST
  xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$OUT/export" -exportOptionsPlist "$OUT/ExportOptions.plist" >/dev/null
  mv "$OUT/export/Lantern.app" "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP"
else
  cp -R "$ARCHIVE/Products/Applications/Lantern.app" "$APP"
fi

step "Packaging $DMG"
STAGING="$OUT/dmg"
mkdir -p "$STAGING"
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
hdiutil create -volname "Lantern $VERSION" -srcfolder "$STAGING" -ov -format UDZO -quiet "$DMG"

if [[ "$SIGN" == 1 ]]; then
  step "Signing the DMG"
  codesign --sign "Developer ID Application" --timestamp "$DMG"

  step "Notarizing (usually a few minutes)"
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  else
    xcrun notarytool submit "$DMG" --key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER" --wait
  fi
  xcrun stapler staple "$DMG"

  step "Gatekeeper check"
  spctl --assess --type open --context context:primary-signature --verbose "$DMG"
fi

SHA=$(shasum -a 256 "$DMG" | cut -d' ' -f1)
echo "$SHA" > "$DMG.sha256"
step "Done"
echo "  $DMG"
echo "  sha256 $SHA"
