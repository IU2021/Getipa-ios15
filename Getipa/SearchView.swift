import SwiftUI

/// 搜索历史快照的旁路元数据（v1.5.2）：原关键词 + 快照保存时间。
/// 历史本体仍是 [StoreItem] 存 search-history.json（备份导出/导入
/// 格式不变）；元数据单独存 search-history-meta.json 按项目 id 索引。
/// 旧版本记录没有元数据：点开时按仓库全名重新联网刷新，
/// 快照时间标注为未知，不编造时间。
struct SearchHistoryMeta: Codable {
    var query: String
    var savedAt: Date
}

@MainActor
final class SearchViewModel: ObservableObject {
    @Published var query = ""
    @Published private(set) var results: [StoreItem] = []
    @Published private(set) var isSearching = false
    @Published var errorMessage: String?
    @Published private(set) var hasSearched = false
    /// 搜索历史：成功搜到的项目快照，新搜索的在最上方，上限 100 条。
    @Published private(set) var history: [StoreItem] = []
    /// 历史快照元数据（原关键词 + 保存时间），key 为项目 id。
    @Published private(set) var historyMeta: [String: SearchHistoryMeta] = [:]

    private static let historyLimit = 100
    private static let historyFile = "search-history.json"
    private static let historyMetaFile = "search-history-meta.json"

    init() {
        history = Self.loadHistory()
        historyMeta = Self.loadHistoryMeta()
        pruneHistoryMeta()
    }

    func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSearching else { return }
        isSearching = true
        hasSearched = true
        defer { isSearching = false }
        do {
            let outcome = try await Self.performSearch(text: text)
            results = outcome.items
            if let emptyMessage = outcome.emptyMessage {
                errorMessage = emptyMessage
            } else {
                recordHistory(results, query: text)
            }
        } catch {
            results = []
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// 一次外部搜索的完整逻辑（搜索页与历史点开刷新共用，口径一致）：
    /// 粘贴仓库链接 / owner/repo 直接定位单个仓库，其余按关键词搜
    /// GitHub 并验证最新 Release 带 IPA。联网失败抛错（调用方决定
    /// 报错还是回退快照）；搜到了但无带 IPA 结果时 items 为空、
    /// emptyMessage 说明原因。
    static func performSearch(text: String) async throws
        -> (items: [StoreItem], emptyMessage: String?) {
        let api = GitHubAPI.shared
        let includePrerelease = AppSettings.shared.includePrerelease
        if let ref = RepoRefParser.parse(text), text.contains("/") {
            let repo = try await api.repository(owner: ref.owner, repo: ref.repo)
            if let item = try await api.verifiedStoreItem(repo: repo, includePrerelease: includePrerelease) {
                return ([item], nil)
            }
            return ([], L10n.f("%@ 的最新 Release 没有 IPA 资产，已按规则过滤。", String(describing: repo.fullName)))
        }
        let repos = try await api.searchRepositories(
            query: "\(text) archived:false fork:false", perPage: 30)
        let items = try await api.verifiedStoreItems(
            repos: repos, includePrerelease: includePrerelease, maxResults: 20)
        if items.isEmpty {
            return ([], L10n.t("没有找到最新 Release 带 IPA 的项目，换个关键词试试，或直接粘贴仓库链接。"))
        }
        return (items, nil)
    }

    /// 清空输入时回到历史视图。
    func queryCleared() {
        results = []
        hasSearched = false
    }

    // MARK: - 搜索历史

    /// 本次结果整体置顶（保持结果内顺序），旧记录中同项目移除去重，超上限截尾；
    /// 同时把原关键词与快照保存时间记到每个项目上（v1.5.2）。
    private func recordHistory(_ items: [StoreItem], query: String) {
        guard !items.isEmpty else { return }
        let newIDs = Set(items.map { $0.id })
        history = Array((items + history.filter { !newIDs.contains($0.id) })
            .prefix(Self.historyLimit))
        let now = Date()
        for item in items {
            historyMeta[item.id] = SearchHistoryMeta(query: query, savedAt: now)
        }
        pruneHistoryMeta()
        persistHistory()
        persistHistoryMeta()
    }

    /// 历史点开联网刷新成功后，用最新结果更新快照（与重新搜索同一规则）。
    func recordRefreshedHistory(_ items: [StoreItem], query: String) {
        recordHistory(items, query: query)
    }

    func meta(for item: StoreItem) -> SearchHistoryMeta? {
        historyMeta[item.id]
    }

    func removeHistory(_ item: StoreItem) {
        history.removeAll { $0.id == item.id }
        historyMeta[item.id] = nil
        persistHistory()
        persistHistoryMeta()
    }

    func clearHistory() {
        history = []
        historyMeta = [:]
        persistHistory()
        persistHistoryMeta()
    }

    /// 元数据只保留仍在历史里的项目，避免截尾/删除后残留增长。
    private func pruneHistoryMeta() {
        let ids = Set(history.map { $0.id })
        historyMeta = historyMeta.filter { ids.contains($0.key) }
    }

    private static var historyURL: URL {
        LibraryStore.documentsDirectory.appendingPathComponent(historyFile)
    }

    private static var historyMetaURL: URL {
        LibraryStore.documentsDirectory.appendingPathComponent(historyMetaFile)
    }

    private static func loadHistory() -> [StoreItem] {
        guard let data = try? Data(contentsOf: historyURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([StoreItem].self, from: data)) ?? []
    }

    private static func loadHistoryMeta() -> [String: SearchHistoryMeta] {
        guard let data = try? Data(contentsOf: historyMetaURL) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([String: SearchHistoryMeta].self,
                                    from: data)) ?? [:]
    }

