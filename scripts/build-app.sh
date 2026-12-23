#!/bin/bash
# Builds "build/Quayside.app" for Apple silicon and Intel.
# Pass --install to also copy it to /Applications, or --zip to pack build/Quayside.zip for a release.
set -euo pipefail
cd "$(dirname "$0")/.."

minimum_macos=15.0
sdk="$(xcrun --sdk macosx --show-sdk-version)"
archs=(--arch arm64 --arch x86_64)
# SwiftPM records the minimum macOS version as the SDK version. macOS then treats the app as built
# for that release and turns Liquid Glass off, so tell the linker which SDK is really used.
swift build -c release "${archs[@]}" \
  -Xlinker -platform_version -Xlinker macos -Xlinker "$minimum_macos" -Xlinker "$sdk"
bin="$(swift build -c release "${archs[@]}" --show-bin-path)"
app="build/Quayside.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/PortManager" "$app/Contents/MacOS/Quayside"
cp "$bin/portmanager-mcp" "$app/Contents/MacOS/"
for binary in "$app/Contents/MacOS/"*; do
  # The debug symbols hold paths from this Mac, including the username.
  strip -S "$binary"
  for arch in arm64 x86_64; do
    lipo "$binary" -verify_arch "$arch" || { echo "$binary is not built for $arch"; exit 1; }
    vtool -arch "$arch" -show-build "$binary" | grep -qE "^ *sdk ${sdk//./\\.}\$" \
      || { echo "$binary is not marked as built with the macOS $sdk SDK"; exit 1; }
  done
  if LC_ALL=C grep -aqF -e "$HOME/" -e "$PWD/" "$binary"; then
    echo "$binary still contains local paths"
    exit 1
  fi
done
# Assets.car carries the layered icon for macOS 26 and later, AppIcon.icns the flat one for macOS 15.
xcrun actool "$PWD/assets/AppIcon.icon" --compile "$PWD/$app/Contents/Resources" --app-icon AppIcon \
  --platform macosx --minimum-deployment-target "$minimum_macos" --output-partial-info-plist build/icon.plist \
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
  <key>CFBundleShortVersionString</key><string>0.2.0</string>
  <key>CFBundleVersion</key><string>2</string>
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
elif [[ "${1:-}" == "--zip" ]]; then
  rm -f build/Quayside.zip
  ditto -c -k --norsrc --keepParent "$app" build/Quayside.zip
  echo "Packed build/Quayside.zip"
fi
