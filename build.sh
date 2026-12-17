#!/bin/zsh
# Builds Captioner.app next to this folder (in ~/Applications).
set -euo pipefail
cd "$(dirname "$0")"

APP="../Captioner.app"
BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macos26.0 \
  Audio.swift Speech.swift Settings.swift Captions.swift App.swift -o "$APP/Contents/MacOS/Captioner"

swiftc -O make_icon.swift -o "$BUILD/make_icon"
"$BUILD/make_icon" "$BUILD/Captioner.iconset"
iconutil -c icns "$BUILD/Captioner.iconset" -o "$APP/Contents/Resources/Captioner.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Captioner</string>
  <key>CFBundleDisplayName</key><string>Captioner</string>
  <key>CFBundleIdentifier</key><string>local.captioner.app</string>
  <key>CFBundleExecutable</key><string>Captioner</string>
  <key>CFBundleIconFile</key><string>Captioner</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAudioCaptureUsageDescription</key><string>Captioner listens to the sound your Mac plays so it can show live captions. Everything is transcribed on this Mac and never leaves it.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Captioner uses on-device speech recognition to turn what your Mac plays into captions.</string>
</dict>
</plist>
PLIST

codesign --force --deep -s - "$APP"
echo "Built $(cd .. && pwd)/Captioner.app"
