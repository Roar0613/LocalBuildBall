#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

APP_NAME="LocalBuildBall"
BUNDLE_ID="com.localbuildagent.ball"
ENTITLEMENTS="$ROOT/LocalBuildBallApp/entitlements.plist"
BUILD_DIR="$ROOT/build"
PRODUCT_APP="$BUILD_DIR/Products/$APP_NAME.app"
OUT_IPA="$ROOT/$APP_NAME.ipa"

if [[ "$(uname)" != "Darwin" ]]; then
  echo "ERROR: iOS arm64 build requires macOS + Xcode (or GitHub Actions macos-latest)." >&2
  exit 1
fi

if ! command -v ldid >/dev/null 2>&1; then
  echo "ERROR: ldid not found. Install with: brew install ldid" >&2
  exit 1
fi

echo "==> Building $APP_NAME ($BUNDLE_ID) for iphoneos arm64"
xcodebuild \
  -project "$ROOT/$APP_NAME.xcodeproj" \
  -target "$APP_NAME" \
  -configuration Release \
  -sdk iphoneos \
  -arch arm64 \
  CONFIGURATION_BUILD_DIR="$BUILD_DIR/Products" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  EXPANDED_CODE_SIGN_IDENTITY="" \
  build

echo "==> Building capture-helper (root screen capture)"
HELPER_SRC="$ROOT/CaptureHelper/capture-helper.m"
HELPER_BIN="$BUILD_DIR/Products/capture-helper"
mkdir -p "$BUILD_DIR/Products"
xcrun -sdk iphoneos clang \
  -arch arm64 \
  -miphoneos-version-min=14.0 \
  -fobjc-arc \
  -framework Foundation \
  -framework UIKit \
  -framework CoreGraphics \
  -framework ImageIO \
  "$HELPER_SRC" \
  -o "$HELPER_BIN"
ldid -S"$ENTITLEMENTS" "$HELPER_BIN"
cp "$HELPER_BIN" "$PRODUCT_APP/capture-helper"

echo "==> Pseudo-signing with ldid + entitlements"
ldid -S"$ENTITLEMENTS" "$PRODUCT_APP"

echo "==> Packaging $OUT_IPA"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/Payload"
cp -R "$PRODUCT_APP" "$STAGE/Payload/"
(cd "$STAGE" && zip -qry "$OUT_IPA" Payload)

echo "==> Done: $OUT_IPA ($(du -h "$OUT_IPA" | cut -f1))"
echo "Drag $OUT_IPA into TrollStore to install."
