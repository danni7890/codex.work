@preconcurrency import Foundation

enum WidgetDisplayMode: String, CaseIterable {
    case recentFiles
    case recentFolders
    case combined

    var title: String {
        switch self {
        case .recentFiles: return "Typora 最近文件"
        case .recentFolders: return "Typora 最近文件夹"
        case .combined: return "Typora 组合"
        }
    }
}

enum DocKind: String, Codable {
    case file
    case folder
}

struct DocItem: Identifiable, Hashable, Codable {
    let id: String
    let name: String
    let url: URL
    let parentName: String
    let lastUsed: Date
    let kind: DocKind

    var folderURL: URL {
        url.deletingLastPathComponent()
    }

    var link: URL {
        DeepLink.open(url, kind: kind)
    }

    static func file(url: URL, lastUsed: Date) -> DocItem {
        let name = url.deletingPathExtension().lastPathComponent
        let parentName = url.deletingLastPathComponent().lastPathComponent
        return DocItem(
            id: "file:\(url.path)",
            name: name,
            url: url,
            parentName: parentName,
            lastUsed: lastUsed,
            kind: .file
        )
    }

    static func folder(url: URL, lastUsed: Date) -> DocItem {
        return DocItem(
            id: "folder:\(url.path)",
            name: url.lastPathComponent,
            url: url,
            parentName: url.deletingLastPathComponent().lastPathComponent,
            lastUsed: lastUsed,
            kind: .folder
        )
    }
}

struct AccessRecord: Codable, Hashable {
    let path: String
    let kind: DocKind
    let date: Date
}

