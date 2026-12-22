#!/bin/bash
# Makes "Photo Triage.dmg": signed with your Developer ID, notarised by Apple, so it opens on any Mac without warnings.
# One-time setup (needs an app-specific password from appleid.apple.com):
#   xcrun notarytool store-credentials photo-triage --apple-id <your Apple ID> --team-id 6NZK9M4389
set -euo pipefail
cd "$(dirname "$0")"
OUT=build/release; rm -rf "$OUT"; mkdir -p "$OUT"
xcodebuild -project PhotoTriage.xcodeproj -scheme PhotoTriage -configuration Release -derivedDataPath build/dd-release -destination "generic/platform=macOS" ONLY_ACTIVE_ARCH=NO build | grep -E "error:|BUILD" || true
APP="build/dd-release/Build/Products/Release/Photo Triage.app"
codesign --verify --strict "$APP"
# 1) Get Apple's approval for the app itself and attach it, so the app carries it after being dragged to Applications
ditto -c -k --keepParent "$APP" "$OUT/app.zip"
xcrun notarytool submit "$OUT/app.zip" --keychain-profile photo-triage --wait
xcrun stapler staple "$APP"; rm "$OUT/app.zip"
# 2) Wrap it in a disk image and get that approved too
mkdir -p "$OUT/dmg"; ditto "$APP" "$OUT/dmg/Photo Triage.app"; ln -s /Applications "$OUT/dmg/Applications"
hdiutil create -volname "Photo Triage" -srcfolder "$OUT/dmg" -ov -format UDZO "$OUT/Photo Triage.dmg" >/dev/null
codesign --sign "Developer ID Application: Nicholas Adams (6NZK9M4389)" --timestamp "$OUT/Photo Triage.dmg"
xcrun notarytool submit "$OUT/Photo Triage.dmg" --keychain-profile photo-triage --wait
xcrun stapler staple "$OUT/Photo Triage.dmg"
echo "Ready: $PWD/$OUT/Photo Triage.dmg"
