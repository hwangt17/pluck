#!/bin/zsh
# Builds build/Pluck.app from scratch. Signs with the "Pluck Local Signing" identity
# (scripts/make_signing_cert.sh) when it exists, so macOS privacy grants survive rebuilds.
set -eu
cd "${0:A:h}"
# Lowest macOS the sources compile for; newer APIs (RecognizeDocumentsRequest) sit behind #available.
# Keep in step with LSMinimumSystemVersion in Info.plist.
target=arm64-apple-macos14.0
bundle="$PWD/build/Pluck.app"
rm -rf "$bundle"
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
swiftc -swift-version 5 -O -target "$target" -parse-as-library Sources/*.swift -o "$bundle/Contents/MacOS/Pluck"
swiftc -swift-version 5 -O -target "$target" Tools/main.swift -o "$bundle/Contents/MacOS/pluck-text"
cp Info.plist "$bundle/Contents/Info.plist"
# The hen artwork the panel and pop-ups show (head-*.png, hen-*.png).
cp Resources/Brand/*.png "$bundle/Contents/Resources/"
# Capture sounds shipped with Pluck, if any (Settings lists what it finds; macOS's own always show).
sounds=(Resources/Sounds/*(N))
if (( ${#sounds} )); then
    mkdir -p "$bundle/Contents/Resources/Sounds"
    cp $sounds "$bundle/Contents/Resources/Sounds/"
fi

identity="Pluck Local Signing"
if security find-certificate -c "$identity" >/dev/null 2>&1; then
    sign=$identity
else
    sign=-
    print -u2 -- "warning: ad-hoc signing; Screen Recording and Accessibility grants reset on every build (run scripts/make_signing_cert.sh)"
fi
# Sign the helper first so it carries the same identity, then the bundle around it.
codesign --force --timestamp=none --sign "$sign" --identifier local.pluck.app.pluck-text "$bundle/Contents/MacOS/pluck-text"
codesign --force --timestamp=none --sign "$sign" "$bundle"
codesign --verify --strict "$bundle"
print -- "Built $bundle (signed: $sign)"