enum WidgetDataStore {
    static var hostFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/com.dannidan.typora-inspiration.widget/Data/Documents/recent.json")
    }

    static var widgetFileURL: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
        return documents.appendingPathComponent("recent.json")
    }

    /// mode.txt 由宿主 App 写、小组件读。
    ///
    /// 两边的 base 必须各算各的：宿主没开沙盒，`homeDirectoryForCurrentUser` 是真实的
    /// `/Users/xxx`；小组件在沙盒里，同一个 API 返回的是自己的容器
    /// `…/Library/Containers/com.dannidan.typora-inspiration.widget/Data`。
    /// 之前统一用 `hostFileURL` 推 mode.txt，于是在小组件里拼成了
    /// `…/Data/Library/Containers/…/Data/Documents/mode.txt` 这种套娃路径，
    /// 永远读不到宿主写的那个文件 —— 切换模式后再也不刷新。
    /// 现在宿主用 hostModeURL，小组件用 widgetModeURL，各自落在自己看得到的那一层。
    static var hostModeURL: URL {
        hostFileURL.deletingLastPathComponent().appendingPathComponent("mode.txt")
    }

    static var widgetModeURL: URL {
        widgetFileURL.deletingLastPathComponent().appendingPathComponent("mode.txt")
    }

    /// 显示内容（最近文件/最近文件夹/组合）存在文件里，由菜单栏切换。
    /// 不用 AppIntentConfiguration：没有 Xcode 就生成不了 AppIntents 元数据，
    /// 系统重载时会报 "Intent configuration is required but was not provided."，
    /// 结果是组件只在首次渲染时能用，之后再也不更新。
    static func readHostMode() -> WidgetDisplayMode {
        readMode(at: hostModeURL)
    }

    static func writeHostMode(_ mode: WidgetDisplayMode) {
        let url = hostModeURL
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try mode.rawValue.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            // 写失败时小组件继续用上一次的模式，不要影响菜单栏交互。
        }
    }

    static func readWidgetMode() -> WidgetDisplayMode {
        readMode(at: widgetModeURL)
    }

    private static func readMode(at url: URL) -> WidgetDisplayMode {
        guard
            let raw = try? String(contentsOf: url, encoding: .utf8),
            let mode = WidgetDisplayMode(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            return .combined
        }
        return mode
    }

    static var hostPageURL: URL {
        hostFileURL.deletingLastPathComponent().appendingPathComponent("page.txt")
    }

    static var widgetPageURL: URL {
        widgetFileURL.deletingLastPathComponent().appendingPathComponent("page.txt")
    }

    static var hostFolderPriorityURL: URL {
        hostFileURL.deletingLastPathComponent().appendingPathComponent("folder-priority.txt")
    }

    static var widgetFolderPriorityURL: URL {
        widgetFileURL.deletingLastPathComponent().appendingPathComponent("folder-priority.txt")
    }

    static var hostAccessHistoryURL: URL {
        hostFileURL.deletingLastPathComponent().appendingPathComponent("access-history.json")
    }

    /// 子文件夹列表单独存一份。
    /// 之前文件夹是从"文件列表里的父目录"反推的，于是没有任何 Markdown 的普通子文件夹
    /// （Desktop/Projects 这种）永远进不了小组件 —— 用户在访达点开它，小组件毫无反应。
    static var hostFoldersURL: URL {
        hostFileURL.deletingLastPathComponent().appendingPathComponent("recent-folders.json")
    }

    static var widgetFoldersURL: URL {
        widgetFileURL.deletingLastPathComponent().appendingPathComponent("recent-folders.json")
    }

    static var widgetAccessHistoryURL: URL {
        widgetFileURL.deletingLastPathComponent().appendingPathComponent("access-history.json")
    }

    static func writeHostCache(
        files: [DocItem],
        folders: [DocItem]? = nil,
        resetPage: Bool = true
    ) {
        do {
            let directory = hostFileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(files)
            try data.write(to: hostFileURL, options: .atomic)
            if let folders {
                // 跟 recent.json 一起原子写：两份缓存永远描述同一个时刻的状态，
                // 不会出现"文件夹更新了、文件还是旧的"这种半截画面。
                let folderData = try JSONEncoder().encode(folders)
                try folderData.write(to: hostFoldersURL, options: .atomic)
            }
            if resetPage {
                try "0".write(to: hostPageURL, atomically: true, encoding: .utf8)
            }
        } catch {
            // The widget can show its empty state when the cache is unavailable.
        }
    }

    static func readHostFiles() -> [DocItem] {
        guard let data = try? Data(contentsOf: hostFileURL) else { return [] }
        return (try? JSONDecoder().decode([DocItem].self, from: data)) ?? []
    }

    static func readHostFolders() -> [DocItem] {
        guard let data = try? Data(contentsOf: hostFoldersURL) else { return [] }
        return (try? JSONDecoder().decode([DocItem].self, from: data)) ?? []
    }

    /// nil = 还没有 recent-folders.json（老版本装过的机器），调用方据此回退到旧算法。
    static func readWidgetFolders() -> [DocItem]? {
        guard let data = try? Data(contentsOf: widgetFoldersURL) else { return nil }
        return try? JSONDecoder().decode([DocItem].self, from: data)
    }

    static func readWidgetFiles() -> [DocItem] {
        guard let data = try? Data(contentsOf: widgetFileURL) else { return [] }
        return (try? JSONDecoder().decode([DocItem].self, from: data)) ?? []
    }

    static func readHostPage() -> Int {
        guard
            let text = try? String(contentsOf: hostPageURL, encoding: .utf8),
            let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            return 0
        }
        return max(0, value)
    }

    static func writeHostPage(_ page: Int) {
        try? String(max(0, page)).write(to: hostPageURL, atomically: true, encoding: .utf8)
    }

    static func readWidgetPage() -> Int {
        guard
            let text = try? String(contentsOf: widgetPageURL, encoding: .utf8),
            let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            return 0
        }
        return max(0, value)
    }

    static func readHostFolderPriorityOrder() -> [String] {
        readFolderPriorityOrder(at: hostFolderPriorityURL)
    }

    static func readWidgetFolderPriorityOrder() -> [String] {
        readFolderPriorityOrder(at: widgetFolderPriorityURL)
    }

    static func recordHostAccess(_ url: URL, kind: DocKind) {
        let path = url.standardizedFileURL.path
        var history = readHostAccessHistory()
        history.removeAll { $0.path == path && $0.kind == kind }
        history.insert(AccessRecord(path: path, kind: kind, date: .now), at: 0)

        if let data = try? JSONEncoder().encode(Array(history.prefix(64))) {
            try? data.write(to: hostAccessHistoryURL, options: .atomic)
        }
    }

    static func readHostAccessHistory() -> [AccessRecord] {
        guard let data = try? Data(contentsOf: hostAccessHistoryURL) else { return [] }
        return (try? JSONDecoder().decode([AccessRecord].self, from: data)) ?? []
    }

    static func readWidgetAccessHistory() -> [AccessRecord] {
        guard let data = try? Data(contentsOf: widgetAccessHistoryURL) else { return [] }
        return (try? JSONDecoder().decode([AccessRecord].self, from: data)) ?? []
    }

    private static func readFolderPriorityOrder(at url: URL) -> [String] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        if let order = try? JSONDecoder().decode([String].self, from: data) {
            return order
        }

        // Compatibility with the previous single-path cache.
        guard let path = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !path.isEmpty
        else {
            return []
        }
        return [path]
    }

}

enum DeepLink {
    static let scheme = "typorawidget"

    static var newFile: URL {
        URL(string: "\(scheme)://new")!
    }

    static var openTypora: URL {
        URL(string: "\(scheme)://app")!
    }

