#!/bin/zsh
set -eu
cd "${0:A:h}"
bundle="$PWD/build/Pluck.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
iconset=$(mktemp -d)/Pluck.iconset
mkdir "$iconset"
trap 'rm -r "${iconset:h}"' EXIT
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Resources/Pluck.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" Resources/Pluck.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$bundle/Contents/Resources/Pluck.icns"
swiftc -swift-version 5 -O -parse-as-library Sources/*.swift -o "$bundle/Contents/MacOS/Pluck"
swiftc -swift-version 5 -O Tools/main.swift -o "$bundle/Contents/MacOS/screencopy-text"
cp Info.plist "$bundle/Contents/Info.plist"
codesign --force --sign - "$bundle"
