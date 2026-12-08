import CoreServices
import Foundation

/// 首次安装时生成一份初始缓存。
///
/// 早先的实现是全盘 `mdfind` 找 .md/.txt 再按修改时间取前 16 个，结果顺手把
/// 某个 venv 里的 top_level.txt 全塞进了小组件。现在只扫同步目录本身。
///
/// 2026-12 补强：
/// - 文件的 lastUsed 取 max(修改时间, Spotlight 的 kMDItemLastUsedDate)，
///   这样"最近在访达里打开过"也算数，而不是只看谁刚被改过；
/// - 顺带算出子文件夹列表（含完全没有 Markdown 的普通文件夹，如 Desktop/Projects），
///   并明确排除同步根目录自身 —— 否则它一进列表就永久霸榜第一行；
/// - 一次写出 recent.json + recent-folders.json，保证 ./install.sh 刚跑完
///   缓存里就有用户最近点开过的文件夹，而不是一张空表。
@main
struct WriteCache {
    private static let extensions = Set([
        "md", "markdown", "mdown", "mkd", "mkdn", "mdwn",
        "mdtxt", "mdtext", "mmd", "txt", "text"
    ])

    private static let ignoredDirNames = Set([
        "node_modules", "build", "dist", "DerivedData", "venv",
        ".venv", "__pycache__", "Pods", ".git", ".alma-snapshots"
    ])

    static func main() {
        let roots = rootFolders()
        guard !roots.isEmpty else {
            WidgetDataStore.writeHostCache(files: [], folders: [])
            print("cache written: 0 files (no sync root found)")
            return
        }

        var files: [DocItem] = []
        var folders: [DocItem] = []
        for root in roots {
            let scan = scanWorkspace(root: root)
            files.append(contentsOf: scan.files)
            folders.append(contentsOf: scan.folders)
        }

        var seenFiles = Set<String>()
        let uniqueFiles = files.filter { seenFiles.insert($0.id).inserted }
        var seenFolders = Set<String>()
        let uniqueFolders = folders.filter { seenFolders.insert($0.id).inserted }

        let topFiles = Array(uniqueFiles.sorted { $0.lastUsed > $1.lastUsed }.prefix(16))
        let topFolders = Array(uniqueFolders.sorted { $0.lastUsed > $1.lastUsed }.prefix(16))

        WidgetDataStore.writeHostCache(files: topFiles, folders: topFolders)
        print(
            "cache written: \(topFiles.count) files, \(topFolders.count) folders from "
                + roots.map(\.path).joined(separator: ", ")
        )
    }

    private static func rootFolders() -> [URL] {
        var roots: [URL] = []

        let arguments = CommandLine.arguments.dropFirst()
        for argument in arguments where isDirectory(argument) {
            roots.append(URL(fileURLWithPath: argument))
        }

        if roots.isEmpty {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let desktop = home.appendingPathComponent("Desktop")
            let preferred = desktop.appendingPathComponent("markdown")
            if isDirectory(preferred.path) { roots.append(preferred) }

            let contents = (try? FileManager.default.contentsOfDirectory(
                at: desktop,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            roots.append(contentsOf: contents.filter { url in
                guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey]) else { return false }
                return values.isDirectory == true
                    && url.lastPathComponent.lowercased().hasPrefix("markdown")
            })
        }

        // 去重，避免 markdown 和 markdown_PDF 之外的重复扫描
        var seen = Set<String>()
        return roots.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    private static func scanWorkspace(root: URL) -> (files: [DocItem], folders: [DocItem]) {
        let rootURL = root.standardizedFileURL
        let rootPath = rootURL.path

        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [
                .isRegularFileKey, .isDirectoryKey, .isPackageKey, .contentModificationDateKey
            ],
            options: []
        ) else {
            return ([], [])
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
            if name.hasPrefix(".") || ignoredDirNames.contains(name) {
                enumerator.skipDescendants()
                continue
            }

            let values = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .isDirectoryKey, .isPackageKey]
            )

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

        var clickDates: [String: Date] = [:]
        for record in WidgetDataStore.readHostAccessHistory() {
            let key = "\(record.kind.rawValue):\(record.path)"
            clickDates[key] = max(clickDates[key] ?? .distantPast, record.date)
        }

        // Spotlight 读一条是有成本的，给个上限兜底，别让首装脚本卡住。
        var metadataBudget = 1_000
        var resolvedLastUsed: [String: Date] = [:]
        for url in allFileURLs {
            guard metadataBudget > 0 else { break }
            metadataBudget -= 1
            if let date = spotlightLastUsedDate(for: url) {
                resolvedLastUsed[url.path] = date
            }
        }

        // 列表只展示一级子文件夹，任何层级的活动都归集到它所属的一级子文件夹上。
        var aggregated: [String: Date] = [:]

        func aggregate(_ url: URL, _ date: Date) {
            guard date > .distantPast else { return }
            guard let top = topLevelFolder(for: url, under: rootPath) else { return }
            guard topLevelDirs[top.path] != nil else { return }
            aggregated[top.path] = max(aggregated[top.path] ?? .distantPast, date)
        }

        // 目录自身被打开 / 被点击（含深层目录）
        for dirURL in allSubdirURLs {
            guard metadataBudget > 0 else { break }
            metadataBudget -= 1
            if let openDate = spotlightLastUsedDate(for: dirURL) {
                aggregate(dirURL, openDate)
            }
            if let clickDate = clickDates["folder:" + dirURL.path] {
                aggregate(dirURL, clickDate)
            }
        }

        // 任意文件的打开时间（含深层、含 PDF/图片）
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

            aggregate(url, modified)
            if let clickDate = clickDates["file:" + path] {
                aggregate(url, clickDate)
            }
        }
        files.sort { $0.lastUsed > $1.lastUsed }

        var folders: [DocItem] = []
        for (dirPath, dirURL) in topLevelDirs {
            guard let latest = aggregated[dirPath], latest > .distantPast else { continue }
            folders.append(DocItem.folder(url: dirURL, lastUsed: latest))
        }
        folders.sort { $0.lastUsed > $1.lastUsed }

        return (files, folders)
    }

    /// 某个路径所属的「一级子文件夹」（同步根目录下的第一段路径）。
    /// 根目录直属的普通文件返回 nil —— 文件不是文件夹，根目录自己也不是。
    private static func topLevelFolder(for url: URL, under rootPath: String) -> URL? {
        let standardized = url.standardizedFileURL.path
        guard standardized.hasPrefix(rootPath + "/") else { return nil }

        let rel = String(standardized.dropFirst(rootPath.count + 1))
        guard let first = rel.split(separator: "/", maxSplits: 1).first, !first.isEmpty else {
            return nil
        }

        if !rel.contains("/"), !isDirectory(standardized) {
            return nil
        }

        return URL(fileURLWithPath: rootPath)
            .appendingPathComponent(String(first))
            .standardizedFileURL
    }

    /// Spotlight 记录的"最近打开时间"。没被打开过的文件/目录返回 nil。
    private static func spotlightLastUsedDate(for url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(nil, url.standardizedFileURL as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }
}