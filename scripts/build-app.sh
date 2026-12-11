#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

VERSION="${VERSION:-0.1.0}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "error: VERSION must be a semantic version such as 0.1.0" >&2
  exit 1
fi

ARCH="$(uname -m)"
APP_PATH="$REPO_ROOT/dist/Rollpick.app"
ZIP_PATH="$REPO_ROOT/dist/Rollpick-v${VERSION}-macos-${ARCH}.zip"
ICON_WORK="$REPO_ROOT/.build/app-icon"

printf '==> Building size-optimized release binaries (%s)...\n' "$ARCH"
swift build -c release --arch "$ARCH" -Xswiftc -warnings-as-errors -Xswiftc -Osize
BIN_DIR="$(swift build -c release --arch "$ARCH" --show-bin-path)"
APP_BINARY="$BIN_DIR/RollpickApp"
CLI_BINARY="$BIN_DIR/rollpick"
for binary in "$APP_BINARY" "$CLI_BINARY"; do
  if [ ! -x "$binary" ]; then
    echo "error: expected release binary is missing: $binary" >&2
    exit 1
  fi
done

printf '==> Assembling Rollpick.app v%s...\n' "$VERSION"
mkdir -p "$REPO_ROOT/dist"
rm -rf "$APP_PATH"
rm -f "$ZIP_PATH"
mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"
cp "$APP_BINARY" "$APP_PATH/Contents/MacOS/RollpickApp"
cp "$CLI_BINARY" "$APP_PATH/Contents/MacOS/rollpick"
xcrun strip -S -x "$APP_PATH/Contents/MacOS/RollpickApp" "$APP_PATH/Contents/MacOS/rollpick"
# SwiftPM records the deployment target as the SDK version, which keeps AppKit in its
# pre-macOS 26 compatibility appearance. Record the SDK the app was built with instead.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
xcrun vtool -set-build-version macos 15.0 "$SDK_VERSION" -replace \
  -output "$APP_PATH/Contents/MacOS/RollpickApp" "$APP_PATH/Contents/MacOS/RollpickApp"

rm -rf "$ICON_WORK"
mkdir -p "$ICON_WORK"
swift "$REPO_ROOT/scripts/generate-icon.swift" "$ICON_WORK/Rollpick.iconset"
iconutil -c icns "$ICON_WORK/Rollpick.iconset" --output "$APP_PATH/Contents/Resources/AppIcon.icns"

cat > "$APP_PATH/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>
  <string>Rollpick</string>
  <key>CFBundleDisplayName</key>
  <string>Rollpick</string>
  <key>CFBundleIdentifier</key>
  <string>dev.thedavidweng.rollpick</string>
  <key>CFBundleExecutable</key>
  <string>RollpickApp</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${VERSION}</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>LSMinimumSystemVersion</key>
  <string>15.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
  <key>NSPhotoLibraryUsageDescription</key>
  <string>Rollpick writes star ratings directly to Apple Photos when you apply culling outputs.</string>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key>
      <string>Photo Folder</string>
      <key>CFBundleTypeRole</key>
      <string>Viewer</string>
      <key>LSHandlerRank</key>
      <string>Owner</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>public.folder</string>
      </array>
    </dict>
  </array>
</dict>
</plist>
EOF
plutil -lint "$APP_PATH/Contents/Info.plist" >/dev/null

printf '==> Signing Rollpick.app...\n'
if [ -n "${CODESIGN_IDENTITY:-}" ]; then
  IDENTITY="$CODESIGN_IDENTITY"
else
  IDENTITY="-"
fi
xattr -cr "$APP_PATH"
codesign --force --sign "$IDENTITY" "$APP_PATH/Contents/MacOS/rollpick"
codesign --force --deep --sign "$IDENTITY" "$APP_PATH"
codesign --verify --deep --strict "$APP_PATH"

printf '==> Creating release zip...\n'
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"

printf 'APP_PATH=%s\n' "$APP_PATH"
printf 'ZIP_PATH=%s\n' "$ZIP_PATH"
printf 'APP_SIZE=%s\n' "$(du -sh "$APP_PATH" | awk '{print $1}')"
printf 'ZIP_SIZE=%s\n' "$(du -h "$ZIP_PATH" | awk '{print $1}')"
