import SwiftUI
import WidgetKit

struct TyporaEntry: TimelineEntry {
    let date: Date
    let mode: WidgetDisplayMode
    let page: Int
    let recentFiles: [DocItem]
    let recentFolders: [DocItem]
    let combined: [DocItem]

    func items(for mode: WidgetDisplayMode) -> [DocItem] {
        switch mode {
        case .recentFiles: return recentFiles
        case .recentFolders: return recentFolders
        case .combined: return combined
        }
    }
}

struct TyporaProvider: TimelineProvider {
    func placeholder(in context: Context) -> TyporaEntry {
        makeEntry()
    }

    func getSnapshot(in context: Context, completion: @escaping (TyporaEntry) -> Void) {
        completion(makeEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TyporaEntry>) -> Void) {
        let entry = makeEntry()
        // 数据变更靠宿主 App 的 FSEvents 主动推；1 小时只是兜底，
        // 空数据时缩到 60 秒尽快自愈。绝不能用 .never（预算最低，容易被系统冻结）。
        let isEmpty = entry.items(for: entry.mode).isEmpty
        let policy: TimelineReloadPolicy = .after(
            Date().addingTimeInterval(isEmpty ? 60 : 60 * 60)
        )
        completion(Timeline(entries: [entry], policy: policy))
    }

    private func makeEntry() -> TyporaEntry {
        let files = WidgetDataStore.readWidgetFiles()
        // 宿主已经算好了子文件夹（含没有任何 Markdown 的普通文件夹），直接用。
        // 只有老版本留下的缓存里没有 recent-folders.json 时才退回"从文件反推父目录"。
        let folders = WidgetDataStore.readWidgetFolders()
            ?? RecentStore.recentFolders(
                from: files,
                limit: 16,
                priorityOrder: WidgetDataStore.readWidgetFolderPriorityOrder()
            )
        let ranking = DocRanking(
            files: files,
            folders: folders,
            history: WidgetDataStore.readWidgetAccessHistory()
        )
        return TyporaEntry(
            date: .now,
            mode: WidgetDataStore.readWidgetMode(),
            page: WidgetDataStore.readWidgetPage(),
            recentFiles: ranking.recentFiles,
            recentFolders: ranking.recentFolders,
            combined: ranking.combined
        )
    }
}

/// 排序结果只在生成 entry 时计算一次，避免每次渲染都重新排序、重建字典。
/// 原来用 `history.firstIndex` 在比较器里线性查找，排序会退化成 O(n² log n)。
private struct DocRanking {
    let recentFiles: [DocItem]
    let recentFolders: [DocItem]
    let combined: [DocItem]

    init(files: [DocItem], folders: [DocItem], history: [AccessRecord]) {
        // 之前是「access-history 里出现过的条目按历史下标永远排前面」：
        // 只要点过一次同步根目录，它就靠一个老得掉渣的记录钉死第一行，永不下降。
        // 现在只把点击记录当成"该条目最近一次被打开的时间"，和 mtime / Spotlight 的
        // lastUsed 一起取最大值来排序 —— 谁最新谁在前，时间会自然把它顶下去。
        var clickDates: [String: Date] = [:]
        for record in history {
            let key = Self.key(record.kind, record.path)
            if let current = clickDates[key] {
                clickDates[key] = max(current, record.date)
            } else {
                clickDates[key] = record.date
            }
        }

        func effectiveDate(_ item: DocItem) -> Date {
            let clicked = clickDates[Self.key(item.kind, item.url.standardizedFileURL.path)] ?? .distantPast
            return max(item.lastUsed, clicked)
        }

        func sort(_ items: [DocItem]) -> [DocItem] {
            items.sorted { effectiveDate($0) > effectiveDate($1) }
        }

        let orderedFiles = sort(files)
        let orderedFolders = sort(folders)

        var seen = Set<String>()
        var merged: [DocItem] = []
        for item in orderedFiles + orderedFolders where seen.insert(item.id).inserted {
            merged.append(item)
        }

        // 组合视图也严格按时间降序：文件和文件夹混排，谁刚被打开谁在最上面。
        self.recentFiles = orderedFiles
        self.recentFolders = orderedFolders
        self.combined = merged.sorted { effectiveDate($0) > effectiveDate($1) }
    }

    private static func key(_ kind: DocKind, _ path: String) -> String {
        "\(kind.rawValue):\(path)"
    }
}

private struct WidgetPalette {
    static func background(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.15, green: 0.15, blue: 0.15)
            : Color(red: 0.98, green: 0.97, blue: 0.95)
    }

    static var accent: Color {
        Color(red: 0.24, green: 0.39, blue: 0.86)
    }
}

private struct TyporaMark: View {
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 10, weight: .bold))
            Text("Typora")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
        }
    }
}

private struct ItemRow: View {
    let item: DocItem
    let compact: Bool

    private var icon: String {
        item.kind == .folder ? "folder.fill" : "doc.text"
    }

    private var caption: String {
        item.kind == .folder ? "文件夹 · \(item.parentName)" : item.parentName
    }