    static func page(_ delta: Int) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "page"
        components.queryItems = [URLQueryItem(name: "delta", value: String(delta))]
        return components.url ?? openTypora
    }

    static func open(_ url: URL, kind: DocKind) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = kind == .folder ? "folder" : "open"
        components.queryItems = [URLQueryItem(name: "path", value: url.path)]
        return components.url ?? URL(string: "\(scheme)://app")!
    }

    static func reveal(_ url: URL) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "reveal"
        components.queryItems = [URLQueryItem(name: "path", value: url.path)]
        return components.url ?? URL(string: "\(scheme)://app")!
    }
}

enum RecentStore {
    private static let extensions = [
        "md", "markdown", "mdown", "mkd", "mkdn", "mdwn", "mdtxt", "mdtext", "mmd", "txt", "text"
    ]

    static func recentDocuments(limit: Int = 20) async -> [DocItem] {
        let predicateText = extensions
            .map { "kMDItemFSName ENDSWITH[c] '." + $0 + "'" }
            .joined(separator: " OR ")

        let predicate = NSPredicate(format: predicateText)
        let metadata = await runQuery(predicate)

        return metadata.compactMap { item -> DocItem? in
            guard
                let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                !path.isEmpty
            else {
                return nil
            }
            let url = URL(fileURLWithPath: path)
            guard
                url.isFileURL,
                !url.pathExtension.isEmpty,
                !url.path.contains("/Library/"),
                !url.path.contains("/Applications/"),
                !url.path.contains("/System/"),
                !url.path.contains("/usr/"),
                !url.path.contains("/private/")
            else {
                return nil
            }

            let lastUsed = item.value(forAttribute: NSMetadataItemLastUsedDateKey) as? Date
                ?? Date.distantPast
            return DocItem.file(url: url, lastUsed: lastUsed)
        }
        .sorted { $0.lastUsed > $1.lastUsed }
        .prefix(limit)
        .map { $0 }
    }

    static func recentFolders(
        from files: [DocItem],
        limit: Int = 12,
        priorityOrder: [String] = []
    ) -> [DocItem] {
        // 一次遍历收集每个文件夹的最新使用时间，避免对每个文件夹再过滤一遍整个列表。
        var latestByPath: [String: Date] = [:]
        var urlByPath: [String: URL] = [:]
        var order: [String] = []

        for file in files {
            let folderURL = file.folderURL
            let key = folderURL.standardizedFileURL.path
            if let current = latestByPath[key] {
                latestByPath[key] = max(current, file.lastUsed)
            } else {
                latestByPath[key] = file.lastUsed
                urlByPath[key] = folderURL
                order.append(key)
            }
        }

        let priorityRanks = Dictionary(
            priorityOrder.enumerated().map { ($0.element, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
        let priorityBase = Date()

        return order.compactMap { key -> DocItem? in
            guard let folderURL = urlByPath[key], let latest = latestByPath[key] else { return nil }
            if let rank = priorityRanks[key] {
                return DocItem.folder(
                    url: folderURL,
                    lastUsed: priorityBase.addingTimeInterval(-Double(rank) * 0.001)
                )
            }
            return DocItem.folder(url: folderURL, lastUsed: latest)
        }
        .sorted { $0.lastUsed > $1.lastUsed }
        .prefix(limit)
        .map { $0 }
    }

    static func preferredFolderURL(fallback: URL = defaultDocumentsURL) async -> URL {
        let files = await recentDocuments(limit: 20)
        return recentFolders(from: files, limit: 1).first?.url ?? fallback
    }

    private static var defaultDocumentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
    }

    @MainActor
    private static func runQuery(_ predicate: NSPredicate) async -> [NSMetadataItem] {
        await withCheckedContinuation { continuation in
            let query = NSMetadataQuery()
            query.predicate = predicate
            query.valueListAttributes = [
                NSMetadataItemPathKey,
                NSMetadataItemFSNameKey,
                NSMetadataItemLastUsedDateKey
            ]
            query.sortDescriptors = [
                NSSortDescriptor(key: NSMetadataItemLastUsedDateKey, ascending: false)
            ]

            var observer: NSObjectProtocol?
            var finished = false

            observer = NotificationCenter.default.addObserver(
                forName: .NSMetadataQueryDidFinishGathering,
                object: query,
                queue: .main
            ) { _ in
                guard !finished else { return }
                finished = true
                if let observer {
                    NotificationCenter.default.removeObserver(observer)
                }
                let items = query.results.compactMap { $0 as? NSMetadataItem }
                query.stop()
                continuation.resume(returning: items)
            }

            query.start()

            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                guard !finished else { return }
                finished = true
                if let observer {
                    NotificationCenter.default.removeObserver(observer)
                }
                query.stop()
                continuation.resume(returning: [])
            }
        }
    }
}
