#!/bin/bash
# Builds "build/Quayside.app". Pass --install to also copy it to /Applications.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
bin="$(swift build -c release --show-bin-path)"
app="build/Quayside.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/PortManager" "$app/Contents/MacOS/Quayside"
cp "$bin/portmanager-mcp" "$app/Contents/MacOS/"
# Assets.car carries the layered icon for macOS 26 and later, AppIcon.icns the flat one for macOS 15.
xcrun actool "$PWD/assets/AppIcon.icon" --compile "$PWD/$app/Contents/Resources" --app-icon AppIcon \
  --platform macosx --minimum-deployment-target 15.0 --output-partial-info-plist build/icon.plist \
  --errors --warnings > build/actool.log || { cat build/actool.log; exit 1; }
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Quayside</string>
  <key>CFBundleDisplayName</key><string>Quayside</string>
  <key>CFBundleIdentifier</key><string>dev.fabian-kleine.port-manager</string>
  <key>CFBundleExecutable</key><string>Quayside</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$app/Contents/MacOS/portmanager-mcp"
codesign --force --sign - "$app"
echo "Built $app"

if [[ "${1:-}" == "--install" ]]; then
  rm -rf "/Applications/Quayside.app"
  cp -R "$app" /Applications/
  echo "Installed to /Applications/Quayside.app"
fi
