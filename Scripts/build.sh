#!/bin/zsh
# Builds into ./build. Pass --adhoc to sign with no Apple account at all.
set -euo pipefail
cd "${0:A:h}/.."
xcodegen -q
extra=() out=build
if [[ "${1:-}" == --adhoc ]]; then
  # Its own ID, because macOS ties a sandbox folder to the first signer.
  extra=(CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= SAVERS_ID=com.gtharp.gtsavers-adhoc
         SAVERS_GROUP=com.gtharp.gtsavers-adhoc.settings) out=build/adhoc
fi
# Start from empty products: Xcode does not sign again when only a resource changed.
rm -rf "$out/Build/Products/Release"
xcodebuild -project GTSavers.xcodeproj -scheme GTSavers -configuration Release \
  -derivedDataPath $out -destination 'platform=macOS,arch=arm64' -quiet "${extra[@]}" build
codesign --verify --deep --strict "$out/Build/Products/Release/GT Savers.app"
echo "$PWD/$out/Build/Products/Release/GT Savers.app"
