#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILT_APP="$ROOT_DIR/build/Typora Widget.app"
INSTALL_APP="/Applications/Typora Widget.app"
OLD_APP="/Applications/Typora 灵感.app"
BUILT_PLUGIN="$BUILT_APP/Contents/PlugIns/TyporaInspirationWidget.appex"
INSTALL_PLUGIN="$INSTALL_APP/Contents/PlugIns/TyporaInspirationWidget.appex"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
AGENT_LABEL="com.dannidan.typora-inspiration"
AGENT_PLIST="$HOME/Library/LaunchAgents/$AGENT_LABEL.plist"

if [[ ! -d "$BUILT_APP" ]]; then
  "$ROOT_DIR/build.sh"
fi

osascript -e 'quit app "Typora Widget"' >/dev/null 2>&1 || true
launchctl bootout "gui/$UID/$AGENT_LABEL" >/dev/null 2>&1 || true

rm -rf "$INSTALL_APP"
ditto "$BUILT_APP" "$INSTALL_APP"
xattr -dr com.apple.quarantine "$INSTALL_APP" 2>/dev/null || true
xattr -cr "$INSTALL_APP"
codesign --verify --deep --strict "$INSTALL_APP"

if [[ -d "$OLD_APP" ]]; then
  TRASH_DIR="$HOME/.Trash"
  mkdir -p "$TRASH_DIR"
  mv "$OLD_APP" "$TRASH_DIR/Typora 灵感.app.old-$(date +%Y%m%d-%H%M%S)"
fi

"$LSREGISTER" -u "$OLD_APP" >/dev/null 2>&1 || true
"$LSREGISTER" -f "$INSTALL_APP"
"$LSREGISTER" -u "$BUILT_APP" >/dev/null 2>&1 || true
pluginkit -r "$BUILT_PLUGIN" >/dev/null 2>&1 || true
pluginkit -a "$INSTALL_PLUGIN"

# 只在没有设置过时才写默认同步目录：之前用 `-iname 'markdown*' -print -quit`
# 会随机命中 markdown_PDF，把用户已经选好的目录覆盖掉。
if ! defaults read com.dannidan.typora-inspiration preferredFolderPath >/dev/null 2>&1; then
  MARKDOWN_DIR="$HOME/Desktop/markdown"
  if [[ ! -d "$MARKDOWN_DIR" ]]; then
    MARKDOWN_DIR="$(find "$HOME/Desktop" -maxdepth 1 -type d -iname 'markdown*' -print -quit 2>/dev/null || true)"
  fi
  if [[ -n "$MARKDOWN_DIR" ]]; then
    defaults write com.dannidan.typora-inspiration preferredFolderPath "$MARKDOWN_DIR"
  fi
fi

# 已经选过同步目录时直接沿用，绝不让 write_cache 走「桌面猜 markdown*」那条路：
# 它扫不到会写出空缓存，等于把用户现有的列表清空（2026-12-06 就是被这么清成两条的）。
if [[ -z "${MARKDOWN_DIR:-}" ]]; then
  # 注意用 plutil 而不是 defaults read：后者会把中文路径打成 \uXXXX 转义，-d 判定必然失败
  MARKDOWN_DIR="$(plutil -extract preferredFolderPath raw "$HOME/Library/Preferences/com.dannidan.typora-inspiration.plist" 2>/dev/null || true)"
fi

CACHE_WRITER="$(mktemp /tmp/typora-cache-writer.XXXXXX)"
# write_cache 里用 MDItemCreateWithURL / MDItemCopyAttribute 读 Spotlight 的
# kMDItemLastUsedDate，必须显式链 CoreServices（-framework Foundation 不够）。
swiftc -parse-as-library -swift-version 5 -framework Foundation -framework CoreServices \
  "$ROOT_DIR/Sources/Shared.swift" \
  "$ROOT_DIR/Scripts/write_cache.swift" \
  -o "$CACHE_WRITER"
if [[ -n "${MARKDOWN_DIR:-}" && -d "$MARKDOWN_DIR" ]]; then
  "$CACHE_WRITER" "$MARKDOWN_DIR"
else
  echo "skip cache rewrite: no valid sync folder"
fi
rm -f "$CACHE_WRITER"

# 开机自启：FSEvents 监听和菜单栏都靠这个后台宿主活着
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$AGENT_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$AGENT_LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/open</string>
        <string>-b</string>
        <string>com.dannidan.typora-inspiration</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>StandardOutPath</key>
    <string>$HOME/Library/Logs/typora-widget.log</string>
    <key>StandardErrorPath</key>
    <string>$HOME/Library/Logs/typora-widget.log</string>
</dict>
</plist>
PLIST

launchctl bootstrap "gui/$UID" "$AGENT_PLIST" >/dev/null 2>&1 || true
open "$INSTALL_APP"

if [[ -d "$BUILT_APP" ]]; then
  TRASH_DIR="$HOME/.Trash"
  mkdir -p "$TRASH_DIR"
  mv "$BUILT_APP" "$TRASH_DIR/Typora Widget.build.app.old-$(date +%Y%m%d-%H%M%S)"
fi

echo "Installed: $INSTALL_APP"
echo "LaunchAgent: $AGENT_PLIST"
