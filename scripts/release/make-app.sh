#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# scripts/release/make-app.sh: build dist/Ossover.app from the SwiftPM products.
#
# Usage: scripts/release/make-app.sh [--dev | --release]
#   --dev      Default. Sign with a "Developer ID Application" identity if the keychain has one.
#              Else sign ad hoc. An ad-hoc app runs on this Mac only.
#   --release  Stop if the keychain has no "Developer ID Application" identity.
#              Stop if LICENSES/LGPL-2.1-or-later.txt is missing (the bundled winetricks needs it).
#              This script does not notarize yet (docs/app-design.md, T6.2).
#
# Environment: OSSOVER_BUILD_PATH sets the SwiftPM scratch path (default .build-release).
#
# Bundle layout:
#   Contents/MacOS/OssoverApp
#   Contents/Resources/{engines,renderers,recipes,tools}/*.json, winetricks, winetricks.sha256,
#                      bin/ossover, AppIcon.icns, Licenses/
set -euo pipefail
cd "$(dirname "$0")/../.."

die() { echo "error: $*" >&2; exit 1; }

MODE=dev
case "${1:-}" in
  "" | --dev) MODE=dev ;;
  --release) MODE=release ;;
  -h | --help) sed -n 4,17p "$0"; exit 0 ;;
  *) die "unknown option '$1'. Use --dev or --release." ;;
esac

VERSION=$(tr -d '[:space:]' < VERSION)
[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "VERSION must be x.y.z, found '$VERSION'"

IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/ { print $2; exit }')
if [ -n "$IDENTITY" ]; then
  TIMESTAMP=--timestamp
else
  [ "$MODE" = release ] && die "no 'Developer ID Application' identity in the keychain. Use --dev for an ad-hoc build."
  IDENTITY=-
  TIMESTAMP=--timestamp=none
fi
if [ "$MODE" = release ] && [ ! -f LICENSES/LGPL-2.1-or-later.txt ]; then
  die "LICENSES/LGPL-2.1-or-later.txt is missing. The bundled winetricks is LGPL-2.1+ and a release must carry its text."
fi

BUILD_PATH=${OSSOVER_BUILD_PATH:-.build-release}
swift build -c release --scratch-path "$BUILD_PATH" --product OssoverApp
swift build -c release --scratch-path "$BUILD_PATH" --product ossover
BIN=$(swift build -c release --scratch-path "$BUILD_PATH" --show-bin-path)

APP=dist/Ossover.app
RES=$APP/Contents/Resources
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$RES/bin" "$RES/Licenses" "$RES/engines" "$RES/renderers" "$RES/recipes" "$RES/tools"

cp "$BIN/OssoverApp" "$APP/Contents/MacOS/OssoverApp"
cp "$BIN/ossover" "$RES/bin/ossover"
cp engines/*.json "$RES/engines/"
cp renderers/*.json "$RES/renderers/"
cp recipes/*.json "$RES/recipes/"
cp tools/*.json "$RES/tools/"
cp LICENSE NOTICE.md LICENSES/*.txt "$RES/Licenses/"

# The bundled winetricks must match its pin.
cp scripts/vendor/winetricks scripts/vendor/winetricks.sha256 "$RES/"
want=$(awk '{ print $1 }' scripts/vendor/winetricks.sha256)
have=$(shasum -a 256 "$RES/winetricks" | awk '{ print $1 }')
[ "$want" = "$have" ] || die "winetricks SHA-256 is $have, the pin is $want"

# App icon: Resources/app/AppIcon.png (1024 px, drawn by Resources/app/draw-icon.swift) to .icns.
ICONSET=$(mktemp -d)/AppIcon.iconset
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z "$s" "$s" Resources/app/AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" > /dev/null
  sips -z $((s * 2)) $((s * 2)) Resources/app/AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" > /dev/null
done
iconutil -c icns "$ICONSET" -o "$RES/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"

# LSApplicationCategoryType "games" lets macOS turn on Game Mode for the app (highball:Scripts/make-app.sh at 825ced5).
cat > "$APP/Contents/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleDisplayName</key><string>Ossover</string>
    <key>CFBundleExecutable</key><string>OssoverApp</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>io.github.hemkum.ossover</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Ossover</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.games</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSMicrophoneUsageDescription</key><string>Windows games use the microphone for voice chat. macOS asks you the first time a game uses it.</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" > /dev/null

# Sign the nested CLI first, then the app.
codesign --force --options runtime "$TIMESTAMP" --sign "$IDENTITY" "$RES/bin/ossover"
codesign --force --options runtime "$TIMESTAMP" --entitlements scripts/release/Ossover.entitlements \
  --sign "$IDENTITY" "$APP"
codesign --verify --strict --deep "$APP"

if [ "$IDENTITY" = - ]; then signer="ad hoc"; else signer=$IDENTITY; fi
echo "built $APP $VERSION ($MODE, signed: $signer)"
[ "$MODE" = release ] && echo "note: not notarized. Notarization is task T6.2."
exit 0
