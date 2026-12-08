import AppKit
import CoreServices
import SwiftUI
import WidgetKit

enum HostNotes {
    static var typoraURL: URL {
        let installed = URL(fileURLWithPath: "/Applications/Typora.app")
        if FileManager.default.fileExists(atPath: installed.path) {
            return installed
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "abnerworks.Typora")
            ?? installed
    }

    static func openTypora() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: typoraURL, configuration: configuration) { _, _ in }
    }

    static func openFile(at path: String) {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            presentError("文件已经不存在：\(path)")
            return
        }

        // 先快速置顶（只碰缓存，不扫盘）把小组件刷新一次，再打开 Typora，
        // 最后才在后台扫盘。以前是先扫盘再开，扫盘慢的时候小组件要等好几秒
        // 才发现"我点过这个文件"，看着就像没刷新。
        Task { @MainActor in
            await HostDataCache.shared.pinFile(url)

            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            // 用带 completionHandler 的重载：在 async 上下文里，同名的 async throws
            // 版本会被优先选中，那就要 try/await，反而拖慢"立刻打开"这一步。
            NSWorkspace.shared.open(
                [url],
                withApplicationAt: typoraURL,
                configuration: configuration
            ) { _, _ in }

            Task {
                await HostDataCache.shared.refresh()
            }
        }
    }

    static func openFolder(at path: String) {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            presentError("文件夹已经不存在：\(path)")
            return
        }
        // 点文件夹行 = 打开这个文件夹本身；「在访达中显示」才是回到父级并选中它。
        Task { @MainActor in
            await HostDataCache.shared.pinFolder(url)
            NSWorkspace.shared.open(url)

            Task {
                await HostDataCache.shared.refresh()
            }
        }
    }

    static func revealInFinder(at path: String) {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            presentError("已经不存在了：\(path)")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])

        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        if !isDirectory {
            HostRecentFolders.remember(url)
        }
    }

    static func presentNewFilePanel(preferredFolder: URL) {
        let panel = NSSavePanel()
        panel.title = "新建 Typora 文件"
        panel.prompt = "创建"
        panel.message = "选择保存位置（已优先显示最近使用的文件夹）"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = defaultFileName
        panel.directoryURL = preferredFolder

        guard panel.runModal() == .OK, let url = panel.url else { return }

        HostRecentFolders.remember(url)
        let content = "# 未命名\n\n"
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            presentError("无法创建文件：\(error.localizedDescription)")
            return
        }

        Task { @MainActor in
            await HostDataCache.shared.pinFile(url)

            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            // 用带 completionHandler 的重载：在 async 上下文里，同名的 async throws
            // 版本会被优先选中，那就要 try/await，反而拖慢"立刻打开"这一步。
            NSWorkspace.shared.open(
                [url],
                withApplicationAt: typoraURL,
                configuration: configuration
            ) { _, _ in }

            Task {
                await HostDataCache.shared.refresh()
            }
        }
    }

    private static var defaultFileName: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MMdd-HHmm"
        return "未命名-\(formatter.string(from: .now)).md"
    }

    private static func presentError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Typora 小组件"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

enum HostRecentFolders {
    private static let defaultKey = "preferredFolderPath"
    static let lastKey = "lastFolderPath"

    static var defaultURL: URL? {
        guard let path = UserDefaults.standard.string(forKey: defaultKey), !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }

    static func remember(_ url: URL) {
        let folder = url.hasDirectoryPath ? url : url.deletingLastPathComponent()
        UserDefaults.standard.set(folder.path, forKey: lastKey)
    }

    static func preferredFolder() async -> URL {
        if let defaultFolder = defaultURL {
            return defaultFolder
        }

        if let markdownFolder = desktopMarkdownFolder() {
            return markdownFolder
        }

        if let lastPath = UserDefaults.standard.string(forKey: lastKey) {
            return URL(fileURLWithPath: lastPath)
        }

        let discovered = await Task.detached(priority: .userInitiated) {
            discoverRecentFolder() ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
        }.value

        remember(discovered)
        return discovered
    }

