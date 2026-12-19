#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ ! -d dist/S2T.app ]]; then ./build.sh; fi
codesign --verify --deep --strict dist/S2T.app
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' dist/S2T.app/Contents/Info.plist)
arch=$(lipo -archs dist/S2T.app/Contents/MacOS/S2T | tr ' ' '-')
base="S2T-$version-$arch"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/volume"
ditto --noextattr --noqtn dist/S2T.app "$stage/volume/S2T.app"
ln -s /Applications "$stage/volume/Applications"
hdiutil create -volname S2T -srcfolder "$stage/volume" -fs HFS+ -format UDZO "$stage/$base.dmg"
hdiutil verify "$stage/$base.dmg"
mv "$stage/$base.dmg" dist/
cd dist
ditto -c -k --keepParent --noextattr --noqtn S2T.app "$base.zip"
shasum -a 256 "$base.dmg" "$base.zip" > SHA256SUMS.txt
cat SHA256SUMS.txt
