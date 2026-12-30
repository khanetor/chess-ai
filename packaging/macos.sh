#!/bin/sh
set -eu
version=$1
app="Chess AI.app"
zig build -Dtarget=aarch64-macos.13.0 -Dcpu=baseline -Doptimize=safe -Dmacos-sdk="$(xcrun --show-sdk-path)"
rm -rf dist
mkdir -p "dist/$app/Contents/MacOS" "dist/$app/Contents/Resources" dist/icon.iconset
cp zig-out/bin/chess-ai "dist/$app/Contents/MacOS/"
sed "s/VERSION/$version/" packaging/Info.plist > "dist/$app/Contents/Info.plist"
for size in 16 32 128 256 512; do
    sips -z $size $size packaging/icon.png --out "dist/icon.iconset/icon_${size}x${size}.png" > /dev/null
    sips -z $((size * 2)) $((size * 2)) packaging/icon.png --out "dist/icon.iconset/icon_${size}x${size}@2x.png" > /dev/null
done
iconutil -c icns dist/icon.iconset -o "dist/$app/Contents/Resources/icon.icns"
cp LICENSE assets/OFL-*.txt "dist/$app/Contents/Resources/"
codesign --force --sign - "dist/$app"
codesign --verify --strict "dist/$app"
ditto -c -k --keepParent "dist/$app" dist/chess-ai-macos-arm64.zip