    private func persistHistory() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(history) else { return }
        try? data.write(to: Self.historyURL, options: .atomic)
    }

    private func persistHistoryMeta() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(historyMeta) else { return }
        try? data.write(to: Self.historyMetaURL, options: .atomic)
    }
}

struct SearchView: View {
    private func consumePendingSearch() {
        if let query = router.pendingSearchQuery {
            router.pendingSearchQuery = nil
            segment = .external
            viewModel.query = query
            Task { await viewModel.search() }
        }
    }
    @StateObject private var viewModel = SearchViewModel()
    @ObservedObject private var router = ActionRouter.shared
    @ObservedObject private var settings = AppSettings.shared
    /// 内部搜索的数据来源：已添加源缓存 + 已下载/收藏/监控记录。
    @ObservedObject private var sourceStore = SourceStore.shared
    @ObservedObject private var library = LibraryStore.shared
    /// 已下载 IPA 的真实应用名 / Bundle ID（后台解析，解析到后自动纳入匹配）。
    @StateObject private var ipaInfoStore = IPAInfoStore()
    @State private var showClearHistoryConfirm = false
    @State private var showClearInternalHistoryConfirm = false
    /// 内部搜索历史（与外部搜索历史独立文件、独立管理，逻辑一致）。
    @StateObject private var internalHistory = InternalSearchHistoryStore()
    /// 顶部分段：外部搜索（默认，GitHub）/ 内部搜索（只查本机）。
    @State private var segment: Segment = .external
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// 宽高双 regular（Duo 内屏 / iPad）卡片双列；窄屏单列原样。
    private var isWide: Bool {
        AdaptiveLayout.isWide(horizontal: horizontalSizeClass,
                              vertical: verticalSizeClass)
    }

    enum Segment: String, CaseIterable, Identifiable {
        case external = "外部搜索"
        case internalSearch = "内部搜索"
        var id: String { rawValue }
    }

    /// 搜索框占位文案随分段切换（单独成属性，避免 body 内三元推断加重类型检查）。
    private var searchPrompt: Text {
        Text(segment == .external
             ? L10n.t("关键词、仓库链接或 owner/repo")
             : L10n.t("名称、Bundle ID 或仓库名"))
    }

