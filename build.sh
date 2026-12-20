#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release -Xswiftc -DPHOTOCOPY_APP
products="$(swift build -c release --show-bin-path)"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
app="dist/PhotoCopy-Mac-$version/PhotoCopy.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp Resources/Info.plist "$contents/Info.plist"
cp "$products/PhotoCopy" "$contents/MacOS/PhotoCopy"
strip -S "$contents/MacOS/PhotoCopy"
ditto "$products/PhotoCopy_PhotoCore.bundle" "$contents/Resources/PhotoCopy_PhotoCore.bundle"
for language in en ru es tr; do
    mkdir -p "$contents/Resources/$language.lproj"
    cp "Resources/$language.lproj/InfoPlist.strings" "$contents/Resources/$language.lproj/"
done
swiftc -parse-as-library Sources/PhotoCopy/Interface/Artwork.swift Tools/Icon.swift -o .build/icon-maker
.build/icon-maker .build/icon.png
mkdir -p .build/AppIcon.iconset
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" .build/icon.png --out ".build/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size*2))" "$((size*2))" .build/icon.png --out ".build/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns .build/AppIcon.iconset -o "$contents/Resources/AppIcon.icns"
codesign --force --sign - --options runtime --entitlements Resources/App.entitlements "$app"
codesign --verify --strict --verbose=2 "$app"
echo "$PWD/$app"

ditto -c -k --sequesterRsrc --keepParent "$app" "dist/PhotoCopy-Mac-$version.zip"
cp "dist/PhotoCopy-Mac-$version.zip" dist/PhotoCopy.zip
