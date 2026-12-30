#!/bin/bash
# 使用本次构建的同一份应用生成 DMG 和 ZIP。
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
app="$PWD/build/MacMeter.app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
name="MacMeter-v${version}-universal"
codesign --verify --deep --strict --verbose "$app"
for executable in "$app/Contents/MacOS/MacMeter" "$app/Contents/Resources/macmeter-fanctl"; do
    archs=" $(lipo -archs "$executable") "
    if [[ "$archs" != *" arm64 "* || "$archs" != *" x86_64 "* ]]; then
        echo "缺少 Universal 架构 $executable ($archs)" >&2
        exit 1
    fi
done
mkdir -p releases
tmp=$(mktemp -d releases/.pack.XXXXXX)
trap 'rm -r "$tmp"' EXIT
ditto -c -k --keepParent "$app" "$tmp/$name.zip"
mkdir "$tmp/volume"
ditto "$app" "$tmp/volume/MacMeter.app"
ln -s /Applications "$tmp/volume/Applications"
hdiutil create -quiet -fs HFS+ -volname "MacMeter $version" -srcfolder "$tmp/volume" -format UDZO "$tmp/$name.dmg"
hdiutil verify -quiet "$tmp/$name.dmg"
(cd "$tmp" && shasum -a 256 "$name.dmg" "$name.zip" > SHA256SUMS.txt)
mv "$tmp/$name.dmg" "$tmp/$name.zip" "$tmp/SHA256SUMS.txt" releases/
cat releases/SHA256SUMS.txt
