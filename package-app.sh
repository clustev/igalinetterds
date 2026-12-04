#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUTPUT_DIR="${RDS_OUTPUT_DIR:-$PROJECT_DIR/dist}"
APP_BUNDLE="$OUTPUT_DIR/iGalinette RDS.app"
APP_ARCHIVE="$OUTPUT_DIR/iGalinette RDS.zip"
INSTALLER_IMAGE="$OUTPUT_DIR/iGalinette RDS.dmg"
SOURCE_ARCHIVE="$OUTPUT_DIR/iGalinette RDS Source.zip"
INSTALLER_STAGE="$PROJECT_DIR/.build/dmg-stage"
MODULE_CACHE="$PROJECT_DIR/.build/ModuleCache"

mkdir -p "$MODULE_CACHE" "$OUTPUT_DIR"
CLANG_MODULE_CACHE_PATH="$MODULE_CACHE" swift build \
  --package-path "$PROJECT_DIR" \
  --configuration release \
  --triple arm64-apple-macosx14.0 \
  --scratch-path "$PROJECT_DIR/.build" \
  --manifest-cache local \
  --disable-sandbox \
  -debug-info-format none \
  -Xswiftc -module-cache-path \
  -Xswiftc "$MODULE_CACHE"

bash "$PROJECT_DIR/Support/build-freerdp-patched.sh"
export RDS_PATCHED_FREERDP_CLIENT_LIBRARY="$PROJECT_DIR/.build/freerdp-build/client/common/libfreerdp-client3.3.34.0.dylib"
export RDS_PATCHED_WINPR_LIBRARY="$PROJECT_DIR/.build/freerdp-build/winpr/libwinpr/libwinpr3.3.34.0.dylib"
export RDS_PATCHED_FREERDP_EXECUTABLE="$PROJECT_DIR/.build/freerdp-build/client/SDL/SDL3/sdl-freerdp"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$PROJECT_DIR/.build/out/Products/Release/RDSShadowMac" "$APP_BUNDLE/Contents/MacOS/RDSShadowMac"
cp "$PROJECT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$PROJECT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp -R "$PROJECT_DIR/Resources/SessionIcons" "$APP_BUNDLE/Contents/Resources/SessionIcons"
BRIDGE_RESOURCE="$(find "$PROJECT_DIR/.build/out/Products/Release" -name rds_bridge.py -print -quit)"
if [[ -z "$BRIDGE_RESOURCE" ]]; then
  echo "SwiftPM did not produce the RDS bridge resource." >&2
  exit 1
fi
cp "$BRIDGE_RESOURCE" "$APP_BUNDLE/Contents/Resources/rds_bridge.py"
bash "$PROJECT_DIR/bundle-runtimes.sh" "$APP_BUNDLE"
/usr/bin/clang -dynamiclib -arch arm64 -mmacosx-version-min=14.0 -undefined dynamic_lookup -O2 \
  -fobjc-arc -I"$(pkg-config --variable=includedir sdl3)" \
  -framework AppKit -framework CoreGraphics \
  -o "$APP_BUNDLE/Contents/Resources/Tools/SDLResizableWindow.dylib" \
  "$PROJECT_DIR/Support/SDLResizableWindow.m"

# bundle-runtimes.sh rewrites Mach-O load paths after copying Homebrew's files.
# Sign each embedded executable and library after those changes, then seal the app.
while IFS= read -r -d '' embedded_code; do
  if [[ "$(/usr/bin/file -b "$embedded_code")" == *"Mach-O"* ]]; then
    /usr/bin/codesign --force --sign - "$embedded_code"
  fi
done < <(/usr/bin/find "$APP_BUNDLE/Contents" -type f -print0)
/usr/bin/codesign --force --sign - "$APP_BUNDLE"
/usr/bin/codesign --verify --deep --strict "$APP_BUNDLE"

rm -f "$APP_ARCHIVE" "$INSTALLER_IMAGE" "$SOURCE_ARCHIVE"
/usr/bin/ditto -c -k --norsrc --keepParent "$APP_BUNDLE" "$APP_ARCHIVE"
cd "$PROJECT_DIR"
/usr/bin/zip -qr "$SOURCE_ARCHIVE" \
  Package.swift README.md Resources Sources bundle-runtimes.sh build-requirements.txt \
  package-app.sh requirements.txt setup-dev-tools.sh Support

rm -rf "$INSTALLER_STAGE"
mkdir -p "$INSTALLER_STAGE"
cp -R "$APP_BUNDLE" "$INSTALLER_STAGE/"
ln -s /Applications "$INSTALLER_STAGE/Applications"
/usr/bin/hdiutil create -ov -format UDZO -volname "iGalinette RDS" \
  -srcfolder "$INSTALLER_STAGE" "$INSTALLER_IMAGE"
