import CoreServices
import Foundation

/// 用 FSEvents 监听同步目录。
///
/// 之前是靠 15 分钟一次的 timeline 轮询，一来系统会节流、二来纯属白唤醒。
/// 现在改成事件驱动：Typora 一存盘 → 合并 1.5 秒内的连续事件 → 通知宿主刷新缓存。
final class FolderWatcher {
    /// 只有这些扩展名的文件、或者目录级变化才值得重扫 + 推小组件。
    /// 同步目录里往往还有 .git、node_modules、.DS_Store 之类的高频噪音，
    /// 全量响应会把这些噪音当成"内容变了"，一直烧 WidgetKit 的重画预算。
    private static let documentExtensions: Set<String> = [
        "md", "markdown", "mdown", "mkd", "mkdn", "mdwn",
        "mdtxt", "mdtext", "mmd", "txt", "text"
    ]

    private let queue = DispatchQueue(label: "com.dannidan.typora-inspiration.fsevents")
    private let onChange: () -> Void

    private var stream: FSEventStreamRef?
    private var watchedPaths: [String] = []
    private var pending: DispatchWorkItem?

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    deinit {
        teardown()
    }

    static var isAvailable: Bool { true }

    /// 路径和上一次相同就什么都不做，避免重复重建 stream 导致漏事件。
    func watch(paths: [String]) {
        let unique = Array(Set(paths.filter { !$0.isEmpty }))
            .filter { FileManager.default.fileExists(atPath: $0) }
            .sorted()
        guard unique != watchedPaths else { return }

        queue.sync {
            teardown()
            guard !unique.isEmpty else { return }
            watchedPaths = unique

            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil
            )

            let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
                guard let info, numEvents > 0 else { return }
                let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()

                // 打开 kFSEventStreamCreateFlagUseCFTypes 后 eventPaths 是一个
                // CFArray<CFString>，不是原来的 char**。这里借出来用一下就还回去，
                // 数组的所有权在 FSEvents 手里，不能 release。
                let paths = Unmanaged<NSArray>.fromOpaque(eventPaths)
                    .takeUnretainedValue() as? [String] ?? []
                let flags = eventFlags

                guard watcher.shouldRefresh(paths: paths, flags: flags, count: numEvents) else { return }
                watcher.scheduleRefresh()
            }

            let flags = FSEventStreamCreateFlags(
                UInt32(kFSEventStreamCreateFlagFileEvents)
                    | UInt32(kFSEventStreamCreateFlagNoDefer)
                    | UInt32(kFSEventStreamCreateFlagWatchRoot)
                    | UInt32(kFSEventStreamCreateFlagUseCFTypes)
            )

            guard let stream = FSEventStreamCreate(
                kCFAllocatorDefault,
                callback,
                &context,
                unique as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                1.0,
                flags
            ) else {
                watchedPaths = []
                return
            }

            FSEventStreamSetDispatchQueue(stream, queue)
            if FSEventStreamStart(stream) {
                self.stream = stream
            } else {
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                watchedPaths = []
            }
        }
    }

    func stop() {
        queue.sync { teardown() }
    }

    private func teardown() {
        pending?.cancel()
        pending = nil
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
        watchedPaths = []
    }

    /// 判断这一批 FSEvents 里有没有"值得重扫"的变更。
    /// (a) 文档类文件（扩展名在名单里、不是隐藏文件）；
    /// (b) 目录 / 根变更 / 需要递归扫描的事件（路径末段不是隐藏目录）。
    private func shouldRefresh(
        paths: [String],
        flags: UnsafePointer<FSEventStreamEventFlags>?,
        count: Int
    ) -> Bool {
        for index in 0..<count {
            let path = index < paths.count ? paths[index] : ""
            let flag = flags?[index] ?? 0
            let url = URL(fileURLWithPath: path)
            let name = url.lastPathComponent

            if !name.isEmpty, name != ".DS_Store", !name.hasPrefix("."),
               Self.documentExtensions.contains(url.pathExtension.lowercased()) {
                return true
            }

            let isStructural =
                (flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)) != 0
                || (flag & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged)) != 0
                || (flag & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)) != 0

            if isStructural, !name.hasPrefix(".") {
                return true
            }
        }
        return false
    }

    private func scheduleRefresh() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.onChange()
        }
        pending = work
        queue.asyncAfter(deadline: .now() + 1.5, execute: work)
    }
}

/// Spotlight 常驻查询：FSEvents 只报"写入"事件，用户在访达 / 桌面上双击打开
/// 一个文件或文件夹（打开 ≠ 修改）根本不会产生 FSEvents，小组件自然一动不动。
/// 但系统会把这次打开记进 kMDItemLastUsedDate，所以再挂一个 NSMetadataQuery
/// 盯着这个属性，就能第一时间知道"谁刚被打开"。
@MainActor
final class SpotlightWatcher {
    private let onChange: () -> Void
    private var query: NSMetadataQuery?
    private var watchedRoot: String?
    private var observers: [NSObjectProtocol] = []
    private var pending: Task<Void, Never>?

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    /// 只盯最近 30 天内被用过的条目：同步目录可能有几万个文件，全量查询既慢又没必要。
    func watch(root: URL?) {
        let path = root?.standardizedFileURL.path
        guard path != watchedRoot else { return }

        stop()
        watchedRoot = path
        guard let root else { return }

        let query = NSMetadataQuery()
        query.searchScopes = [root]
        query.predicate = NSPredicate(
            format: "kMDItemLastUsedDate >= %@",
            Date().addingTimeInterval(-30 * 24 * 3600) as NSDate
        )
        query.notificationBatchingInterval = 0.8

        let center = NotificationCenter.default
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            let observer = center.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.scheduleChange() }
            }
            observers.append(observer)
        }

        self.query = query
        query.start()
    }

    func stop() {
        pending?.cancel()
        pending = nil
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        query?.stop()
        query = nil
        watchedRoot = nil
    }

    /// 当前快照：standardizedPath -> kMDItemLastUsedDate。
    /// 首次 gathering 尚未完成时不碰 results，避免干扰初始收集。
    func snapshot() -> [String: Date] {
        guard let query, query.isStarted, !query.isGathering else { return [:] }
        query.disableUpdates()
        defer { query.enableUpdates() }

        var dates: [String: Date] = [:]
        for case let item as NSMetadataItem in query.results {
            guard
                let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                let date = item.value(forAttribute: NSMetadataItemLastUsedDateKey) as? Date
            else { continue }
            let key = URL(fileURLWithPath: path).standardizedFileURL.path
            if let current = dates[key] {
                dates[key] = max(current, date)
            } else {
                dates[key] = date
            }
        }
        return dates
    }

    private func scheduleChange() {
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            pending = nil
            onChange()
        }
    }
}
