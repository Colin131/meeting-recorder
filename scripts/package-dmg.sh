#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_ROOT="$ROOT_DIR/build/release"
DERIVED_DATA="$BUILD_ROOT/DerivedData"
DMG_ROOT="$BUILD_ROOT/dmg-root"
OUTPUT_DIR="$ROOT_DIR/dist"
APP_NAME="Meeting Copilot"
PROJECT_PATH="$ROOT_DIR/MeetingRecorder.xcodeproj"
SCHEME="MeetingRecorder"

VERSION="${VERSION:-$(awk -F'"' '/MARKETING_VERSION:/ { print $2; exit }' "$ROOT_DIR/project.yml")}"
SIGN_IDENTITY="${CODE_SIGN_IDENTITY:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
DMG_PATH="$OUTPUT_DIR/IM-Meeting-Copilot-$VERSION.dmg"
CHECKSUM_PATH="$DMG_PATH.sha256"

if [[ -z "$VERSION" ]]; then
    echo "Unable to read MARKETING_VERSION from project.yml" >&2
    exit 1
fi

echo "Packaging Meeting Copilot $VERSION"
echo "Code signing identity: $SIGN_IDENTITY"

rm -rf "$BUILD_ROOT"
mkdir -p "$BUILD_ROOT" "$DMG_ROOT" "$OUTPUT_DIR"

xcodebuild \
    -project "$PROJECT_PATH" \
    -scheme "$SCHEME" \
    -configuration Release \
    -derivedDataPath "$DERIVED_DATA" \
    -destination "generic/platform=macOS" \
    ARCHS="arm64 x86_64" \
    ONLY_ACTIVE_ARCH=NO \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY="$SIGN_IDENTITY" \
    CODE_SIGNING_ALLOWED=YES \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    ENABLE_HARDENED_RUNTIME=YES \
    build

APP_PATH="$DERIVED_DATA/Build/Products/Release/$APP_NAME.app"
if [[ ! -d "$APP_PATH" ]]; then
    echo "Built app not found at $APP_PATH" >&2
    exit 1
fi

codesign --verify --deep --strict --verbose=2 "$APP_PATH"

ditto "$APP_PATH" "$DMG_ROOT/$APP_NAME.app"
ln -s /Applications "$DMG_ROOT/Applications"

rm -f "$DMG_PATH" "$CHECKSUM_PATH"
hdiutil create \
    -volname "$APP_NAME $VERSION" \
    -srcfolder "$DMG_ROOT" \
    -format UDZO \
    -imagekey zlib-level=9 \
    -ov \
    "$DMG_PATH"

hdiutil verify "$DMG_PATH"

if [[ -n "$NOTARY_PROFILE" ]]; then
    xcrun notarytool submit "$DMG_PATH" \
        --keychain-profile "$NOTARY_PROFILE" \
        --wait
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
fi

(
    cd "$OUTPUT_DIR"
    shasum -a 256 "$(basename "$DMG_PATH")" > "$(basename "$CHECKSUM_PATH")"
)

echo
echo "Created:"
echo "  $DMG_PATH"
echo "  $CHECKSUM_PATH"
