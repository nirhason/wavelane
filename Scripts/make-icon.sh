#!/bin/bash
# Draws the app's icon from the design gallery's drawing of it and writes
# App/Resources/AppIcon.icns. Run it again when the drawing changes.
set -euo pipefail
cd "$(dirname "$0")/.."

xcodegen generate --quiet
xcodebuild -project Wavelane.xcodeproj -scheme DesignGallery -derivedDataPath build build -quiet
work=$(mktemp -d)
build/Build/Products/Debug/WavelaneDesignGallery.app/Contents/MacOS/WavelaneDesignGallery --render-icon "$work/icon.png"

mkdir "$work/AppIcon.iconset"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$work/icon.png" --out "$work/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size * 2))" "$((size * 2))" "$work/icon.png" --out "$work/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil --convert icns "$work/AppIcon.iconset" --output App/Resources/AppIcon.icns
echo "App/Resources/AppIcon.icns"
