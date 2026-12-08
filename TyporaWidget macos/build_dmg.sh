#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_PATH="$ROOT_DIR/build/Typora Widget.app"
DIST_DIR="$ROOT_DIR/dist"
DMG_PATH="$DIST_DIR/Typora Widget.dmg"
STAGING_DIR="$(mktemp -d /tmp/typora-widget-dmg.XXXXXX)"

cleanup() {
  rm -rf "$STAGING_DIR"
}
trap cleanup EXIT

"$ROOT_DIR/build.sh"

mkdir -p "$DIST_DIR"
ditto "$APP_PATH" "$STAGING_DIR/Typora Widget.app"
xattr -cr "$STAGING_DIR/Typora Widget.app"
ln -s /Applications "$STAGING_DIR/Applications"

hdiutil create \
  -volname "Typora Widget" \
  -srcfolder "$STAGING_DIR" \
  -fs HFS+ \
  -format UDZO \
  -ov \
  "$DMG_PATH"

if [[ "${SIGN_IDENTITY:--}" != "-" ]]; then
  codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DMG_PATH"
fi

hdiutil verify "$DMG_PATH"
echo "DMG: $DMG_PATH"