    private static func desktopMarkdownFolder() -> URL? {
        let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: desktop,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        return contents
            .filter { url in
                guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey]) else { return false }
                return values.isDirectory == true
                    && url.lastPathComponent.lowercased().hasPrefix("markdown")
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .first
    }

    private static func discoverRecentFolder() -> URL? {
        let extensions = [
            "md", "markdown", "mdown", "mkd", "mkdn", "mdwn", "mdtxt", "mdtext", "mmd", "txt", "text"
        ]
        let query = extensions
            .map { "kMDItemFSName == '*.\($0)'c" }
            .joined(separator: " || ")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = [query]

        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return nil
        }

        let data = output.fileHandleForReading.readDataToEndOfFile()
        let paths = String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .map(String.init)

        var newest: (URL, Date)?
        for path in paths {
            guard
                !path.contains("/Library/"),
                !path.contains("/Applications/"),
                !path.contains("/System/")
            else {
                continue
            }

            let url = URL(fileURLWithPath: path)
            guard !url.pathExtension.isEmpty else { continue }
            let modificationDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast

            let folder = url.deletingLastPathComponent()
            if newest == nil || modificationDate > newest!.1 {
                newest = (folder, modificationDate)
            }
        }

        return newest?.0
    }
}

enum HostFolderAccess {
    private static let preferredKey = "preferredFolderPath"

    @MainActor private static var cachedFolder: URL?

    /// 同步根目录。宿主 App 没有开沙盒，普通路径就能读写——不需要 security-scoped
    /// bookmark。之前那套 bookmark 有两个毛病：每次 ad-hoc 重签名就失效，
    /// 失效后还会在后台弹模态面板等用户点。
    @MainActor
    static func folder(defaultFolder: URL? = nil) -> URL? {
        if let cachedFolder {
            if isDirectory(cachedFolder.path) { return cachedFolder }
            Self.cachedFolder = nil
        }

        var candidates: [String] = []
        if let path = UserDefaults.standard.string(forKey: preferredKey), !path.isEmpty {
            candidates.append(path)
        }
        if let path = UserDefaults.standard.string(forKey: HostRecentFolders.lastKey), !path.isEmpty {
            candidates.append(path)
        }
        if let defaultFolder, !defaultFolder.path.isEmpty {
            candidates.append(defaultFolder.path)
        }
        candidates.append(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop").path)
        if let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            candidates.append(documents.path)
        }

        // 记着的目录被改名或挪走时不能默默扫空（之前就是这么只剩两个条目的），
        // 按 记住的 → 上次用的 → 桌面 → 文稿 依次退，选中哪个就写回去自愈。
        guard let path = candidates.first(where: isDirectory) else { return nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        UserDefaults.standard.set(url.path, forKey: preferredKey)
        UserDefaults.standard.set(url.path, forKey: HostRecentFolders.lastKey)
        cachedFolder = url
        return url
    }

    /// 菜单栏「重新选择同步文件夹」走这里。绝不自动弹面板。
    @MainActor
    static func chooseFolder(defaultFolder: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.title = "选择同步文件夹"
        panel.message = "选一个文件夹，Typora 小组件会从这里同步最近的 Markdown 文件。"
        panel.prompt = "使用这个文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = defaultFolder ?? cachedFolder

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return adopt(url)
    }

    @MainActor
    static var currentFolder: URL? {
        cachedFolder ?? folder(defaultFolder: HostRecentFolders.defaultURL)
    }

    @MainActor
    private static func adopt(_ url: URL) -> URL {
        let standardized = url.standardizedFileURL
        UserDefaults.standard.set(standardized.path, forKey: preferredKey)
        cachedFolder = standardized
        return standardized
    }

    private static func isDirectory(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }
}

/// 宿主侧对 reload 做节流：WidgetKit 的刷新预算是按"次"扣的，
/// 边打字边存盘会把预算迅速烧光，之后再推就全被 budgeted 掉。
@MainActor
enum WidgetReloader {
    /// 3 秒防抖冷却。
    ///
    /// 60 秒那个值现在没必要了：签名里带的是"展示顺序"，同一个文件反复存盘
    /// （内容变了但 mtime 排序不变）根本不会改变签名，压根不会多推；
    /// 而用户在访达里点开一个文件夹时顺序是真的变了，3 秒能让小组件立刻跟上。
    static let minimumInterval: TimeInterval = 3

