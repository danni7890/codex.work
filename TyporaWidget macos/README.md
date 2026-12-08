# Typora Widget

为 macOS 通知中心和桌面制作的原生 Typora 小组件。

## 功能

- 后台宿主，不显示 Dock 图标，也没有独立主窗口；菜单栏有一个常驻图标
- **三种视图**：最近文件 / 最近文件夹 / 组合，在菜单栏图标里切换（不依赖 AppIntent，所以不需要 Xcode 的 Intents 元数据）
- 文件和一级子文件夹按真实最新使用时间混排（取小组件点击、Spotlight 最近打开时间、文件修改时间的最大值）
- 自动排除同步根目录自身，深层子目录与子文件的活动统一归集到所属一级子文件夹，避免碎目录占满列表
- 点击行打开文件或所选文件夹
- 每行右侧的文件夹按钮 = 在访达中定位这个文件（WidgetKit 不收右键菜单，右键会被系统拿去移除/编辑小组件）
- 右上角小按钮新建 Markdown 文件，默认落在同步文件夹
- **FSEvents + Spotlight 实时同步**：Typora 存盘或在访达/桌面双击打开文件与文件夹，1～3 秒内小组件自动更新（过滤 `.DS_Store`、`.git`、`node_modules` 等噪音，空闲 0% CPU）
- timeline 平时靠宿主 App 事件驱动调用 `WidgetCenter.reloadTimelines(ofKind:)`，非空时 1 小时兜底、空数据时 60 秒自愈
- 菜单栏菜单：立即刷新 / 在访达中打开同步文件夹 / 重新选择同步文件夹 / 新建文件 / 打开 Typora / 开机自动启动
- 登录时由 LaunchAgent 通过 `open -b` 拉起（直接跑二进制会绕过 LaunchServices 去重，结果两个菜单栏图标）

## 环境要求

- macOS 14 或更高版本
- 当前构建目标为 Apple Silicon（arm64）
- 完整 Xcode 不是必需的，但需要 macOS Command Line Tools

检查开发工具：

```bash
xcode-select -p
swiftc --version
```

## 本地安装

在项目目录中运行：

```bash
./install.sh
```

安装脚本会编译、签名并覆盖安装到：

```text
/Applications/Typora Widget.app
```

安装后按 `Fn + N` 打开通知中心，点击“编辑小组件”，搜索“Typora”，然后拖入需要的小组件。

## 重新构建

只编译，不安装：

```bash
./build.sh
```

构建结果：

```text
build/Typora Widget.app
```

## 打包 DMG

项目提供了完整打包脚本：

```bash
./build_dmg.sh
```

脚本会自动完成这些操作：

1. 编译最新的 App 和 WidgetKit 扩展
2. 对扩展、辅助工具和主 App 签名
3. 创建 DMG 临时目录
4. 放入 `Typora Widget.app`
5. 添加可拖放安装的 `Applications` 快捷方式
6. 生成压缩 DMG
7. 使用 `hdiutil verify` 校验 DMG

生成结果：

```text
dist/Typora Widget.dmg
```

打开 DMG 后，把 `Typora Widget.app` 拖到 `Applications` 文件夹即可完成安装。

### 手动打包

如果需要自己控制打包流程，可以执行：

```bash
./build.sh

DMG_STAGE="$(mktemp -d)"
ditto "build/Typora Widget.app" "$DMG_STAGE/Typora Widget.app"
ln -s /Applications "$DMG_STAGE/Applications"

mkdir -p dist
hdiutil create \
  -volname "Typora Widget" \
  -srcfolder "$DMG_STAGE" \
  -fs HFS+ \
  -format UDZO \
  -ov \
  "dist/Typora Widget.dmg"

hdiutil verify "dist/Typora Widget.dmg"
```

`UDZO` 是只读压缩格式，适合通过网站、网盘或邮件分享。

## 使用 Developer ID 签名

默认构建使用本机临时签名，适合在当前 Mac 上开发和测试。把 App 发给其他用户时，建议使用 Apple Developer ID 签名并进行公证。

查看可用签名身份：

```bash
security find-identity -v -p codesigning
```

使用指定身份构建 DMG：

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build_dmg.sh
```

构建脚本会对以下对象使用指定身份签名：

- 主 App
- WidgetKit 扩展
- 文件夹同步辅助程序
- 最终 DMG

## 公证 DMG

先保存一次公证凭据：

```bash
xcrun notarytool store-credentials "typora-widget-notary" \
  --apple-id "your@email.com" \
  --team-id "YOUR_TEAM_ID" \
  --password "APP_SPECIFIC_PASSWORD"
```

提交并等待公证：

```bash
xcrun notarytool submit "dist/Typora Widget.dmg" \
  --keychain-profile "typora-widget-notary" \
  --wait
```

公证成功后，把票据附加到 DMG：

```bash
xcrun stapler staple "dist/Typora Widget.dmg"
xcrun stapler validate "dist/Typora Widget.dmg"
```

## 签名说明

`SIGN_IDENTITY=-` 或不设置 `SIGN_IDENTITY` 时，脚本使用临时签名：

```bash
./build_dmg.sh
```

临时签名适合当前电脑使用。未经 Developer ID 签名和公证的 DMG 在另一台 Mac 上可能被 Gatekeeper 拦截。

## 项目结构

```text
Sources/
  Shared.swift                  数据缓存、访问历史、深链
  TyporaWidget.swift            WidgetKit 小组件界面（显示模式由菜单栏写 mode.txt 驱动）
  FolderWatcher.swift           FSEvents 监听 + 事件去抖
  MenuBar.swift                 菜单栏入口、开机自启、调度协调
  TyporaWidgetHostApp.swift     后台宿主与文件操作
Scripts/
  write_cache.swift             安装时生成初始缓存（只扫同步目录）
Resources/
  HostInfo.plist                宿主 App 配置
  WidgetInfo.plist              Widget 扩展配置
build.sh                        编译与签名
build_dmg.sh                    生成 DMG
install.sh                      安装到 /Applications
```
