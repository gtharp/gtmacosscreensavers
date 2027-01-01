#!/bin/zsh
# Makes the download: Scripts/release.sh 1.0
# Signs with Developer ID, has Apple check it, and leaves dist/GT-Savers-1.0.zip.
# Publishes nothing. It prints the command for that at the end.
#
# Apple's check needs a sign-in saved once in the keychain:
#   xcrun notarytool store-credentials gtsavers --apple-id <email> --team-id JPZWWTCYJ8
set -euo pipefail
cd "${0:A:h}/.."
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
# Xcode registers what it builds. Only the copy in Applications should be.
for x in "$app"/Contents/PlugIns/*.appex; do pluginkit -r "$x" || true; done
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$app" || true
codesign --verify --deep --strict "$app"

mkdir -p dist
rm -f "$zip"
ditto -c -k --keepParent "$app" "$zip"
if xcrun notarytool history --keychain-profile gtsavers >/dev/null 2>&1; then
  xcrun notarytool submit "$zip" --keychain-profile gtsavers --wait
  xcrun stapler staple "$app"
  rm "$zip"
  ditto -c -k --keepParent "$app" "$zip" # again, with Apple's ticket inside
  spctl --assess --type execute -v "$app"
else
  echo "NOT CHECKED BY APPLE: no saved sign-in, so other Macs will refuse to open this."
fi
ls -lh "$zip"
echo "To publish: gh release create v$version '$zip' --title 'GT Savers $version' --generate-notes"
