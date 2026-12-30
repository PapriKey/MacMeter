#!/bin/bash
# 构建本地签名的 Universal 应用。中间文件随构建结束清理。
set -euo pipefail
cd "$(dirname "$0")"

mkdir -p build
tmp=$(mktemp -d build/.macmeter.XXXXXX)
trap 'rm -r "$tmp"' EXIT
app="$tmp/MacMeter.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
cp Resources/Info.plist "$app/Contents/"
cp -R Resources/*.lproj Resources/NOTICE.txt Tools/AppIcon.icns "$app/Contents/Resources/"

for arch in arm64 x86_64; do
    echo "Building $arch..."
    swiftc -O -whole-module-optimization -target "$arch-apple-macos12.0" Sources/*.swift -o "$tmp/$arch"
done
lipo -create "$tmp/arm64" "$tmp/x86_64" -output "$app/Contents/MacOS/MacMeter"
clang -O2 -arch x86_64 -arch arm64 -mmacosx-version-min=12.0 -framework IOKit Tools/fanctl.c \
    -o "$app/Contents/Resources/macmeter-fanctl"
codesign --force -s - "$app/Contents/Resources/macmeter-fanctl"
codesign --force -s - "$app"
codesign --verify --strict "$app"
if [[ -d build/MacMeter.app ]]; then rm -r build/MacMeter.app; fi
mv "$app" build/
echo "完成 build/MacMeter.app"