    /// 顶部分段选择器 + 对应说明条（拆出 body，降低单表达式类型检查负担）。
    @ViewBuilder
    private var segmentHeader: some View {
        Picker(L10n.t("搜索范围"), selection: $segment) {
            ForEach(Segment.allCases) { option in
                Text(L10n.t(option.rawValue)).tag(option)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal)
        .padding(.vertical, 10)

        if segment == .external {
            externalBanner
        } else {
            internalBanner
        }
    }

    @ViewBuilder
    private var segmentContent: some View {
        if segment == .external {
            externalContent
        } else {
            internalContent
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                segmentHeader
                segmentContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .toolbarBackground(.regularMaterial, for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
            .navigationTitle(L10n.t("搜索"))
            .searchable(text: $viewModel.query, prompt: searchPrompt)
            .onAppear { consumePendingSearch() }
            .onChange(of: router.pendingSearchQuery) { _ in consumePendingSearch() }
            .onSubmit(of: .search) {
                if segment == .external {
                    Task { await viewModel.search() }
                } else {
                    // 内部搜索回车：把当前结果整体记入内部搜索历史
                    //（与外部搜索成功后记历史同一逻辑）。
                    let query = viewModel.query
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let found = localSearchResults(query: query).results
                    internalHistory.record(found.map(LocalHistoryEntry.init))
                }
            }
            .onChange(of: viewModel.query) { newValue in
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    viewModel.queryCleared()
                }
            }
            .onChange(of: segment) { newValue in
                if newValue == .internalSearch {
                    loadDownloadIPAInfos()
                }
            }
            .onChange(of: library.downloads) { _ in
                if segment == .internalSearch {
                    loadDownloadIPAInfos()
                }
            }
            .confirmationDialog(L10n.t("清空全部搜索历史？"), isPresented: $showClearHistoryConfirm,
                                titleVisibility: .visible) {
                Button(L10n.t("清空所有历史"), role: .destructive) { viewModel.clearHistory() }
                Button(L10n.t("取消"), role: .cancel) {}
            } message: {
                Text(L10n.f("共 %@ 条记录，清空后无法恢复。", String(describing: viewModel.history.count)))
            }
            .confirmationDialog(L10n.t("清空全部内部搜索历史？"),
                                isPresented: $showClearInternalHistoryConfirm,
                                titleVisibility: .visible) {
                Button(L10n.t("清空所有历史"), role: .destructive) {
                    internalHistory.clear()
                }
                Button(L10n.t("取消"), role: .cancel) {}
            } message: {
                Text(L10n.f("共 %@ 条记录，清空后无法恢复。", String(describing: internalHistory.entries.count)))
            }
            .alert(L10n.t("提示"), isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.errorMessage = nil } }
            )) {
                if (viewModel.errorMessage ?? "").contains("额度") {
                    Button(L10n.t("去设置填 Token")) {
                        viewModel.errorMessage = nil
                        settings.selectedTab = 4
                    }
                }
                Button(L10n.t("知道了"), role: .cancel) { viewModel.errorMessage = nil }
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
        }
    }

    // MARK: - 说明条

    /// 外部搜索说明条：借推荐语引用块的版式，换蓝色与推荐语的橙色区分。
    private var externalBanner: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "quote.opening")
                .font(.caption)
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("外部搜索 · GitHub"))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.blue)
                Text(L10n.t("搜索 App 以外的 GitHub 仓库/项目；也可粘贴仓库链接或 owner/repo 直接添加。结果只显示已确认最新 Release 带 IPA 的项目，没有 IPA 的会被过滤。"))
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.blue.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    /// 内部搜索说明条：同版式换青色，说明只查本机、不联网。
    private var internalBanner: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "quote.opening")
                .font(.caption)
                .foregroundStyle(.teal)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t("内部搜索 · 本机"))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.teal)
                Text(L10n.t("只搜本机已添加软件源的应用、已下载、收藏/监控项目，不联网。输入名称、Bundle ID 或仓库名即时出结果。"))
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.teal.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    // MARK: - 外部搜索（原有 GitHub 搜索与搜索历史，逻辑不变）

    @ViewBuilder
    private var externalContent: some View {
        if viewModel.isSearching {
            VStack(spacing: 12) {
                ProgressView()
                Text(L10n.t("正在搜索并验证 IPA 资产…"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !viewModel.results.isEmpty {
            ScrollView {
                LazyVStack(spacing: 14) {
                    if isWide {
                        ForEach(Array(viewModel.results.pairs().enumerated()),
                                id: \.offset) { _, pair in
                            HStack(alignment: .top, spacing: 14) {
                                ForEach(pair) { item in
                                    NavigationLink {
                                        DetailView(item: item)
                                    } label: {
                                        StoreCard(item: item)
                                    }
                                    .buttonStyle(.plain)
                                    .frame(maxWidth: .infinity,
                                           alignment: .top)
                                }
                                if pair.count == 1 {
                                    Color.clear.frame(maxWidth: .infinity)
                                }
                            }
                        }
                    } else {
                        ForEach(viewModel.results) { item in
                            NavigationLink {
                                DetailView(item: item)
                            } label: {
                                StoreCard(item: item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 14)
            }
        } else if !viewModel.history.isEmpty {
            historyList
        } else {
            ScrollView {
                EmptyStateView(
                    icon: "magnifyingglass",
                    title: viewModel.hasSearched ? L10n.t("没有结果") : L10n.t("搜索 IPA 项目"),
                    message: L10n.t("输入关键词搜索 GitHub，只显示最新 Release 带 IPA 的项目；也可以直接粘贴仓库链接或 owner/repo 手动添加。")
                )
                .padding(.top, 60)
            }
        }
    }

    /// 搜索历史：与精选相同的卡片，List 行承载以支持左划删除与长按清除。
    private var historyList: some View {
        List {
            Section {
                if isWide {
                    ForEach(Array(viewModel.history.pairs().enumerated()),
                            id: \.offset) { _, pair in
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(pair) { item in
                                historyCard(item)
                                    .frame(maxWidth: .infinity,
                                           alignment: .top)
                            }
                            if pair.count == 1 {
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16))
                    }
                } else {
                    ForEach(viewModel.history) { item in
                        historyCard(item)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    viewModel.removeHistory(item)
                                } label: {
                                    Label(L10n.t("删除"), systemImage: "trash")
                                }
                            }
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16))
                    }
                }
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L10n.f("搜索历史（%@）", String(describing: viewModel.history.count)))
                        Spacer()
                        Button(L10n.t("清空所有历史"), role: .destructive) {
                            showClearHistoryConfirm = true
                        }
                        .font(.caption.weight(.semibold))
                    }
                    Text(L10n.t("历史记录保存的是当时搜索结果的快照。点开后会按原关键词重新联网刷新，显示最新结果；无网络时显示保存的快照，标注时间为快照保存时间，可能不是最新结果。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .textCase(nil)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    /// 外部搜索历史卡片（窄屏单列 / 宽屏双列共用，左划删除仅窄屏）。
    /// 点开不再直接进快照详情：先按原关键词重新联网刷新（v1.5.2），
    /// 无网络/刷新失败回退快照并标注快照保存时间，见 HistoryRefreshView。
    private func historyCard(_ item: StoreItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            StoreCard(item: item)
            Text(historyMetaText(item))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 4)
        }
        .background(
            NavigationLink {
                HistoryRefreshView(viewModel: viewModel,
                                   snapshot: item,
                                   meta: viewModel.meta(for: item),
                                   isWide: isWide)
            } label: {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .opacity(0)
        )
        .contextMenu {
            Button(role: .destructive) {
                viewModel.removeHistory(item)
            } label: {
                Label(L10n.t("清除本条记录"), systemImage: "trash")
            }
        }
    }

    /// 历史卡片下的快照标注：原关键词 + 快照保存时间；
    /// 旧版本记录无元数据时如实标注未知。
    private func historyMetaText(_ item: StoreItem) -> String {
        if let meta = viewModel.meta(for: item) {
            return L10n.f("关键词「%@」· 快照保存于 %@", String(describing: meta.query), String(describing: SearchHistoryTime.text(meta.savedAt)))
        }
        return L10n.t("快照保存时间未知（旧版本记录）· 点开按仓库名重新联网刷新")
    }

    // MARK: - 内部搜索（只查本机，输入即出结果）

    /// 进入内部搜索时后台解析已下载 IPA 的应用名 / Bundle ID，
    /// 解析到一条刷新一条，匹配范围随之扩大；不阻塞输入与列表。
    private func loadDownloadIPAInfos() {
        for item in library.downloads {
            ipaInfoStore.loadIfNeeded(item: item, fileURL: library.fileURL(for: item))
        }
    }

    private var localSourceAppCount: Int {
        sourceStore.sources.reduce(0) { $0 + $1.apps.count }
    }

    private var internalContent: some View {
        let query: String = viewModel.query
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let search: (results: [LocalSearchEntry], total: Int) =
            localSearchResults(query: query)
        return Group {
            if query.isEmpty && !internalHistory.entries.isEmpty {
                internalHistoryList
            } else if query.isEmpty {
                ScrollView {
                    EmptyStateView(
                        icon: "internaldrive",
                        title: L10n.t("搜索本机应用"),
                        message: L10n.f("本机现有：已添加源应用 %@ 个、已下载 %@ 个、收藏/监控 %@ 个。输入名称、Bundle ID 或仓库名即时搜索，不联网。", String(describing: localSourceAppCount), String(describing: library.downloads.count), String(describing: library.tracked.count))
                    )
                    .padding(.top, 60)
                }
            } else if search.results.isEmpty {
                ScrollView {
                    VStack(spacing: 14) {
                        EmptyStateView(
                            icon: "magnifyingglass",
                            title: L10n.t("本地没有找到"),
                            message: L10n.t("内部搜索只查已添加源应用、已下载、收藏/监控项目。换个名称、Bundle ID 或仓库名试试，或切到外部搜索去 GitHub 找。")
                        )
                        Button(L10n.t("切到外部搜索")) {
                            segment = .external
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.top, 60)
                }
            } else {
                localResultsList(results: search.results, total: search.total)
            }
        }
    }

    private func localResultsList(results: [LocalSearchEntry], total: Int) -> some View {
        List {
            Section {
                if isWide {
                    ForEach(Array(results.pairs().enumerated()),
                            id: \.offset) { _, pair in
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(pair) { entry in
                                localRow(entry)
                                    .frame(maxWidth: .infinity,
                                           alignment: .top)
                            }
                            if pair.count == 1 {
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 5, leading: 16,
                                                  bottom: 5, trailing: 16))
                    }
                } else {
                    ForEach(results) { entry in
                        localRow(entry)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 5, leading: 16,
                                                      bottom: 5, trailing: 16))
                    }
                }
            } header: {
                Text(L10n.f("本地结果（%@）", String(describing: total)))
            } footer: {
                if total > results.count {
                    Text(L10n.f("结果较多，仅显示前 %@ 条，请细化关键词。", String(describing: results.count)))
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func localRow(_ entry: LocalSearchEntry) -> some View {
        HStack(spacing: 12) {
            RepoAvatar(urlString: entry.iconURL, fallbackKey: entry.fallbackKey, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let subtitle = entry.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if !entry.badges.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(entry.badges) { badge in
                            Badge(text: badge.text, color: badge.color)
                        }
                    }
                    .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if entry.hasDestination {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
        .contentShape(Rectangle())
        // 注意：这里不能挂 simultaneousGesture/TapGesture 记录历史——
        // 它会吞掉背景 NavigationLink 的点击，导致点行进不了详情
        // （v1.3.4 修复）。改在详情页出现时记录，见 localDestinationLink。
        .background(localDestinationLink(entry))
    }

    /// 点进对应详情（沿用现有导航方式）：
    /// 源应用进 SourceAppDetailView；GitHub 项目经 ProjectDetailLoaderView
    /// 加载验证后进 DetailView（与已下载/更新页一致）。
    /// 源已删除等无处可跳的条目不挂链接、行不可点。
    @ViewBuilder
    private func localDestinationLink(_ entry: LocalSearchEntry) -> some View {
        switch entry.destination {
        case .source(let source, let app):
            NavigationLink {
                SourceAppDetailView(sourceURL: source.url,
                                    appKey: app.key,
                                    snapshotSource: source,
                                    snapshotApp: app)
                    .onAppear {
                        // 点开条目即记入内部搜索历史（置顶去重，与外部一致）。
                        internalHistory.record([LocalHistoryEntry(entry)])
                    }
            } label: {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .opacity(0)
        case .github(let owner, let repo, let fullName):
            NavigationLink {
                ProjectDetailLoaderView(owner: owner, repo: repo, fullName: fullName)
                    .onAppear {
                        internalHistory.record([LocalHistoryEntry(entry)])
                    }
            } label: {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .opacity(0)
        case .none:
            EmptyView()
        }
    }

    /// 内部搜索历史：与外部搜索历史同一管理逻辑——卡片列表、
    /// 长按/左划删单条、清空全部（带确认）、去重置顶、上限 100。
    /// 历史条目按当前本机数据重新解析跳转目标，源已删则不可点。
    private var internalHistoryList: some View {
        List {
            Section {
                if isWide {
                    ForEach(Array(internalHistory.entries.pairs().enumerated()),
                            id: \.offset) { _, pair in
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(pair) { record in
                                localRow(entry(from: record))
                                    .contextMenu {
                                        Button(role: .destructive) {
                                            internalHistory.remove(record)
                                        } label: {
                                            Label(L10n.t("清除本条记录"), systemImage: "trash")
                                        }
                                    }
                                    .frame(maxWidth: .infinity,
                                           alignment: .top)
                            }
                            if pair.count == 1 {
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 5, leading: 16,
                                                  bottom: 5, trailing: 16))
                    }
                } else {
                    ForEach(internalHistory.entries) { record in
                        localRow(entry(from: record))
                            .contextMenu {
                                Button(role: .destructive) {
                                    internalHistory.remove(record)
                                } label: {
                                    Label(L10n.t("清除本条记录"), systemImage: "trash")
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    internalHistory.remove(record)
                                } label: {
                                    Label(L10n.t("删除"), systemImage: "trash")
                                }
                            }
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 5, leading: 16,
                                                      bottom: 5, trailing: 16))
                    }
                }
            } header: {
                HStack {
                    Text(L10n.f("搜索历史（%@）", String(describing: internalHistory.entries.count)))
                    Spacer()
                    Button(L10n.t("清空所有历史"), role: .destructive) {
                        showClearInternalHistoryConfirm = true
                    }
                    .font(.caption.weight(.semibold))
                    .textCase(nil)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    /// 历史快照 → 可展示/可跳转条目（徽章颜色按文案还原）。
    private func entry(from record: LocalHistoryEntry) -> LocalSearchEntry {
        let destination: LocalDestination
        switch record.destKind {
        case "source":
            if let sourceURL = record.sourceURL, let appKey = record.appKey,
               let source = sourceStore.source(url: sourceURL),
               let app = sourceStore.app(sourceURL: sourceURL, key: appKey) {
                destination = .source(source, app)
            } else {
                destination = .none
            }
        case "github":
            if let owner = record.owner, let repo = record.repo {
                destination = .github(owner: owner, repo: repo,
                                      fullName: record.fullName
                                          ?? "\(owner)/\(repo)")
            } else {
                destination = .none
            }
        default:
            destination = .none
        }
        return LocalSearchEntry(
            id: record.id,
            title: record.title,
            subtitle: record.subtitle,
            iconURL: record.iconURL,
            fallbackKey: record.fallbackKey,
            badges: record.badgeTexts.map {
                LocalBadge(text: $0, color: Self.badgeColor($0))
            },
            searchFields: [],
            destination: destination
        )
    }

    private static func badgeColor(_ text: String) -> Color {
        switch text {
        case "已下载": return .green
        case "收藏": return .pink
        case "监控": return .indigo
        case "已暂停", "软件源已删除": return .gray
        default: return .teal
        }
    }

    /// 本地聚合搜索：已添加源应用 + 已下载 + 收藏/监控，按身份去重合并，
    /// 同一应用在多处出现时只出一行、来源徽章叠加
    /// （源名 / 已下载 / 收藏 / 监控）。名称 / Bundle ID / 仓库名子串匹配，
    /// 多个空格分隔的词须全部命中；名称精确/前缀命中排前面。
    private func localSearchResults(query: String)
        -> (results: [LocalSearchEntry], total: Int) {
        let tokens = query.lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        guard !tokens.isEmpty else { return ([], 0) }

        var byID: [String: LocalSearchEntry] = [:]
        var order: [String] = []

        func merge(_ candidate: LocalSearchEntry) {
            if var existing = byID[candidate.id] {
                for badge in candidate.badges
                where !existing.badges.contains(where: { $0.text == badge.text }) {
                    existing.badges.append(badge)
                }
                if existing.subtitle == nil { existing.subtitle = candidate.subtitle }
                if existing.iconURL == nil { existing.iconURL = candidate.iconURL }
                existing.searchFields += candidate.searchFields
                if !existing.hasDestination { existing.destination = candidate.destination }
                byID[candidate.id] = existing
            } else {
                byID[candidate.id] = candidate
                order.append(candidate.id)
            }
        }

        func sourceEntryID(sourceURL: String, appKey: String) -> String {
            "source|\(sourceURL.lowercased())|\(appKey)"
        }

        // 1) 已添加源应用（SourceStore 缓存，含已停用监控的源，应用仍可浏览）。
        //    顺带建下载链接 / 应用名索引，供已下载的源记录归并到同一行。
        var entryIDByDownloadURL: [String: String] = [:]
        var entryIDsByAppName: [String: [String]] = [:]
        for source in sourceStore.sources {
            for app in source.apps {
                let id = sourceEntryID(sourceURL: source.url, appKey: app.key)
                var subtitleParts: [String] = []
                if let bundleID = app.bundleIdentifier, !bundleID.isEmpty {
                    subtitleParts.append(bundleID)
                } else if let developer = app.developerName, !developer.isEmpty {
                    subtitleParts.append(developer)
                }
                if let latest = app.latestVersion,
                   !latest.version.trimmingCharacters(in: .whitespaces).isEmpty {
                    subtitleParts.append("v\(latest.version)")
                }
                merge(LocalSearchEntry(
                    id: id,
                    title: app.name,
                    subtitle: subtitleParts.isEmpty ? nil
                        : subtitleParts.joined(separator: " · "),
                    iconURL: app.iconURL ?? source.iconURL,
                    fallbackKey: app.name,
                    badges: [LocalBadge(text: Self.truncatedBadge(source.name),
                                        color: .teal)],
                    searchFields: ([app.name, app.bundleIdentifier, app.key,
                                    app.developerName] as [String?]).compactMap { $0 },
                    destination: .source(source, app)
                ))
                for version in app.versions {
                    entryIDByDownloadURL[version.downloadURL.lowercased()] = id
                }
                entryIDsByAppName[app.name.lowercased(), default: []].append(id)
            }
        }

        // 2) 收藏 / 监控（LibraryStore tracked）：源条目归并到源应用行，
        //    GitHub 条目按 owner/repo 建行；源已删除/应用已不在源里时
        //    单独成行、无处可跳（与更新页一致）。
        for item in library.tracked {
            var badges: [LocalBadge] = []
            if item.isFavorite {
                badges.append(LocalBadge(text: "收藏", color: .pink))
            }
            if item.isMonitoring {
                badges.append(LocalBadge(text: "监控", color: .indigo))
                if item.isPaused {
                    badges.append(LocalBadge(text: "已暂停", color: .gray))
                }
            }
            if item.isSourceItem {
                if let sourceURL = item.sourceURL, let appKey = item.sourceAppKey,
                   sourceStore.app(sourceURL: sourceURL, key: appKey) != nil {
                    merge(LocalSearchEntry(
                        id: sourceEntryID(sourceURL: sourceURL, appKey: appKey),
                        title: item.repoFullName,
                        subtitle: item.bundleIdentifier,
                        iconURL: item.avatarURL,
                        fallbackKey: item.repoFullName,
                        badges: badges,
                        searchFields: ([item.repoFullName, item.bundleIdentifier]
                            as [String?]).compactMap { $0 },
                        destination: .none
                    ))
                } else {
                    merge(LocalSearchEntry(
                        id: "tracked|\(item.id)",
                        title: item.repoFullName,
                        subtitle: item.bundleIdentifier.map { L10n.f("%@ · 软件源已删除", String(describing: $0)) }
                            ?? L10n.t("软件源已删除"),
                        iconURL: item.avatarURL,
                        fallbackKey: item.repoFullName,
                        badges: [LocalBadge(text: "软件源已删除", color: .gray)] + badges,
                        searchFields: ([item.repoFullName, item.bundleIdentifier]
                            as [String?]).compactMap { $0 },
                        destination: .none
                    ))
                }
            } else {
                let subtitle = item.knownTag.isEmpty
                    ? item.repoFullName
                    : "\(item.repoFullName) · \(item.knownTag)"
                merge(LocalSearchEntry(
                    id: "github|\(item.id)",
                    title: item.repo,
                    subtitle: subtitle,
                    iconURL: item.avatarURL,
                    fallbackKey: item.repoFullName,
                    badges: badges,
                    searchFields: ([item.repo, item.repoFullName, item.owner,
                                    item.bundleIdentifier] as [String?])
                        .compactMap { $0 },
                    destination: .github(owner: item.owner, repo: item.repo,
                                          fullName: item.repoFullName)
                ))
            }
        }

        // 3) 已下载：GitHub 记录归并到仓库行；源记录先按下载链接、
        //    再按唯一应用名归并到源应用行；归并不到的源记录单独成行。
        //    IPA 解析到的真实应用名 / Bundle ID 一并纳入匹配。
        for item in library.downloads {
            let info = ipaInfoStore.info(for: item, fileURL: library.fileURL(for: item))
            let fields: [String] = ([item.assetName, item.fileName, item.repo,
                                     item.repoFullName, item.owner,
                                     info?.displayName, info?.bundleID]
                as [String?]).compactMap { $0 }
            let badge = LocalBadge(text: "已下载", color: .green)
            if library.isSourceDownloadRecord(item) {
                let matchedID: String? =
                    entryIDByDownloadURL[item.downloadURL.lowercased()]
                    ?? entryIDsByAppName[item.repoFullName.lowercased()]
                        .flatMap { $0.count == 1 ? $0.first : nil }
                if let matchedID {
                    merge(LocalSearchEntry(
                        id: matchedID,
                        title: item.repoFullName,
                        subtitle: nil,
                        iconURL: item.avatarURL,
                        fallbackKey: item.repoFullName,
                        badges: [badge],
                        searchFields: fields,
                        destination: .none
                    ))
                } else {
                    let tag = item.tag.trimmingCharacters(in: .whitespaces)
                    merge(LocalSearchEntry(
                        id: "download|\(item.id)",
                        title: info?.displayName ?? item.repoFullName,
                        subtitle: tag.isEmpty ? L10n.t("软件源下载")
                            : L10n.f("软件源下载 · %@", String(describing: tag)),
                        iconURL: item.avatarURL,
                        fallbackKey: item.repoFullName,
                        badges: [badge],
                        searchFields: fields,
                        destination: .none
                    ))
                }
            } else {
                let tag = item.tag.trimmingCharacters(in: .whitespaces)
                merge(LocalSearchEntry(
                    id: "github|\(item.owner.lowercased())/\(item.repo.lowercased())",
                    title: item.repo,
                    subtitle: tag.isEmpty ? item.repoFullName
                        : "\(item.repoFullName) · \(tag)",
                    iconURL: item.avatarURL,
                    fallbackKey: item.repoFullName,
                    badges: [badge],
                    searchFields: fields,
                    destination: .github(owner: item.owner, repo: item.repo,
                                          fullName: item.repoFullName)
                ))
            }
        }

        // 4) 匹配与排序：全部词命中才入选；标题精确/前缀/包含依次靠前。
        let joinedQuery = tokens.joined(separator: " ")
        // 徽章统一排序：源名 → 已下载 → 收藏 → 监控 → 其余状态。
        func badgeRank(_ text: String) -> Int {
            switch text {
            case "已下载": return 1
            case "收藏": return 2
            case "监控": return 3
            case "已暂停", "软件源已删除": return 4
            default: return 0
            }
        }
        var scored: [(score: Int, entry: LocalSearchEntry)] = []
        for id in order {
            guard var entry = byID[id] else { continue }
            entry.badges.sort { badgeRank($0.text) < badgeRank($1.text) }
            let haystack = ([entry.title] + entry.searchFields)
                .joined(separator: "\n").lowercased()
            guard tokens.allSatisfy({ haystack.contains($0) }) else { continue }
            let title = entry.title.lowercased()
            let score: Int
            if title == joinedQuery {
                score = 0
            } else if title.hasPrefix(joinedQuery) {
                score = 1
            } else if title.contains(joinedQuery) {
                score = 2
            } else {
                score = 3
            }
            scored.append((score, entry))
        }
        scored.sort {
            if $0.score != $1.score { return $0.score < $1.score }
            return $0.entry.title.localizedStandardCompare($1.entry.title)
                == .orderedAscending
        }
        let limit = 300
        return (Array(scored.prefix(limit).map { $0.entry }), scored.count)
    }

    /// 源名徽章截断，避免长源名把一行徽章挤爆。
    private static func truncatedBadge(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 14 else { return trimmed.isEmpty ? L10n.t("软件源") : trimmed }
        return String(trimmed.prefix(14)) + "…"
    }
}

// MARK: - 内部搜索条目

private struct LocalBadge: Identifiable {
    let text: String
    let color: Color
    var id: String { text }
}

private enum LocalDestination {
    case source(SoftwareSource, SourceApp)
    case github(owner: String, repo: String, fullName: String)
    case none
}

private struct LocalSearchEntry: Identifiable {
    let id: String
    var title: String
    var subtitle: String?
    var iconURL: String?
    var fallbackKey: String
    var badges: [LocalBadge] = []
    var searchFields: [String] = []
    var destination: LocalDestination = .none

    var hasDestination: Bool {
        if case .none = destination { return false }
        return true
    }
}

// MARK: - 内部搜索历史（v1.3.3）

/// 内部搜索历史快照：只存可编码字段，跳转目标打开时按本机数据还原。
/// 新字段一律可选，旧文件缺字段也能解码。
private struct LocalHistoryEntry: Codable, Identifiable {
    var id: String
    var title: String
    var subtitle: String?
    var iconURL: String?
    var fallbackKey: String
    var badgeTexts: [String]
    var destKind: String
    var sourceURL: String?
    var appKey: String?
    var owner: String?
    var repo: String?
    var fullName: String?

    init(_ entry: LocalSearchEntry) {
        id = entry.id
        title = entry.title
        subtitle = entry.subtitle
        iconURL = entry.iconURL
        fallbackKey = entry.fallbackKey
        badgeTexts = entry.badges.map { $0.text }
        switch entry.destination {
        case .source(let source, let app):
            destKind = "source"
            sourceURL = source.url
            appKey = app.key
        case .github(let owner, let repo, let fullName):
            destKind = "github"
            self.owner = owner
            self.repo = repo
            self.fullName = fullName
        case .none:
            destKind = "none"
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, title, subtitle, iconURL, fallbackKey, badgeTexts
        case destKind, sourceURL, appKey, owner, repo, fullName
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        iconURL = try container.decodeIfPresent(String.self, forKey: .iconURL)
        fallbackKey = try container.decodeIfPresent(String.self,
                                                    forKey: .fallbackKey)
            ?? title
        badgeTexts = try container.decodeIfPresent([String].self,
                                                   forKey: .badgeTexts) ?? []
        destKind = try container.decodeIfPresent(String.self,
                                                 forKey: .destKind) ?? "none"
        sourceURL = try container.decodeIfPresent(String.self, forKey: .sourceURL)
        appKey = try container.decodeIfPresent(String.self, forKey: .appKey)
        owner = try container.decodeIfPresent(String.self, forKey: .owner)
        repo = try container.decodeIfPresent(String.self, forKey: .repo)
        fullName = try container.decodeIfPresent(String.self, forKey: .fullName)
    }
}

/// 内部搜索历史存储：与外部搜索历史完全独立（独立文件），
/// 管理逻辑一致——新记录整体置顶、同项目去重、上限 100、
/// 删单条、清空全部。
@MainActor
private final class InternalSearchHistoryStore: ObservableObject {
    @Published private(set) var entries: [LocalHistoryEntry] = []

    private static let limit = 100
    private static let fileName = "internal-search-history.json"

    init() {
        entries = Self.load()
    }

    func record(_ items: [LocalHistoryEntry]) {
        guard !items.isEmpty else { return }
        let newIDs = Set(items.map { $0.id })
        entries = Array((items + entries.filter { !newIDs.contains($0.id) })
            .prefix(Self.limit))
        persist()
    }

    func remove(_ item: LocalHistoryEntry) {
        entries.removeAll { $0.id == item.id }
        persist()
    }

    func clear() {
        entries = []
        persist()
    }

    private static var fileURL: URL {
        LibraryStore.documentsDirectory.appendingPathComponent(fileName)
    }

    private static func load() -> [LocalHistoryEntry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return (try? JSONDecoder().decode([LocalHistoryEntry].self,
                                          from: data)) ?? []
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(entries) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
    }
}

// MARK: - 搜索历史点开刷新（v1.5.2）

/// 快照时间标注格式：yyyy-MM-dd HH:mm（本地时区）。
enum SearchHistoryTime {
    static func text(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}

/// 历史记录点开后的页面：按原关键词重新联网刷新，显示最新结果；
/// 无网络/刷新失败/最新结果为空时回退保存的快照，标注快照保存时间。
/// 刷新成功同时用最新结果更新历史快照（与重新搜索同一规则）。
/// 旧版本记录无原关键词时按仓库全名（owner/repo）刷新定位该项目。
private struct HistoryRefreshView: View {
    @ObservedObject var viewModel: SearchViewModel
    let snapshot: StoreItem
    let meta: SearchHistoryMeta?
    var isWide: Bool = false

    private enum Phase {
        case loading
        case fresh([StoreItem], Date)
        case snapshot(reason: String)
    }

    @State private var phase: Phase = .loading
    @State private var isRefreshing = false

    private var query: String {
        meta?.query ?? snapshot.repo.fullName
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                switch phase {
                case .loading:
                    loadingSection
                    snapshotCard
                case .fresh(let items, let refreshedAt):
                    freshHeader(count: items.count, refreshedAt: refreshedAt)
                    resultCards(items)
                case .snapshot(let reason):
                    snapshotHeader(reason: reason)
                    snapshotCard
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 14)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(L10n.t("搜索历史"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
    }

    private var loadingSection: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(L10n.f("正在按原关键词「%@」重新联网刷新…", String(describing: query)))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func freshHeader(count: Int, refreshedAt: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L10n.f("已按原关键词「%@」重新联网刷新", String(describing: query)))
                .font(.subheadline.weight(.semibold))
            Text(L10n.f("最新结果 %@ 条 · 刷新于 %@", String(describing: count), String(describing: SearchHistoryTime.text(refreshedAt))))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func snapshotHeader(reason: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(L10n.t("当前显示的是保存的快照，可能不是最新结果"),
                  systemImage: "clock.arrow.circlepath")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
            Text(reason)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let meta {
                Text(L10n.f("快照保存于 %@ · 原关键词「%@」", String(describing: SearchHistoryTime.text(meta.savedAt)), String(describing: meta.query)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(L10n.t("快照保存时间未知（旧版本记录）"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button(L10n.t("重新联网刷新")) {
                Task { await refresh() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(isRefreshing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 快照卡片：点开进快照详情（离线也能看当时记录的版本与资产）。
    private var snapshotCard: some View {
        NavigationLink {
            DetailView(item: snapshot)
        } label: {
            StoreCard(item: snapshot)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func resultCards(_ items: [StoreItem]) -> some View {
        if isWide {
            ForEach(Array(items.pairs().enumerated()),
                    id: \.offset) { _, pair in
                HStack(alignment: .top, spacing: 14) {
                    ForEach(pair) { item in
                        resultCard(item)
                            .frame(maxWidth: .infinity, alignment: .top)
                    }
                    if pair.count == 1 {
                        Color.clear.frame(maxWidth: .infinity)
                    }
                }
            }
        } else {
            ForEach(items) { item in
                resultCard(item)
            }
        }
    }

    private func resultCard(_ item: StoreItem) -> some View {
        NavigationLink {
            DetailView(item: item)
        } label: {
            StoreCard(item: item)
        }
        .buttonStyle(.plain)
    }

    @MainActor
    private func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        if case .snapshot = phase {
            // 手动重试时保留快照展示，只转按钮状态，不闪回加载页。
        } else {
            phase = .loading
        }
        defer { isRefreshing = false }
        do {
            let outcome = try await SearchViewModel.performSearch(text: query)
            if let emptyMessage = outcome.emptyMessage {
                phase = .snapshot(
                    reason: L10n.f("已联网刷新，但最新结果为空：%@", String(describing: emptyMessage)))
            } else {
                phase = .fresh(outcome.items, Date())
                viewModel.recordRefreshedHistory(outcome.items, query: query)
            }
        } catch is CancellationError {
            // 页面已离开，静默。
        } catch {
            let message = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
            phase = .snapshot(reason: L10n.f("联网刷新失败：%@", String(describing: message)))
        }
    }
}