    private static let kind = "TyporaWidget"
    private static var last = Date.distantPast
    private static var lastSignature = ""

    /// 冷却期内攒下来的那次补刷。强制刷新会把它取消 —— 因为强制刷新已经
    /// 把最新内容推上去了，再补一次纯属浪费预算。
    private static var trailing: Task<Void, Never>?

    /// 只在真正调用 reloadTimelines 的时候才更新 last / lastSignature。
    /// 之前一有差异就先把 lastSignature 写掉，结果冷却期内那次被丢弃的刷新
    /// 让签名"看起来已经刷过了"，后面同样内容再也不会触发 —— 这就是点了文件
    /// 却不刷新的主要原因。
    static func request(force: Bool = false, signature: String? = nil) {
        if force {
            trailing?.cancel()
            trailing = nil
            last = .now
            if let signature { lastSignature = signature }
            reload()
            return
        }

        guard let signature else {
            // 没带签名就没法判断内容有没有变，只能走纯冷却。
            guard Date().timeIntervalSince(last) >= minimumInterval else { return }
            last = .now
            reload()
            return
        }

        guard signature != lastSignature else { return }

        let elapsed = Date().timeIntervalSince(last)
        if elapsed >= minimumInterval {
            trailing?.cancel()
            trailing = nil
            last = .now
            lastSignature = signature
            reload()
        } else {
            // 冷却中：不覆写 lastSignature，把这个签名挂到 trailing 上，
            // 等冷却结束后再补刷一次；期间来强制刷新就把它取消。
            scheduleTrailing(signature: signature, after: minimumInterval - elapsed)
        }
    }

    private static func scheduleTrailing(signature: String, after delay: TimeInterval) {
        trailing?.cancel()
        let nanoseconds = UInt64(max(0, delay) * 1_000_000_000)
        trailing = Task { @MainActor in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            trailing = nil
            last = .now
            lastSignature = signature
            reload()
        }
    }

