#!/bin/sh
# Builds "Audio Lock.app" and Audio-Lock.dmg in ./build. Set SIGN to a Developer ID to sign it for other people's Macs.
set -eu
cd "$(dirname "$0")/.."
APP="build/disk/Audio Lock.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/icon.iconset
for arch in arm64 x86_64; do
  swiftc -O -target "$arch-apple-macos12.0" audio-lock.swift -o "build/$arch"
done
lipo -create build/arm64 build/x86_64 -output "$APP/Contents/MacOS/audio-lock"
for size in 16 32 128 256 512; do
  sips -z $size $size app/icon.png --out "build/icon.iconset/icon_${size}x$size.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) app/icon.png --out "build/icon.iconset/icon_${size}x$size@2x.png" >/dev/null
done
iconutil -c icns build/icon.iconset -o "$APP/Contents/Resources/icon.icns"
cp app/Info.plist "$APP/Contents/Info.plist"
if [ -n "${SIGN:-}" ]; then
  codesign --force --options runtime --timestamp --sign "$SIGN" "$APP"
else
  codesign --force --sign - "$APP"
fi
ln -s /Applications build/disk/Applications
hdiutil create -quiet -volname "Audio Lock" -srcfolder build/disk -format UDZO build/Audio-Lock.dmg
echo "Built build/Audio-Lock.dmg"
