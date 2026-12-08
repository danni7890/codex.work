#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$ROOT_DIR/build"
STAGING_DIR="$(mktemp -d /tmp/typora-widget-build.XXXXXX)"
APP_PATH="$STAGING_DIR/Typora Widget.app"
SDK="${SDK:-$(xcrun --show-sdk-path)}"
ARCH="${ARCH:-$(uname -m)}"
TARGET="$ARCH-apple-macosx14.0"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

mkdir -p "$ROOT_DIR/Resources"

echo "1/4  Assembling app bundle"
mkdir -p \
  "$APP_PATH/Contents/MacOS" \
  "$APP_PATH/Contents/Resources" \
  "$APP_PATH/Contents/PlugIns/TyporaInspirationWidget.appex/Contents/MacOS"

cp "$ROOT_DIR/Resources/HostInfo.plist" "$APP_PATH/Contents/Info.plist"
cp "$ROOT_DIR/Resources/WidgetInfo.plist" \
  "$APP_PATH/Contents/PlugIns/TyporaInspirationWidget.appex/Contents/Info.plist"

if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
  cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_PATH/Contents/Resources/AppIcon.icns"
else
  echo "warn: 找不到 Resources/AppIcon.icns，App 会退回通用图标" >&2
fi

echo "2/4  Compiling widget extension"
swiftc \
  -parse-as-library \
  -emit-executable \
  -module-name TyporaInspirationWidget \
  -swift-version 5 \
  -O \
  -application-extension \
  -target "$TARGET" \
  -sdk "$SDK" \
  -framework SwiftUI \
  -framework WidgetKit \
  -framework AppIntents \
  -Xlinker -e -Xlinker _NSExtensionMain \
  "$ROOT_DIR/Sources/Shared.swift" \
  "$ROOT_DIR/Sources/TyporaWidget.swift" \
  -o "$APP_PATH/Contents/PlugIns/TyporaInspirationWidget.appex/Contents/MacOS/TyporaInspirationWidget"

echo "3/4  Compiling companion app"
swiftc \
  -parse-as-library \
  -emit-executable \
  -module-name TyporaInspiration \
  -swift-version 5 \
  -O \
  -target "$TARGET" \
  -sdk "$SDK" \
  -framework SwiftUI \
  -framework AppKit \
  -framework WidgetKit \
  "$ROOT_DIR/Sources/Shared.swift" \
  "$ROOT_DIR/Sources/FolderWatcher.swift" \
  "$ROOT_DIR/Sources/MenuBar.swift" \
  "$ROOT_DIR/Sources/TyporaWidgetHostApp.swift" \
  -o "$APP_PATH/Contents/MacOS/TyporaInspiration"

echo "4/4  Signing bundles"
xattr -cr "$APP_PATH"

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  SIGN_FLAGS=(--force --sign - --timestamp=none)
else
  SIGN_FLAGS=(--force --sign "$SIGN_IDENTITY" --options runtime --timestamp)
fi

codesign "${SIGN_FLAGS[@]}" \
  --entitlements "$ROOT_DIR/Resources/Widget.entitlements" \
  --identifier "com.dannidan.typora-inspiration.widget" \
  "$APP_PATH/Contents/PlugIns/TyporaInspirationWidget.appex"

xattr -cr "$APP_PATH"

codesign "${SIGN_FLAGS[@]}" \
  --identifier "com.dannidan.typora-inspiration" \
  "$APP_PATH"

xattr -cr "$APP_PATH"
codesign --verify --deep --strict "$APP_PATH"

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"
ditto "$APP_PATH" "$BUILD_DIR/Typora Widget.app"
xattr -cr "$BUILD_DIR/Typora Widget.app"
rm -rf "$STAGING_DIR"

echo "Built: $BUILD_DIR/Typora Widget.app"
