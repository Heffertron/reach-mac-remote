#!/bin/zsh
# Builds Reach Companion for other people's Macs: signed with Developer ID, notarised by Apple, in a disk image.
#
#   Tools/release.sh
#
# The result is build/release/Reach-Companion-<version>.dmg. It needs, once per Mac:
#   - REACH_MAC_SIGNING = Developer ID Application, and your team, in Config/Signing.local.xcconfig.
#   - Your notarisation login, saved in the keychain as "reach-notary" or under the name in REACH_NOTARY_PROFILE:
#       xcrun notarytool store-credentials reach-notary --apple-id <email> --team-id <team>
set -euo pipefail
cd "${0:a:h}/.."

profile=${REACH_NOTARY_PROFILE:-reach-notary}
out=build/release
rm -rf $out && mkdir -p $out/image

echo "Building…"
# Without the injected entitlement that lets a debugger attach, which Apple won't notarise.
xcodebuild -project Reach.xcodeproj -scheme "Reach Companion" -configuration Release -derivedDataPath build/data \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO OTHER_CODE_SIGN_FLAGS=--timestamp clean build -quiet
app="$out/image/Reach Companion.app"
ditto "build/data/Build/Products/Release/Reach Companion.app" "$app"
codesign --verify --deep --strict "$app"
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist")
identity=$(codesign -dvv "$app" 2>&1 | sed -n 's/^Authority=\(Developer ID Application.*\)/\1/p')

echo "Making the disk image…"
ln -s /Applications $out/image/Applications
dmg=$out/Reach-Companion-$version.dmg
hdiutil create -volname "Reach Companion" -srcfolder $out/image -fs HFS+ -format UDZO -ov $dmg -quiet
codesign --force --timestamp --sign "$identity" $dmg

echo "Notarising, which takes a few minutes…"
xcrun notarytool submit $dmg --keychain-profile "$profile" --wait
xcrun stapler staple $dmg
spctl --assess --type open --context context:primary-signature --verbose $dmg
echo "Done: $dmg"
