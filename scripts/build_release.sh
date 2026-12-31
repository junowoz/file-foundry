#!/usr/bin/env bash
set -euo pipefail

APP_NAME="FileFoundry"
UPDATER_NAME="FileFoundryUpdater"
BUNDLE_ID="com.junowoz.filefoundry"
UPDATER_BUNDLE_ID="com.junowoz.filefoundry.updater"
VERSION="${VERSION:-1.10.1}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
APP_CONTENTS="$APP_BUNDLE/Contents"
APP_MACOS="$APP_CONTENTS/MacOS"
APP_RESOURCES="$APP_CONTENTS/Resources"
APP_HELPERS="$APP_CONTENTS/Library/Helpers"
APP_BINARY="$APP_MACOS/$APP_NAME"
INFO_PLIST="$APP_CONTENTS/Info.plist"
UPDATER_BUNDLE="$APP_HELPERS/$UPDATER_NAME.app"
UPDATER_CONTENTS="$UPDATER_BUNDLE/Contents"
UPDATER_MACOS="$UPDATER_CONTENTS/MacOS"
UPDATER_BINARY="$UPDATER_MACOS/$UPDATER_NAME"
UPDATER_INFO_PLIST="$UPDATER_CONTENTS/Info.plist"
ICON_FILE="$ROOT_DIR/FileFoundryApp/Resources/FileFoundry.icns"
ENTITLEMENTS="$ROOT_DIR/FileFoundryApp/Resources/FileFoundry.entitlements"
source "$ROOT_DIR/scripts/signing_identity.sh"

cd "$ROOT_DIR"

swift test
swift build -c release --arch arm64 --product "$APP_NAME"
swift build -c release --arch arm64 --product "$UPDATER_NAME"

BUILD_BINARY="$(swift build -c release --arch arm64 --show-bin-path)/$APP_NAME"
UPDATER_BUILD_BINARY="$(swift build -c release --arch arm64 --show-bin-path)/$UPDATER_NAME"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_MACOS" "$APP_RESOURCES" "$UPDATER_MACOS"
cp "$BUILD_BINARY" "$APP_BINARY"
cp "$UPDATER_BUILD_BINARY" "$UPDATER_BINARY"
cp "$ICON_FILE" "$APP_RESOURCES/FileFoundry.icns"
chmod +x "$APP_BINARY"
chmod +x "$UPDATER_BINARY"

cat >"$INFO_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>$APP_NAME</string>
  <key>CFBundleIdentifier</key>
  <string>$BUNDLE_ID</string>
  <key>CFBundleName</key>
  <string>$APP_NAME</string>
  <key>CFBundleIconFile</key>
  <string>FileFoundry</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>$VERSION</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSArchitecturePriority</key>
  <array>
    <string>arm64</string>
  </array>
  <key>NSCameraUsageDescription</key>
  <string>File Foundry shows your camera in a floating window when you turn it on.</string>
  <key>NSCameraUseContinuityCameraDeviceType</key>
  <true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>File Foundry uses the microphone to record your voice in meetings you choose to transcribe.</string>
  <key>NSAudioCaptureUsageDescription</key>
  <string>File Foundry captures audio played by other apps when you record a meeting.</string>
  <key>NSScreenCaptureUsageDescription</key>
  <string>File Foundry captures the screen to record meetings and to stream the extended display to your tablet.</string>
  <key>NSLocalNetworkUsageDescription</key>
  <string>File Foundry finds your paired tablet on the local network for Second Screen.</string>
  <key>NSBonjourServices</key>
  <array>
    <string>_ffscreen._tcp</string>
  </array>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
PLIST

cat >"$UPDATER_INFO_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>$UPDATER_NAME</string>
  <key>CFBundleIdentifier</key>
  <string>$UPDATER_BUNDLE_ID</string>
  <key>CFBundleName</key>
  <string>File Foundry Updater</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>$VERSION</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSArchitecturePriority</key>
  <array>
    <string>arm64</string>
  </array>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

ARCHS="$(lipo -archs "$APP_BINARY")"
if [[ "$ARCHS" != "arm64" ]]; then
  echo "Expected an Apple Silicon-only arm64 binary, got: $ARCHS" >&2
  exit 1
fi
UPDATER_ARCHS="$(lipo -archs "$UPDATER_BINARY")"
if [[ "$UPDATER_ARCHS" != "arm64" ]]; then
  echo "Expected an Apple Silicon-only updater binary, got: $UPDATER_ARCHS" >&2
  exit 1
fi

# FFmpeg ships inside the app (Contents/Helpers) so Convert & Compress needs nothing installed.
FFMPEG_BIN="$ROOT_DIR/vendor/ffmpeg/bin"
if [[ ! -x "$FFMPEG_BIN/ffmpeg" || ! -x "$FFMPEG_BIN/ffprobe" ]]; then
  "$ROOT_DIR/scripts/build_ffmpeg.sh"
fi
mkdir -p "$APP_CONTENTS/Helpers"
for tool in ffmpeg ffprobe; do
  cp "$FFMPEG_BIN/$tool" "$APP_CONTENTS/Helpers/$tool"
  chmod 755 "$APP_CONTENTS/Helpers/$tool"
  [[ "$(lipo -archs "$APP_CONTENTS/Helpers/$tool")" == "arm64" ]] || { echo "$tool is not arm64 only" >&2; exit 1; }
  codesign --force --sign "$CODESIGN_IDENTITY" --identifier "$BUNDLE_ID.$tool" "$APP_CONTENTS/Helpers/$tool"
done
mkdir -p "$APP_RESOURCES/FFmpeg"
cp "$ROOT_DIR/vendor/ffmpeg/SOURCES.txt" "$APP_RESOURCES/FFmpeg/SOURCES.txt"
cp "$ROOT_DIR/scripts/build_ffmpeg.sh" "$APP_RESOURCES/FFmpeg/build_ffmpeg.sh"

codesign --force --sign "$CODESIGN_IDENTITY" --identifier "$UPDATER_BUNDLE_ID" "$UPDATER_BUNDLE"
codesign --force --sign "$CODESIGN_IDENTITY" --identifier "$BUNDLE_ID" --entitlements "$ENTITLEMENTS" "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "Built $APP_BUNDLE"
