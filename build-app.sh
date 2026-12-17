#!/bin/bash
# Builds Thoth.app next to this script and ad-hoc signs it. Needs only the Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP=Thoth.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Thoth "$APP/Contents/MacOS/Thoth"
cp Resources/Thoth.icns "$APP/Contents/Resources/Thoth.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Thoth</string>
  <key>CFBundleDisplayName</key><string>Thoth</string>
  <key>CFBundleIdentifier</key><string>com.parceliq.thoth</string>
  <key>CFBundleExecutable</key><string>Thoth</string>
  <key>CFBundleIconFile</key><string>Thoth</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.2</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
codesign --force --deep --sign - "$APP"
echo "Built $(pwd)/$APP"
