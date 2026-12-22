#!/usr/bin/env bash
# Builds dist/AudioGrab.app from the Swift package.
#
#   ./scripts/build_app.sh             # build for this Mac's architecture
#   UNIVERSAL=1 ./scripts/build_app.sh # Apple Silicon + Intel (needs full Xcode)
set -eo pipefail

cd "$(dirname "$0")/.."

APP_NAME="AudioGrab"
BUNDLE_ID="local.audiograb.AudioGrab"
VERSION="${VERSION:-1.0.0}"   # the release workflow sets this from the git tag
DIST="dist"
APP="$DIST/$APP_NAME.app"

ARCH_FLAGS=()
if [[ "${UNIVERSAL:-0}" == "1" ]]; then
  ARCH_FLAGS=(--arch arm64 --arch x86_64)
fi

echo "▸ Building $APP_NAME (release)…"
if ! swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}; then
  # With only the Command Line Tools on macOS 27, the newest SDK needs a SwiftUI macro plugin that
  # the tools don't include ("plugin for module 'SwiftUIMacros' not found"). The tools also carry
  # older SDKs that build fine, so retry with the newest of those.
  FALLBACK_SDK="$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX26*.sdk 2>/dev/null | sort -V | tail -1)"
  if [[ -z "${SDKROOT:-}" && -n "$FALLBACK_SDK" ]]; then
    echo "▸ Retrying with $(basename "$FALLBACK_SDK")…"
    export SDKROOT="$FALLBACK_SDK"
    swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
  else
    exit 1
  fi
fi
BIN_DIR="$(swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)"

echo "▸ Assembling $APP…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"

ICON_KEY=""
ICONSET="$DIST/AppIcon.iconset"
rm -rf "$ICONSET"
cp Resources/THA-Logo.png "$APP/Contents/Resources/THA-Logo.png"
cp Resources/PlatformLogos/*.png "$APP/Contents/Resources/"
if swift scripts/make_icon.swift "$ICONSET" Resources/AppIcon-master.png >/dev/null 2>&1 \
   && iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"; then
  ICON_KEY="<key>CFBundleIconFile</key><string>AppIcon</string>"
else
  echo "  (couldn't render the app icon — continuing without it)"
fi
rm -rf "$ICONSET"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  $ICON_KEY
</dict>
</plist>
PLIST

xattr -cr "$APP" 2>/dev/null || true   # Finder metadata on copied files breaks codesign

echo "▸ Signing (ad-hoc)…"
codesign --force --deep --sign - "$APP"

echo
echo "✓ Built $APP"
echo "  Install it with:  cp -R \"$APP\" /Applications/"
