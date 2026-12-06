#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$REPO_DIR/dist"
BUILD_DIR="$REPO_DIR/build"

VERSION="${VERSION:-1.1.1}"
BUILD_NUM="${BUILD_NUM:-3}"
SIGN_ID="-"
MAKE_ZIP=0

while [ $# -gt 0 ]; do
  case "$1" in
    --version)
      VERSION="${2:-$VERSION}"
      shift 2
      ;;
    --build)
      BUILD_NUM="${2:-$BUILD_NUM}"
      shift 2
      ;;
    --sign)
      SIGN_ID="${2:--}"
      shift 2
      ;;
    --zip)
      MAKE_ZIP=1
      shift
      ;;
    -h|--help)
      echo "Usage: ./scripts/build-app.sh [--version X.Y.Z] [--build N] [--sign IDENTITY] [--zip]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

APP_NAME="PatchCraft Diagnostics"
BIN_NAME="PatchCraftDiagnostics"
APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"

rm -rf "$BUILD_DIR" "$APP_BUNDLE"
mkdir -p "$BUILD_DIR" "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

SDK_PATH="$(xcrun --show-sdk-path)"
SRCS=(
  "$REPO_DIR/src/main.m"
  "$REPO_DIR/src/PCDDiagnosticsRunner.m"
  "$REPO_DIR/src/PCDMainWindowController.m"
)
COMMON_FLAGS=(
  -fobjc-arc
  -O2
  -Wall
  -Wextra
  -Werror
  -Wno-deprecated-declarations
  -mmacosx-version-min=10.13
  -isysroot "$SDK_PATH"
  -framework Cocoa
)

echo "Compiling x86_64 slice..."
clang -arch x86_64 "${COMMON_FLAGS[@]}" "${SRCS[@]}" -o "$BUILD_DIR/${BIN_NAME}-x86_64"

echo "Compiling arm64 slice..."
clang -arch arm64 "${COMMON_FLAGS[@]}" "${SRCS[@]}" -o "$BUILD_DIR/${BIN_NAME}-arm64"

echo "Creating Universal2 binary..."
lipo -create \
  "$BUILD_DIR/${BIN_NAME}-x86_64" \
  "$BUILD_DIR/${BIN_NAME}-arm64" \
  -output "$APP_BUNDLE/Contents/MacOS/$BIN_NAME"
chmod 755 "$APP_BUNDLE/Contents/MacOS/$BIN_NAME"

echo "Generating AppIcon.icns..."
clang -fobjc-arc -O2 -isysroot "$SDK_PATH" -framework Cocoa \
  "$REPO_DIR/scripts/gen_icon.m" -o "$BUILD_DIR/gen_icon"
"$BUILD_DIR/gen_icon" "$BUILD_DIR/AppIcon.iconset"
iconutil -c icns "$BUILD_DIR/AppIcon.iconset" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

echo "Assembling app resources..."
sed -e "s/__VERSION__/$VERSION/g" -e "s/__BUILD__/$BUILD_NUM/g" \
  "$REPO_DIR/resources/Info.plist" > "$APP_BUNDLE/Contents/Info.plist"
cp "$REPO_DIR/collector/Collect-PatchCraft-Diagnostics.command" \
  "$APP_BUNDLE/Contents/Resources/Collect-PatchCraft-Diagnostics.command"
chmod 755 "$APP_BUNDLE/Contents/Resources/Collect-PatchCraft-Diagnostics.command"
cp "$REPO_DIR/tools/triage_bundle.py" \
  "$APP_BUNDLE/Contents/Resources/triage_bundle.py"
chmod 755 "$APP_BUNDLE/Contents/Resources/triage_bundle.py"
cp "$REPO_DIR/LICENSE" "$APP_BUNDLE/Contents/Resources/LICENSE"
cp "$REPO_DIR/THIRD-PARTY-NOTICES.txt" "$APP_BUNDLE/Contents/Resources/THIRD-PARTY-NOTICES.txt"

echo "Code signing ($SIGN_ID)..."
if [ "$SIGN_ID" = "-" ]; then
  codesign --force --deep --sign - "$APP_BUNDLE"
else
  codesign --force --deep --options runtime --timestamp --sign "$SIGN_ID" "$APP_BUNDLE"
fi

echo "Verifying Universal2 architectures and signature..."
lipo -archs "$APP_BUNDLE/Contents/MacOS/$BIN_NAME"
codesign --verify --deep --strict "$APP_BUNDLE"

if [ "$MAKE_ZIP" -eq 1 ]; then
  ZIP_PATH="$DIST_DIR/PatchCraft-Diagnostics-${VERSION}-universal2.zip"
  rm -f "$ZIP_PATH"
  ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
  echo "Created $ZIP_PATH"
fi

echo "Built: $APP_BUNDLE (v${VERSION} build ${BUILD_NUM})"
