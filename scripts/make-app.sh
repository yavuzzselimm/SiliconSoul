#!/bin/bash
# Builds "dist/CPU ART.app" so CPU ART can be started from Finder or the Dock.
# The app icon is rendered by CPU ART itself (synthetic "all cores saturated" scene).
#
# Usage: scripts/make-app.sh
set -euo pipefail
cd "$(dirname "$0")/.."

APP="dist/CPU ART.app"
VERSION="${VERSION:-0.7.0}"

echo "building release binary…"
swift build -c release --product cpuart
BIN="$(swift build -c release --show-bin-path)/cpuart"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/cpuart"

echo "rendering the icon…"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
"$BIN" --demo --snapshot "$TMP/icon.png" --seconds 31 --size 1024x1024 > /dev/null
ICONSET="$TMP/AppIcon.iconset"
mkdir "$ICONSET"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$TMP/icon.png" --out "$ICONSET/icon_${size}x${size}.png" > /dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$TMP/icon.png" --out "$ICONSET/icon_${size}x${size}@2x.png" > /dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>                 <string>CPU ART</string>
    <key>CFBundleDisplayName</key>          <string>CPU ART</string>
    <key>CFBundleIdentifier</key>           <string>local.cpuart</string>
    <key>CFBundleExecutable</key>           <string>cpuart</string>
    <key>CFBundleIconFile</key>             <string>AppIcon</string>
    <key>CFBundlePackageType</key>          <string>APPL</string>
    <key>CFBundleShortVersionString</key>   <string>${VERSION}</string>
    <key>CFBundleVersion</key>              <string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key>       <string>15.0</string>
    <key>LSApplicationCategoryType</key>    <string>public.app-category.entertainment</string>
    <key>NSHighResolutionCapable</key>      <true/>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" > /dev/null

# Ad-hoc signature: enough to run on this Mac, not for distribution.
codesign --force --sign - "$APP"

echo "built $APP"
echo "start it with:  open \"$APP\"   (or drag it into /Applications)"
