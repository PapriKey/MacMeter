#!/bin/bash
# 构建本地签名的 Apple Silicon 应用。中间文件随构建结束清理。
set -euo pipefail
cd "$(dirname "$0")"

mkdir -p build
tmp=$(mktemp -d build/.macmeter.XXXXXX)
trap 'rm -r "$tmp"' EXIT
app="$tmp/MacMeter.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
cp Resources/Info.plist "$app/Contents/"
cp -R Resources/*.lproj Resources/NOTICE.txt Tools/AppIcon.icns "$app/Contents/Resources/"

# Build the sole fan helper from the pinned macfan library.
if ! command -v cargo >/dev/null && [[ -x "$HOME/.rustup/toolchains/stable-aarch64-apple-darwin/bin/cargo" ]]; then
    export PATH="$HOME/.rustup/toolchains/stable-aarch64-apple-darwin/bin:$PATH"
fi
MACOSX_DEPLOYMENT_TARGET=12.0 cargo build --manifest-path Tools/macfan/Cargo.toml \
    --locked --release --target aarch64-apple-darwin --target-dir "$tmp/rust"
cp Tools/macfan/LICENSE.macfan "$app/Contents/Resources/"
install -m 755 "$tmp/rust/aarch64-apple-darwin/release/macmeter-macfan" "$app/Contents/Resources/macmeter-fanctl"

echo "Building arm64..."
swiftc -O -whole-module-optimization -target arm64-apple-macos12.0 Sources/*.swift -o "$app/Contents/MacOS/MacMeter"
codesign --force -s - "$app/Contents/Resources/macmeter-fanctl"
codesign --force -s - "$app"
codesign --verify --strict "$app"
if [[ -d build/MacMeter.app ]]; then rm -r build/MacMeter.app; fi
mv "$app" build/
echo "完成 build/MacMeter.app"
