import AppKit
import WidgetKit

/// 开机自启：用 LaunchAgent 拉起后台宿主，这样 FSEvents 监听才有人守着。
/// KeepAlive 故意不开——否则菜单里的「退出」会被 launchd 立刻拉回来。
enum LaunchAgent {
    static let label = "com.dannidan.typora-inspiration"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    static func enable() {
        // 用 `open -b` 而不是直接跑二进制：直接跑会绕过 LaunchServices 的去重，
        // 结果 launchd 的实例和 `open` 的实例各占一个菜单栏图标。
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(label)</string>
            <key>ProgramArguments</key>
            <array>
                <string>/usr/bin/open</string>
                <string>-b</string>
                <string>\(Bundle.main.bundleIdentifier ?? label)</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>ProcessType</key>
            <string>Interactive</string>
            <key>StandardOutPath</key>
            <string>\(logURL.path)</string>
            <key>StandardErrorPath</key>
            <string>\(logURL.path)</string>
        </dict>
        </plist>
        """

        do {
            try FileManager.default.createDirectory(
                at: plistURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try plist.write(to: plistURL, atomically: true, encoding: .utf8)
        } catch {
            return
        }

        // 已经在跑的话 bootstrap 会报 5，直接忽略——反正进程还在。
        _ = launchctl(["bootstrap", "gui/\(getuid())", plistURL.path])
    }

    static func disable() {
        _ = launchctl(["bootout", "gui/\(getuid())/\(label)"])
        try? FileManager.default.removeItem(at: plistURL)
    }

    private static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/typora-widget.log")
    }

    @discardableResult
    private static func launchctl(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }
}

/// 菜单栏入口。WidgetKit 不给右键菜单，能真正右键的地方只有这儿。
@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    private let coordinator: HostCoordinator
    private let statusItem: NSStatusItem
    private let menu = NSMenu()

    private let folderItem = NSMenuItem(title: "同步文件夹：—", action: nil, keyEquivalent: "")
    private lazy var displayModeItem = NSMenuItem(title: "显示内容", action: nil, keyEquivalent: "")
    private lazy var autoStartItem = NSMenuItem(
        title: "开机自动启动",
        action: #selector(toggleAutoStart),
        keyEquivalent: ""
    )

    init(coordinator: HostCoordinator) {
        self.coordinator = coordinator
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
    }

    func install() {
        if let button = statusItem.button {
            let image = NSImage(
                systemSymbolName: "square.and.pencil",
                accessibilityDescription: "Typora Widget"
            )
            image?.isTemplate = true
            button.image = image
            button.toolTip = "Typora Widget"
        }
        menu.delegate = self
        buildMenu()
        statusItem.menu = menu
    }

    private func buildMenu() {
        let header = NSMenuItem(title: "Typora Widget", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        folderItem.isEnabled = false
        menu.addItem(folderItem)
        menu.addItem(.separator())

        let modeMenu = NSMenu()
        for mode in WidgetDisplayMode.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(selectMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            modeMenu.addItem(item)
        }
        displayModeItem.submenu = modeMenu
        menu.addItem(displayModeItem)
        menu.addItem(.separator())

        add("立即刷新", #selector(refresh), "r")
        add("在访达中打开同步文件夹", #selector(revealFolder), "")
        add("重新选择同步文件夹…", #selector(chooseFolder), "")
        menu.addItem(.separator())

        add("新建 Markdown 文件…", #selector(newFile), "n")
        add("打开 Typora", #selector(openTypora), "")
        menu.addItem(.separator())

        autoStartItem.target = self
        menu.addItem(autoStartItem)
        menu.addItem(.separator())

        add("退出 Typora Widget", #selector(quit), "q")
    }

    private func add(_ title: String, _ selector: Selector, _ key: String) {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
    }

    func menuWillOpen(_ menu: NSMenu) {
        let folder = HostFolderAccess.currentFolder ?? HostRecentFolders.defaultURL
        folderItem.title = "同步文件夹：\(folder?.lastPathComponent ?? "未选择")"
        folderItem.toolTip = folder?.path
        autoStartItem.state = LaunchAgent.isEnabled ? .on : .off

        let current = WidgetDataStore.readHostMode()
        for item in displayModeItem.submenu?.items ?? [] {
            item.state = (item.representedObject as? String) == current.rawValue ? .on : .off
        }
    }

    @objc private func selectMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = WidgetDisplayMode(rawValue: raw) else { return }
        WidgetDataStore.writeHostMode(mode)
        WidgetDataStore.writeHostPage(0)
        WidgetCenter.shared.reloadTimelines(ofKind: "TyporaWidget")
    }

    @objc private func refresh() {
        coordinator.refreshNow()
    }

    @objc private func revealFolder() {
        coordinator.revealSyncFolder()
    }

    @objc private func chooseFolder() {
        coordinator.chooseSyncFolder()
    }

    @objc private func newFile() {
        NSApp.activate(ignoringOtherApps: true)
        Task { @MainActor in
            let preferred = await HostRecentFolders.preferredFolder()
            HostNotes.presentNewFilePanel(preferredFolder: preferred)
        }
    }

    @objc private func openTypora() {
        HostNotes.openTypora()
    }

    @objc private func toggleAutoStart() {
        if LaunchAgent.isEnabled {
            LaunchAgent.disable()
        } else {
            LaunchAgent.enable()
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

/// 把 FSEvents、菜单栏、缓存刷新串起来。
@MainActor
final class HostCoordinator {
    static let shared = HostCoordinator()

    private lazy var watcher = FolderWatcher { [weak self] in
        Task { @MainActor in self?.handleFileSystemChange() }
    }
    /// FSEvents 看不到"打开"这个动作，靠 Spotlight 的 kMDItemLastUsedDate 补。
    private lazy var spotlightWatcher = SpotlightWatcher { [weak self] in
        Task { @MainActor in self?.handleSpotlightChange() }
    }
    private lazy var statusBar = StatusBarController(coordinator: self)
    private var started = false
    private var appObservers: [NSObjectProtocol] = []
    private var appSwitchPending: Task<Void, Never>?

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        statusBar.install()
        observeAppSwitches()
        // 启动时不再无条件 reloadAllTimelines：紧接着的 refreshIfStale 会自己算签名推一次，
        // 两次连着推只是白扣一份重画预算。
        Task {
            await HostDataCache.shared.refreshIfStale(minInterval: 20, spotlight: spotlightWatcher.snapshot())
            updateWatchPaths()
        }
    }

    func handleFileSystemChange() {
        let snapshot = spotlightWatcher.snapshot()
        Task {
            await HostDataCache.shared.refresh(spotlight: snapshot)
            updateWatchPaths()
        }
    }

    /// Spotlight 报有新条目被打开（访达双击、Typora 打开）。
    func handleSpotlightChange() {
        let snapshot = spotlightWatcher.snapshot()
        Task {
            await HostDataCache.shared.refresh(spotlight: snapshot)
        }
    }

    func refreshNow() {
        let snapshot = spotlightWatcher.snapshot()
        Task {
            await HostDataCache.shared.refresh(spotlight: snapshot)
            updateWatchPaths()
        }
    }

    /// 双保险：访达 / Typora 被激活或失焦时，1 秒后再补刷一次。
    /// Spotlight 的 kMDItemLastUsedDate 有时要几秒才落盘，光靠查询通知会慢半拍。
    private func observeAppSwitches() {
        guard appObservers.isEmpty else { return }

        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didDeactivateApplicationNotification
        ]

        for name in names {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard
                    let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                    let bundle = app.bundleIdentifier,
                    bundle == "com.apple.finder" || bundle == "abnerworks.Typora"
                else {
                    return
                }
                Task { @MainActor in self?.scheduleAppSwitchRefresh() }
            }
            appObservers.append(observer)
        }
    }

    private func scheduleAppSwitchRefresh() {
        appSwitchPending?.cancel()
        appSwitchPending = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            appSwitchPending = nil
            let snapshot = spotlightWatcher.snapshot()
            await HostDataCache.shared.refresh(spotlight: snapshot)
        }
    }

    func chooseSyncFolder() {
        let current = HostFolderAccess.currentFolder ?? HostRecentFolders.defaultURL
        guard let folder = HostFolderAccess.chooseFolder(defaultFolder: current) else { return }
        UserDefaults.standard.set(folder.path, forKey: "preferredFolderPath")
        watcher.watch(paths: [])
        refreshNow()
    }

    func revealSyncFolder() {
        guard let folder = HostFolderAccess.currentFolder ?? HostRecentFolders.defaultURL else { return }
        NSWorkspace.shared.open(folder)
    }

    private func updateWatchPaths() {
        let root = HostFolderAccess.currentFolder

        var paths: [String] = []
        if let root {
            paths.append(root.path)
        }
        for file in WidgetDataStore.readHostFiles().prefix(16) {
            paths.append(file.folderURL.path)
        }
        for folder in WidgetDataStore.readHostFolders().prefix(16) {
            paths.append(folder.url.path)
        }
        if let preferred = HostRecentFolders.defaultURL {
            paths.append(preferred.path)
        }
        watcher.watch(paths: paths)

        // 打开事件只有 Spotlight 看得到，跟着同步目录一起更新
        spotlightWatcher.watch(root: root)
    }
}
