#!/bin/zsh
# Makes the download: Scripts/release.sh 1.0
# Signs with Developer ID, has Apple check it, and leaves dist/GT-Savers-1.0.zip.
# Publishes nothing. It prints the command for that at the end.
#
# Apple's check needs a sign-in saved once in the keychain:
#   xcrun notarytool store-credentials gtsavers --apple-id <email> --team-id JPZWWTCYJ8
# NOTARY_PROFILE=<name> uses a sign-in saved under another name.
set -euo pipefail
cd "${0:A:h}/.."
profile=${NOTARY_PROFILE:-gtsavers}
version=${1:?usage: Scripts/release.sh <version>}
[[ $version =~ '^[0-9]+(\.[0-9]+)+$' ]] || { echo "a version looks like 1.0"; exit 1; }
out=build/release app="build/release/Build/Products/Release/GT Savers.app" zip="dist/GT-Savers-$version.zip"

rm -rf "$out" # always from scratch
xcodegen -q
xcodebuild -project GTSavers.xcodeproj -scheme GTSavers -configuration Release \
  -derivedDataPath $out -destination 'platform=macOS,arch=arm64' -quiet \
  MARKETING_VERSION=$version CURRENT_PROJECT_VERSION=$(git rev-list --count HEAD) \
  CODE_SIGN_IDENTITY="Developer ID Application" OTHER_CODE_SIGN_FLAGS=--timestamp \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO SWIFT_ACTIVE_COMPILATION_CONDITIONS=SHIP build
codesign --verify --deep --strict "$app"

mkdir -p dist
rm -f "$zip"
ditto -c -k --keepParent "$app" "$zip"
if xcrun notarytool history --keychain-profile "$profile" >/dev/null 2>&1; then
  xcrun notarytool submit "$zip" --keychain-profile "$profile" --wait
  xcrun stapler staple "$app"
  rm "$zip"
  ditto -c -k --keepParent "$app" "$zip" # again, with Apple's ticket inside
  spctl --assess --type execute -v "$app"
else
  echo "NOT CHECKED BY APPLE: no saved sign-in, so other Macs will refuse to open this."
fi
# Xcode registers what it builds, in place of the installed copy. Put that one back.
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
for x in "$app"/Contents/PlugIns/*.appex; do pluginkit -r "$x" || true; done
$lsregister -u "$app" || true
installed="/Applications/GT Savers.app"
if [[ -d $installed ]]; then
  $lsregister -f "$installed"
  for x in "$installed"/Contents/PlugIns/*.appex; do pluginkit -a "$x"; done
fi
ls -lh "$zip"
echo "To publish: gh release create v$version '$zip' --title 'GT Savers $version' --generate-notes"
