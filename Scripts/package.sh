#!/bin/bash
# Local developer archive and IPA. This script never uploads to App Store Connect.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build Builds
stage=$(mktemp -d "$PWD/.build/package.XXXXXXXX")
archive="$stage/iPadCanvas.xcarchive"
xcodebuild -project iPadCanvas.xcodeproj -scheme iPadCanvas -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$PWD/.build/archive" \
  -archivePath "$archive" -allowProvisioningUpdates archive
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist Config/ExportOptions.plist \
  -exportPath "$stage/export" -allowProvisioningUpdates
ipa="$stage/export/iPadCanvas.ipa"
ditto -x -k "$ipa" "$stage/unpacked"
app="$stage/unpacked/Payload/iPadCanvas.app"
codesign --verify --deep --strict --verbose=2 "$app"
for asset in index.html board.js board.css; do
  cmp "iPadCanvas/BoardWeb/$asset" "$app/BoardWeb/$asset"
done
version=$(plutil -extract CFBundleShortVersionString raw -o - "$app/Info.plist")
bundle=$(plutil -extract CFBundleIdentifier raw -o - "$app/Info.plist")
expiry=$(security cms -D -i "$app/embedded.mobileprovision" | plutil -extract ExpirationDate raw -o - -)
product="Builds/iPadCanvas-$version-dev.ipa"
cp "$ipa" "$product"
printf 'IPA %s\nArchive %s\nProfile expiry %s\n' "$product" "$archive" "$expiry"
if [[ $# -eq 1 && -n "$1" ]]; then
  xcrun devicectl device install app --device "$1" "$app" --timeout 90
  xcrun devicectl device process launch --device "$1" "$bundle" --timeout 45
  sleep 5
  xcrun devicectl device info processes --device "$1" --timeout 20 | grep -F 'iPadCanvas.app/iPadCanvas'
fi
