# Typora Widget for macOS

为 macOS 14+ 桌面与通知中心打造的轻量级原生 **Typora 最近文件 & 文件夹小组件**。纯 Swift + WidgetKit 编写，无需完整 Xcode，空闲时几乎 0% CPU 占用。

![Typora Widget Preview](./TyporaWidget%20macos/Preview.png)

## 快速下载安装（DMG）

1. 下载最新安装包：[Typora Widget.dmg](./TyporaWidget%20macos/dist/Typora%20Widget.dmg)（点击页面中的 **Download raw file**）。
2. 双击打开 DMG，将 **`Typora Widget.app`** 拖入 **`Applications`** 文件夹。
3. 由于默认安装包采用本机临时签名（ad-hoc），首次打开前若系统提示“已损坏”或无法验证开发者，在终端执行一次：
   ```bash
   xattr -cr "/Applications/Typora Widget.app"
   ```
4. 启动 **Typora Widget**（菜单栏会出现一个小图标，无 Dock 图标），在菜单栏图标中确认/选择你的**同步文件夹**。
5. 右键桌面 → **编辑小组件**（或按 `Fn + N` 打开通知中心），搜索 **Typora**，按需拖入小、中、大尺寸小组件。

## 核心特性

- **三种视图自由切换**：`最近文件` / `最近文件夹` / `最近使用（组合）`，通过菜单栏图标随时切换。
- **实时感知外部打开与保存（零轮询）**：
  - **FSEvents 监听**：仅关注 Markdown/文本文档与目录变更（自动过滤 `.DS_Store`、`.git`、`node_modules` 等噪音），Typora 一存盘即刷新。
  - **Spotlight 实时追踪**：基于常驻 `NSMetadataQuery`（`kMDItemLastUsedDate`）与访达/Typora 窗口切换双保险，在桌面或访达里双击打开文件或文件夹，1～3 秒内小组件自动置顶更新。
- **一级子文件夹自动聚合**：同步根目录自身不占列表，深层子目录与任意子文件（含 PDF/图片等）的打开活动都会自动归集到所属的一级子文件夹，保持小组件干净工整。
- **按真实最新时间排序**：无论是点击小组件、在访达打开，还是在 Typora 编辑保存，谁最新谁就排在最前面。
- **快捷交互**：
  - 点击列表行直接用 Typora 打开文件，或在访达中打开文件夹；
  - 点击行尾文件夹小图标直接在访达中定位该文件；
  - 点击右上角 `+` 号快速在最近目录新建 Markdown 文件；
  - 支持左右边缘翻页，菜单栏支持一键开启**开机自动启动**（LaunchAgent）。

## 从源码构建与安装

环境要求：**macOS 14+**、Apple Silicon（arm64）、macOS Command Line Tools（`xcode-select --install`）。

```bash
cd "TyporaWidget macos"

# 编译、签名并覆盖安装到 /Applications/Typora Widget.app（自动注册开机自启）
./install.sh

# 仅编译，产出 build/Typora Widget.app
./build.sh

# 编译并打包校验 DMG，产出 dist/Typora Widget.dmg
./build_dmg.sh
```

更多签名、公证及详细结构说明，见 [TyporaWidget macos/README.md](./TyporaWidget%20macos/README.md)。