    private static func reload() {
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
    }
}

/// 宿主侧缓存。用 actor 串行化：点击置顶（主线程触发）和 FSEvents 扫盘
/// 以前会同时读 recent.json / access-history.json 再各自写回，后写的把
/// 先写的盖掉，于是"刚点过的文件排到了下面"。现在所有读写都在这条串行队列里。
///
/// 关键点：真正读-改-写的那一段**不含 await**（扫盘也是同步做的），
/// 这样 actor 的隔离就保证了原子性；否则一 await 就重新入队，交错的窗口又回来了。
actor HostDataCache {
    static let shared = HostDataCache()

    private let extensions: Set<String> = [
        "md", "markdown", "mdown", "mkd", "mkdn", "mdwn",
        "mdtxt", "mdtext", "mmd", "txt", "text"
    ]

    /// 同步目录里这些目录一多，扫一遍就够呛，而且它们永远不该出现在小组件里。
    private let ignoredDirNames: Set<String> = [
        "node_modules", "build", "dist", "DerivedData", "venv",
        ".venv", "__pycache__", "Pods", ".git", ".alma-snapshots"
    ]

    private var lastRefresh = Date.distantPast

    private struct WorkspaceScan {
        let files: [DocItem]
        let folders: [DocItem]
    }

    func refreshIfStale(minInterval: TimeInterval, spotlight: [String: Date] = [:]) async {
        guard Date().timeIntervalSince(lastRefresh) >= minInterval else { return }
        let folder = await resolveFolder()
        guard Date().timeIntervalSince(lastRefresh) >= minInterval else { return }
        let signature = performRefresh(authorizedFolder: folder, spotlight: spotlight)
        await MainActor.run { WidgetReloader.request(signature: signature) }
    }

    /// 后台扫盘。差异由 WidgetReloader 的签名比较决定要不要再推一次。
    func refresh(spotlight: [String: Date] = [:]) async {
        let folder = await resolveFolder()
        let signature = performRefresh(authorizedFolder: folder, spotlight: spotlight)
        await MainActor.run { WidgetReloader.request(signature: signature) }
    }

    /// 点击文件的快速路径：只按现有缓存把目标项置顶，不扫盘，立刻推一次。
    func pinFile(_ url: URL) async {
        let folder = await resolveFolder()
        let rootPath = folder?.standardizedFileURL.path
        let target = url.standardizedFileURL

        var files = WidgetDataStore.readHostFiles()
        files.removeAll { $0.url.standardizedFileURL == target }
        if FileManager.default.fileExists(atPath: target.path) {
            files.insert(DocItem.file(url: target, lastUsed: .now), at: 0)
        }
        WidgetDataStore.recordHostAccess(target, kind: .file)

        // 文件所在的子文件夹也算"刚用过"，一起顶上去；同步根目录自身永远不进来。
        var folders = WidgetDataStore.readHostFolders()
        Self.pinFolderEntry(in: &folders, url: target.deletingLastPathComponent(), rootPath: rootPath)

        await writeAndReload(files: files, folders: folders, resetPage: true, force: true)
    }

    /// 点击文件夹的快速路径。文件夹的排序靠点击 / Spotlight 时间，记一次访问就能顶上去。
    func pinFolder(_ url: URL) async {
        let folder = await resolveFolder()
        let rootPath = folder?.standardizedFileURL.path
        let target = url.standardizedFileURL

        WidgetDataStore.recordHostAccess(target, kind: .folder)

        var folders = WidgetDataStore.readHostFolders()
        Self.pinFolderEntry(in: &folders, url: target, rootPath: rootPath)

        await writeAndReload(
            files: WidgetDataStore.readHostFiles(),
            folders: folders,
            resetPage: true,
            force: true
        )
    }

    private func resolveFolder() async -> URL? {
        await MainActor.run {
            HostFolderAccess.folder(defaultFolder: HostRecentFolders.defaultURL)
        }
    }

    /// 写缓存 + 立刻推一次。写发生在 await 之前，所以整段读-改-写仍是原子的。
    private func writeAndReload(
        files: [DocItem],
        folders: [DocItem],
        resetPage: Bool,
        force: Bool
    ) async {
        let cachedFiles = Array(files.prefix(32))
        let cachedFolders = Array(folders.prefix(32))
        WidgetDataStore.writeHostCache(files: cachedFiles, folders: cachedFolders, resetPage: resetPage)
        let signature = Self.signature(files: cachedFiles, folders: cachedFolders)
        await MainActor.run { WidgetReloader.request(force: force, signature: signature) }
    }

    /// 把某个子文件夹顶到第一行（lastUsed = 现在）。同步根目录自己被明确排除 ——
    /// 它一旦进了列表就会靠"最近用过"永久霸榜。
    ///
    /// 深层子目录先归一化到所属的一级子文件夹：列表里只允许出现一级，
    /// 快速路径不能把 Desktop/Projects/SubFolder 这种二级路径写进缓存。
    private static func pinFolderEntry(in folders: inout [DocItem], url: URL, rootPath: String?) {
        guard let rootPath else { return }
        guard let top = topLevelFolder(for: url, under: rootPath) else { return }
        let path = top.path
        guard path != rootPath, isDirectory(path) else { return }

        folders.removeAll { $0.url.standardizedFileURL.path == path }
        folders.insert(DocItem.folder(url: top, lastUsed: .now), at: 0)
        folders.sort { $0.lastUsed > $1.lastUsed }
    }

    /// 同步完成：扫盘 → 写回 → 算签名。整段没有 await。
    private func performRefresh(authorizedFolder: URL?, spotlight: [String: Date]) -> String {
        let existingFiles = WidgetDataStore.readHostFiles()
        let existingFolders = WidgetDataStore.readHostFolders()

        guard let authorizedFolder else {
            // 同步目录暂时解析不出来：绝不拿空列表把用户现有缓存冲掉。
            lastRefresh = .now
            return Self.signature(files: existingFiles, folders: existingFolders)
        }

        let scan = Self.scanWorkspace(
            root: authorizedFolder,
            spotlight: spotlight,
            extensions: extensions,
            ignoredDirNames: ignoredDirNames
        )
        let cachedFiles = Array(scan.files.prefix(32))
        let cachedFolders = Array(scan.folders.prefix(32))
        WidgetDataStore.writeHostCache(files: cachedFiles, folders: cachedFolders, resetPage: false)
        lastRefresh = .now
        return Self.signature(files: cachedFiles, folders: cachedFolders)
    }

    /// 签名 = 文件前 16 条 + 文件夹前 16 条的**展示顺序** + 显示模式。
    ///
    /// 这里绝对不能 .sorted()：顺序本身就是小组件渲染的顺序。之前加了 .sorted()，
    /// 于是"某个文件被顶到第一行"这种变化把签名算成了一模一样，WidgetReloader 判定
    /// "内容没变"直接返回 —— 点了文件却不刷新，就是这么来的。
    private static func signature(files: [DocItem], folders: [DocItem]) -> String {
        let fileKey = files.prefix(16)
            .map { $0.url.standardizedFileURL.path }
            .joined(separator: "|")
        let folderKey = folders.prefix(16)
            .map { $0.url.standardizedFileURL.path }
            .joined(separator: "|")
        let combinedKey = (files + folders)
            .sorted { $0.lastUsed > $1.lastUsed }
            .prefix(16)
            .map(\.id)
            .joined(separator: "|")
        let modeKey = WidgetDataStore.readHostMode().rawValue
        return "m:\(modeKey)|c:[\(combinedKey)]|f:[\(fileKey)]|d:[\(folderKey)]"
    }

    private static func clickDatesByKey() -> [String: Date] {
        var dates: [String: Date] = [:]
        for record in WidgetDataStore.readHostAccessHistory() {
            let key = "\(record.kind.rawValue):\(record.path)"
            if let current = dates[key] {
                dates[key] = max(current, record.date)
            } else {
                dates[key] = record.date
            }
        }
        return dates
    }

    /// Spotlight 的 kMDItemLastUsedDate：实时读取 MDItem 并与常驻查询快照取较新值，
    /// 避免条目之前已在快照里时，NSMetadataQuery 批处理延迟导致读到旧的打开时间。
    private static func spotlightLastUsedDate(for url: URL, snapshot: [String: Date], queryLive: Bool = true) -> Date? {
        let standardized = url.standardizedFileURL
        let snapDate = snapshot[standardized.path]
        guard queryLive else { return snapDate }
        let liveDate: Date?
        if let item = MDItemCreateWithURL(nil, standardized as CFURL) {
            liveDate = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
        } else {
            liveDate = nil
        }
        switch (snapDate, liveDate) {
        case let (a?, b?): return max(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }

    /// 某个路径所属的「一级子文件夹」（同步根目录下的第一段路径）。
    ///
    /// 直接放在根目录下的普通文件返回 nil —— 文件不是文件夹，根目录自己也不是。
    /// 深层路径（Desktop/Projects/SubFolder）统一回溯到 Desktop/Projects。
    private static func topLevelFolder(for url: URL, under rootPath: String) -> URL? {
        let standardized = url.standardizedFileURL.path
        guard standardized.hasPrefix(rootPath + "/") else { return nil }

        let rel = String(standardized.dropFirst(rootPath.count + 1))
        guard let first = rel.split(separator: "/", maxSplits: 1).first, !first.isEmpty else {
            return nil
        }

        // rel 里没有 "/" = 这个路径本身就挂在根目录下：
        // 是目录就返回它自己，是根目录直属的普通文件就返回 nil。
        if !rel.contains("/"), !isDirectory(standardized) {
            return nil
        }

        return URL(fileURLWithPath: rootPath)
            .appendingPathComponent(String(first))
            .standardizedFileURL
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }

    private static func scanWorkspace(
        root: URL,
        spotlight: [String: Date],
        extensions: Set<String>,
        ignoredDirNames: Set<String>
    ) -> WorkspaceScan {
        let rootURL = root.standardizedFileURL
        let rootPath = rootURL.path

        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [
                .isRegularFileKey, .isDirectoryKey, .isPackageKey, .contentModificationDateKey
            ],
            options: []
        ) else {
            return WorkspaceScan(files: [], folders: [])
        }

        var documentURLs: [URL] = []
        var allFileURLs: [URL] = []
        /// 所有非噪音子目录（含深层），只用来读它们的 Spotlight 打开时间。
        var allSubdirURLs: [URL] = []
        /// 只收同步根目录的一级子目录 —— 小组件里只展示这一层。
        var topLevelDirs: [String: URL] = [:]
        var visited = 0

        for case let url as URL in enumerator {
            visited += 1
            if visited > 20_000 { break }

            let name = url.lastPathComponent
            // 隐藏文件/目录 + 噪音目录：整棵子树都不要（.git、node_modules…）
            if name.hasPrefix(".") || ignoredDirNames.contains(name) {
                enumerator.skipDescendants()
                continue
            }

            let values = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .isDirectoryKey, .isPackageKey]
            )

            // .app / .photoslibrary 这类包当成一个不透明整体，别往里钻
            if values?.isPackage == true {
                enumerator.skipDescendants()
                continue
            }

            if values?.isDirectory == true {
                let dirURL = url.standardizedFileURL
                let dirPath = dirURL.path
                // 同步根目录自身不算"子文件夹"
                if dirPath != rootPath, dirPath.hasPrefix(rootPath + "/") {
                    allSubdirURLs.append(dirURL)
                    // 只有直接挂在根目录下的那一层才进列表；更深的只参与时间归集。
                    if dirURL.deletingLastPathComponent().path == rootPath {
                        topLevelDirs[dirPath] = dirURL
                    }
                }
                continue
            }

            guard values?.isRegularFile == true else { continue }
            let fileURL = url.standardizedFileURL
            allFileURLs.append(fileURL)
            if extensions.contains(fileURL.pathExtension.lowercased()) {
                documentURLs.append(fileURL)
            }
        }

        let clickDates = clickDatesByKey()
        let docSet = Set(documentURLs.map(\.path))

        // 文档文件和预算内的普通文件都实时读一次 MDItem，确保刚点开的 PDF/MD 不会因快照未刷新而漏掉。
        var metadataBudget = 1_000
        var resolvedLastUsed: [String: Date] = [:]
        for url in allFileURLs {
            let isDoc = docSet.contains(url.path)
            let canQueryLive = isDoc || metadataBudget > 0
            if !isDoc && canQueryLive { metadataBudget -= 1 }
            if let date = spotlightLastUsedDate(for: url, snapshot: spotlight, queryLive: canQueryLive) {
                resolvedLastUsed[url.path] = date
            }
        }

        // 列表只展示一级子文件夹，所以任何层级的活动都要归集到它所属的一级子文件夹上：
        // Desktop/Projects/SubFolder 被打开、里面的 PDF 被打开、里面的 md 被改，
        // 统统算成 Desktop/Projects "最近活跃"。归集后就再也看不到二级路径了。
        var aggregated: [String: Date] = [:]

        func aggregate(_ url: URL, _ date: Date) {
            guard date > .distantPast else { return }
            guard let top = topLevelFolder(for: url, under: rootPath) else { return }
            guard topLevelDirs[top.path] != nil else { return }
            aggregated[top.path] = max(aggregated[top.path] ?? .distantPast, date)
        }

        // 1) 目录自身被打开 / 被点击（含深层目录）
        var directoryBudget = 500
        for dirURL in allSubdirURLs {
            let canQueryLive = directoryBudget > 0
            if canQueryLive { directoryBudget -= 1 }
            if let openDate = spotlightLastUsedDate(for: dirURL, snapshot: spotlight, queryLive: canQueryLive) {
                aggregate(dirURL, openDate)
            }
            if let clickDate = clickDates["folder:" + dirURL.path] {
                aggregate(dirURL, clickDate)
            }
        }

        // 2) 任意文件的打开时间（含深层、含 PDF/图片）
        for (path, date) in resolvedLastUsed {
            aggregate(URL(fileURLWithPath: path), date)
        }

        var files: [DocItem] = []
        for url in documentURLs {
            let path = url.path
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            let used = resolvedLastUsed[path] ?? .distantPast
            let clicked = clickDates["file:" + path] ?? .distantPast
            files.append(DocItem.file(url: url, lastUsed: max(modified, max(used, clicked))))

            // 3) 文档文件的修改时间与点击时间一并归集
            aggregate(url, modified)
            if let clickDate = clickDates["file:" + path] {
                aggregate(url, clickDate)
            }
        }
        files.sort { $0.lastUsed > $1.lastUsed }

        // 文件夹列表：只有一级子目录，时间用归集出来的最大值。
        var folders: [DocItem] = []
        for (dirPath, dirURL) in topLevelDirs {
            guard let latest = aggregated[dirPath], latest > .distantPast else { continue }
            folders.append(DocItem.folder(url: dirURL, lastUsed: latest))
        }
        folders.sort { $0.lastUsed > $1.lastUsed }

        return WorkspaceScan(files: files, folders: folders)
    }
}