    var body: some View {
        // Link 里再套 Link，点击区域会被内层吃掉：点行中间没反应，点行尾只有小图标生效。
        // 所以外层是普通 HStack（背板/内边距都在它身上），左边的主体内容一个 Link，
        // 右边的 RevealPicker 跟它平级并列，互不嵌套。
        HStack(spacing: compact ? 9 : 11) {
            Link(destination: item.link) {
                HStack(spacing: compact ? 9 : 11) {
                    RoundedRectangle(cornerRadius: compact ? 7 : 8, style: .continuous)
                        .fill(Color.secondary.opacity(0.14))
                        .frame(width: compact ? 26 : 30, height: compact ? 26 : 30)
                        .overlay {
                            Image(systemName: icon)
                                .font(.system(size: compact ? 11 : 12, weight: .semibold))
                                .foregroundStyle(item.kind == .folder ? WidgetPalette.accent : Color.primary)
                        }

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(item.name)
                            .font(.system(size: compact ? 11.5 : 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                        Text(caption)
                            .font(.system(size: compact ? 9 : 10, design: .rounded))
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            RevealPicker(item: item, compact: compact)
        }
        .padding(.horizontal, compact ? 9 : 10)
        .padding(.vertical, compact ? 6 : 7)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: compact ? 12 : 14))
    }
}

/// 「在访达中显示」。WidgetKit 不接受右键菜单（右键会被系统用来移除/编辑小组件），
/// 所以退一步做成行尾的小按钮，点一下同样能定位到文件。
private struct RevealPicker: View {
    let item: DocItem
    let compact: Bool

    var body: some View {
        Link(destination: DeepLink.reveal(item.url)) {
            Image(systemName: "folder")
                .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
                .foregroundStyle(Color.secondary)
                .frame(width: compact ? 20 : 22, height: compact ? 20 : 22)
                .background(Color.primary.opacity(0.07), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("在访达中显示 \(item.name)")
        .help("在访达中显示")
    }
}

private struct NewFileButton: View {
    var body: some View {
        Link(destination: DeepLink.newFile) {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 27, height: 27)
                .background(WidgetPalette.accent, in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("新建 Typora 文件")
    }
}

private struct PageRail: View {
    let direction: Int
    static let width: CGFloat = 26

    var body: some View {
        VStack(spacing: 0) {
            Color.clear
                .frame(height: 46)
                .allowsHitTesting(false)

            Link(destination: DeepLink.page(direction)) {
                ZStack {
                    // 整条竖带都可点
                    Color.black
                        .opacity(0.001)
                    Image(systemName: direction > 0 ? "chevron.right" : "chevron.left")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.secondary.opacity(0.6))
                        .frame(width: 18, height: 18)
                        .background(Color.primary.opacity(0.07), in: Circle())
                }
                .frame(width: Self.width)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(direction > 0 ? "下一页" : "上一页")
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
    }
}

private struct TyporaWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme

    let entry: TyporaEntry

    private var mode: WidgetDisplayMode {
        entry.mode
    }

    private var allItems: [DocItem] {
        entry.items(for: mode)
    }

    private var pageSize: Int {
        switch family {
        case .systemSmall: return 2
        case .systemMedium: return 2
        default: return 5
        }
    }

    private var pageCount: Int {
        max(1, Int(ceil(Double(allItems.count) / Double(pageSize))))
    }

    private var currentPage: Int {
        guard pageCount > 1 else { return 0 }
        // 用取模而不是 min：page.txt 是个只增不减的计数器，一旦超过总页数，
        // min 会把它永久钉在最后一页，"下一页"看起来就像失效了。
        let wrapped = entry.page % pageCount
        return wrapped < 0 ? wrapped + pageCount : wrapped
    }

    private var items: [DocItem] {
        let start = currentPage * pageSize
        guard start < allItems.count else { return [] }
        return Array(allItems[start..<min(start + pageSize, allItems.count)])
    }

    private var modeTitle: String {
        switch mode {
        case .recentFiles: return "最近文件"
        case .recentFolders: return "最近文件夹"
        case .combined: return "最近使用"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                TyporaMark()
                Spacer()
                NewFileButton()
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(modeTitle)
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.primary)
                Spacer()

                if pageCount > 1 {
                    Text("\(currentPage + 1)/\(pageCount)")
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.secondary)
                } else {
                    Text("\(allItems.count)")
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.secondary)
                }
            }

            if items.isEmpty {
                VStack(spacing: 5) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Color.secondary)
                    Text("还没有最近记录")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 5) {
                    ForEach(items) { item in
                        ItemRow(item: item, compact: family != .systemLarge)
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, family == .systemSmall ? 12 : 14)
        .padding(.horizontal, (family == .systemSmall ? 12 : 14) + (pageCount > 1 ? 16 : 0))
        .overlay(alignment: .leading) {
            if currentPage > 0 {
                PageRail(direction: -1)
            }
        }
        .overlay(alignment: .trailing) {
            if currentPage + 1 < pageCount {
                PageRail(direction: 1)
            }
        }
        .containerBackground(for: .widget) {
            WidgetPalette.background(scheme)
        }
        .environment(\.redactionReasons, [])
    }
}

struct TyporaRecentWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TyporaWidget", provider: TyporaProvider()) { entry in
            TyporaWidgetView(entry: entry)
        }
        .configurationDisplayName("Typora 最近使用")
        .description("最近打开或编辑的 Markdown 文件和文件夹，点右侧文件夹按钮可在访达中定位。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct TyporaWidgetBundle: WidgetBundle {
    var body: some Widget {
        TyporaRecentWidget()
    }
}
