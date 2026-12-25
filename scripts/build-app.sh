#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
# Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$REPO_DIR/dist"
BUILD_DIR="$REPO_DIR/build"

VERSION="${VERSION:-1.3.5}"
BUILD_NUM="${BUILD_NUM:-10}"
SIGN_ID="${PATCHCRAFT_SIGN_IDENTITY:-}"
RELEASE_MODE=0
DO_NOTARIZE=0
NOTARY_PROFILE="${NOTARY_KEYCHAIN_PROFILE:-AppSign}"
MAKE_ZIP=0
MAKE_DMG=0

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
    --release)
      RELEASE_MODE=1
      shift
      ;;
    --notarize)
      DO_NOTARIZE=1
      RELEASE_MODE=1
      shift
      ;;
    --notary-profile)
      NOTARY_PROFILE="${2:-$NOTARY_PROFILE}"
      DO_NOTARIZE=1
      RELEASE_MODE=1
      shift 2
      ;;
    --zip)
      MAKE_ZIP=1
      shift
      ;;
    --dmg)
      MAKE_DMG=1
      shift
      ;;
    -h|--help)
      echo "Usage: ./scripts/build-app.sh [--version X.Y.Z] [--build N] [--sign IDENTITY] [--release] [--notarize] [--notary-profile NAME] [--zip] [--dmg]"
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
SDK_PATH="$(xcrun --show-sdk-path)"

# Resolve signing identity
SIGN_ARGS=(--force)
if [ -z "$SIGN_ID" ]; then
  if [ "$RELEASE_MODE" -eq 1 ]; then
    DEV_ID="$( (security find-identity -v -p codesigning 2>/dev/null || true) | awk -F'"' '/Developer ID Application:/ {print $2; exit}' )"
    if [ -n "$DEV_ID" ]; then
      SIGN_ID="$DEV_ID"
      SIGN_ARGS+=(--options runtime --timestamp)
    else
      SIGN_ID="-"
    fi
  else
    SIGN_ID="-"
  fi
elif [[ "$SIGN_ID" == "Developer ID Application:"* ]]; then
  SIGN_ARGS+=(--options runtime --timestamp)
fi

if [ "$DO_NOTARIZE" -eq 1 ] && [[ "$SIGN_ID" != "Developer ID Application:"* ]]; then
  echo "Error: Notarization requires a 'Developer ID Application' signing identity (found: $SIGN_ID)." >&2
  exit 1
fi

if [ "$RELEASE_MODE" -eq 1 ]; then
  if ! grep -q '^-----BEGIN PUBLIC KEY-----$' "$REPO_DIR/resources/upload_recipient_pub.pem"; then
    echo "Error: resources/upload_recipient_pub.pem is not configured with a release RSA public key." >&2
    echo "Generate an offline RSA-3072/4096 keypair in ~/.config/patchcraft/log-keys/ and install the public SPKI PEM before releasing." >&2
    exit 1
  fi
  RES_PUB_HASH="$(awk '/^-----BEGIN PUBLIC KEY-----$/,/^-----END PUBLIC KEY-----$/' "$REPO_DIR/resources/upload_recipient_pub.pem" | shasum -a 256 | awk '{print $1}')"
  CLI_PUB_HASH="$(awk '/^-----BEGIN PUBLIC KEY-----$/,/^-----END PUBLIC KEY-----$/' "$REPO_DIR/collector/Collect-PatchCraft-Diagnostics.command" | shasum -a 256 | awk '{print $1}')"
  if [ "$RES_PUB_HASH" != "$CLI_PUB_HASH" ]; then
    echo "Error: Embedded public key in collector/Collect-PatchCraft-Diagnostics.command does not match resources/upload_recipient_pub.pem." >&2
    exit 1
  fi
  CLI_VER="$(awk -F'"' '/^SCRIPT_VERSION="/ {print $2; exit}' "$REPO_DIR/collector/Collect-PatchCraft-Diagnostics.command")"
  APP_VER="$(awk -F'"' '/kPCDUploadClientVersion = @"/ {print $2; exit}' "$REPO_DIR/src/PCDUploadConfig.h")"
  if [ "$CLI_VER" != "$VERSION" ] || [ "$APP_VER" != "$VERSION" ]; then
    echo "Error: Version mismatch (build-app.sh=$VERSION, collector=$CLI_VER, PCDUploadConfig.h=$APP_VER)." >&2
    exit 1
  fi
fi

notarize_file() {
  local file_path="$1"
  local label="$2"
  echo "Submitting $label to Apple notarization service (profile: $NOTARY_PROFILE)..."
  xcrun notarytool submit "$file_path" --keychain-profile "$NOTARY_PROFILE" --wait
}

rm -rf "$BUILD_DIR" "$APP_BUNDLE"
mkdir -p "$BUILD_DIR" "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