private final class HostAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        HostCoordinator.shared.start()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first, url.scheme == DeepLink.scheme else { return }
        NSApp.activate(ignoringOtherApps: true)

        switch url.host {
        case "new":
            Task {
                let preferred = await HostRecentFolders.preferredFolder()
                await MainActor.run {
                    HostNotes.presentNewFilePanel(preferredFolder: preferred)
                }
            }
        case "open":
            if let path = url.queryValue(for: "path") {
                HostRecentFolders.remember(URL(fileURLWithPath: path))
                HostNotes.openFile(at: path)
            }
        case "folder":
            if let path = url.queryValue(for: "path") {
                HostRecentFolders.remember(URL(fileURLWithPath: path))
                HostNotes.openFolder(at: path)
            }
        case "reveal":
            if let path = url.queryValue(for: "path") {
                HostNotes.revealInFinder(at: path)
            }
        case "app":
            HostNotes.openTypora()
        case "page":
            let delta = Int(url.queryValue(for: "delta") ?? "1") ?? 1
            let next = max(0, WidgetDataStore.readHostPage() + delta)
            WidgetDataStore.writeHostPage(next)
            WidgetCenter.shared.reloadTimelines(ofKind: "TyporaWidget")
            // 翻页不该每次都重扫磁盘 + 弹一次授权面板，一分钟内只补充刷新一次。
            Task {
                await HostDataCache.shared.refreshIfStale(minInterval: 60)
            }
        default:
            break
        }
    }

}

private extension URL {
    func queryValue(for key: String) -> String? {
        guard let components = URLComponents(url: self, resolvingAgainstBaseURL: false) else {
            return nil
        }
        // queryItems 的值已经解码过一次了，再 removingPercentEncoding 会把名字里带
        // 「%」的路径（比如 100%完成.md）解坏。
        return components.queryItems?.first(where: { $0.name == key })?.value
    }
}

@main
struct TyporaWidgetMain {
    static func main() {
        let application = NSApplication.shared
        let delegate = HostAppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        application.run()
    }
}