SRCS=(
  "$REPO_DIR/src/main.m"
  "$REPO_DIR/src/PCDDiagnosticsRunner.m"
  "$REPO_DIR/src/PCDEnvelopeEncryptor.m"
  "$REPO_DIR/src/PCDUploadClient.m"
  "$REPO_DIR/src/PCDSendLogsSheetController.m"
  "$REPO_DIR/src/PCDHealthAuditSheetController.m"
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
  -framework Security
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
clang -fobjc-arc -O2 -Wall -Wextra -Werror -isysroot "$SDK_PATH" -framework Cocoa \
  "$REPO_DIR/scripts/gen_icon.m" -o "$BUILD_DIR/gen_icon"
"$BUILD_DIR/gen_icon" "$BUILD_DIR/AppIcon.iconset"
iconutil -c icns "$BUILD_DIR/AppIcon.iconset" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

echo "Assembling app resources..."
sed -e "s/__VERSION__/$VERSION/g" -e "s/__BUILD__/$BUILD_NUM/g" \
  "$REPO_DIR/resources/Info.plist" > "$APP_BUNDLE/Contents/Info.plist"
chmod 644 "$APP_BUNDLE/Contents/Info.plist"
install -m 0755 "$REPO_DIR/collector/Collect-PatchCraft-Diagnostics.command" \
  "$APP_BUNDLE/Contents/Resources/Collect-PatchCraft-Diagnostics.command"
install -m 0755 "$REPO_DIR/tools/triage_bundle.py" \
  "$APP_BUNDLE/Contents/Resources/triage_bundle.py"
install -m 0644 "$REPO_DIR/resources/upload_recipient_pub.pem" "$APP_BUNDLE/Contents/Resources/upload_recipient_pub.pem"
install -m 0644 "$REPO_DIR/LICENSE" "$APP_BUNDLE/Contents/Resources/LICENSE"
install -m 0644 "$REPO_DIR/THIRD-PARTY-NOTICES.txt" "$APP_BUNDLE/Contents/Resources/THIRD-PARTY-NOTICES.txt"

# Strip any Finder/quarantine extended attributes before signing
xattr -cr "$APP_BUNDLE"

echo "Code signing ($SIGN_ID)..."
codesign "${SIGN_ARGS[@]}" --sign "$SIGN_ID" "$APP_BUNDLE"

echo "Verifying Universal2 architectures and signature..."
lipo -archs "$APP_BUNDLE/Contents/MacOS/$BIN_NAME"
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

if [ "$DO_NOTARIZE" -eq 1 ]; then
  NOTARY_ZIP="$BUILD_DIR/PatchCraftDiagnostics-notary.zip"
  rm -f "$NOTARY_ZIP"
  ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$NOTARY_ZIP"
  notarize_file "$NOTARY_ZIP" "${APP_NAME}.app"
  xcrun stapler staple "$APP_BUNDLE"
  xcrun stapler validate "$APP_BUNDLE"
  spctl -a -vvv -t exec "$APP_BUNDLE"
fi

ARTIFACTS=()
if [ "$MAKE_ZIP" -eq 1 ]; then
  ZIP_PATH="$DIST_DIR/PatchCraft-Diagnostics-${VERSION}-universal2.zip"
  rm -f "$ZIP_PATH"
  ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
  ARTIFACTS+=("$(basename "$ZIP_PATH")")
  echo "Created $ZIP_PATH"
fi

if [ "$MAKE_DMG" -eq 1 ]; then
  DMG_NAME="PatchCraft-Diagnostics-${VERSION}-universal2.dmg"
  DMG_PATH="$DIST_DIR/$DMG_NAME"
  DMG_STAGE="$BUILD_DIR/dmg_stage"
  rm -rf "$DMG_STAGE" "$DMG_PATH"
  mkdir -p "$DMG_STAGE"
  ditto "$APP_BUNDLE" "$DMG_STAGE/${APP_NAME}.app"
  ln -s /Applications "$DMG_STAGE/Applications"
  hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$DMG_STAGE" \
    -ov \
    -format UDZO \
    "$DMG_PATH"
  if [[ "$SIGN_ID" == "Developer ID Application:"* ]]; then
    codesign --force --sign "$SIGN_ID" --timestamp "$DMG_PATH"
    codesign --verify --verbose=2 "$DMG_PATH"
  fi
  if [ "$DO_NOTARIZE" -eq 1 ]; then
    notarize_file "$DMG_PATH" "$DMG_NAME"
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
    spctl -a -vvv -t open --context context:primary-signature "$DMG_PATH"
  fi
  ARTIFACTS+=("$DMG_NAME")
  echo "Created $DMG_PATH"
fi

if [ "${#ARTIFACTS[@]}" -gt 0 ]; then
  install -m 0755 "$REPO_DIR/collector/Collect-PatchCraft-Diagnostics.command" \
    "$DIST_DIR/Collect-PatchCraft-Diagnostics.command"
  ARTIFACTS+=("Collect-PatchCraft-Diagnostics.command")
  (
    cd "$DIST_DIR"
    shasum -a 256 "${ARTIFACTS[@]}" > SHA256SUMS.txt
    cat SHA256SUMS.txt
  )
fi

echo "Built: $APP_BUNDLE (v${VERSION} build ${BUILD_NUM})"
