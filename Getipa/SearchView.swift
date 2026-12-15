import SwiftUI

@MainActor
final class SearchViewModel: ObservableObject {
    @Published var query = ""
    @Published private(set) var results: [StoreItem] = []
    @Published private(set) var isSearching = false
    @Published var errorMessage: String?
    @Published private(set) var hasSearched = false
    /// 搜索历史：成功搜到的项目快照，新搜索的在最上方，上限 100 条。
    @Published private(set) var history: [StoreItem] = []

    private let api = GitHubAPI.shared
    private static let historyLimit = 100
    private static let historyFile = "search-history.json"

    init() {
        history = Self.loadHistory()
    }

    func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSearching else { return }
        isSearching = true
        hasSearched = true
        defer { isSearching = false }
        let includePrerelease = AppSettings.shared.includePrerelease
        do {
            // 粘贴的是仓库链接 / owner/repo 时直接定位单个仓库
            if let ref = RepoRefParser.parse(text), text.contains("/") {
                let repo = try await api.repository(owner: ref.owner, repo: ref.repo)
                if let item = try await api.verifiedStoreItem(repo: repo, includePrerelease: includePrerelease) {
                    results = [item]
                    recordHistory(results)
                } else {
                    results = []
                    errorMessage = "\(repo.fullName) 的最新 Release 没有 IPA 资产，已按规则过滤。"
                }
                return
            }
            let repos = try await api.searchRepositories(
                query: "\(text) archived:false fork:false", perPage: 30)
            results = try await api.verifiedStoreItems(
                repos: repos, includePrerelease: includePrerelease, maxResults: 20)
            if results.isEmpty {
                errorMessage = "没有找到最新 Release 带 IPA 的项目，换个关键词试试，或直接粘贴仓库链接。"
            } else {
                recordHistory(results)
            }
        } catch {
            results = []
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// 清空输入时回到历史视图。
    func queryCleared() {
        results = []
        hasSearched = false
    }

    // MARK: - 搜索历史

    /// 本次结果整体置顶（保持结果内顺序），旧记录中同项目移除去重，超上限截尾。
    private func recordHistory(_ items: [StoreItem]) {
        guard !items.isEmpty else { return }
        let newIDs = Set(items.map { $0.id })
        history = Array((items + history.filter { !newIDs.contains($0.id) })
            .prefix(Self.historyLimit))
        persistHistory()
    }

    func removeHistory(_ item: StoreItem) {
        history.removeAll { $0.id == item.id }
        persistHistory()
    }

    func clearHistory() {
        history = []
        persistHistory()
    }

    private static var historyURL: URL {
        LibraryStore.documentsDirectory.appendingPathComponent(historyFile)
    }

    private static func loadHistory() -> [StoreItem] {
        guard let data = try? Data(contentsOf: historyURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([StoreItem].self, from: data)) ?? []
    }

    private func persistHistory() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(history) else { return }
        try? data.write(to: Self.historyURL, options: .atomic)
    }
}

struct SearchView: View {
    @StateObject private var viewModel = SearchViewModel()
    @ObservedObject private var settings = AppSettings.shared
    @State private var showClearHistoryConfirm = false

    var body: some View {
        NavigationView {
            Group {
                if viewModel.isSearching {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在搜索并验证 IPA 资产…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !viewModel.results.isEmpty {
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            ForEach(viewModel.results) { item in
                                NavigationLink {
                                    DetailView(item: item)
                                } label: {
                                    StoreCard(item: item)
                                }
                                .buttonStyle(.plain)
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
                            title: viewModel.hasSearched ? "没有结果" : "搜索 IPA 项目",
                            message: "输入关键词搜索 GitHub，只显示最新 Release 带 IPA 的项目；也可以直接粘贴仓库链接或 owner/repo 手动添加。"
                        )
                        .padding(.top, 60)
                    }
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("搜索")
            .searchable(text: $viewModel.query, prompt: "关键词、仓库链接或 owner/repo")
            .onSubmit(of: .search) {
                Task { await viewModel.search() }
            }
            .onChange(of: viewModel.query) { newValue in
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    viewModel.queryCleared()
                }
            }
            .confirmationDialog("清空全部搜索历史？", isPresented: $showClearHistoryConfirm,
                                titleVisibility: .visible) {
                Button("清空所有历史", role: .destructive) { viewModel.clearHistory() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("共 \(viewModel.history.count) 条记录，清空后无法恢复。")
            }
            .alert("提示", isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.errorMessage = nil } }
            )) {
                if (viewModel.errorMessage ?? "").contains("额度") {
                    Button("去设置填 Token") {
                        viewModel.errorMessage = nil
                        settings.selectedTab = 4
                    }
                }
                Button("知道了", role: .cancel) { viewModel.errorMessage = nil }
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
        }
    }

    /// 搜索历史：与精选相同的卡片，List 行承载以支持左划删除与长按清除。
    private var historyList: some View {
        List {
            Section {
                ForEach(viewModel.history) { item in
                    StoreCard(item: item)
                        .background(
                            NavigationLink {
                                DetailView(item: item)
                            } label: {
                                EmptyView()
                            }
                            .opacity(0)
                        )
                        .contextMenu {
                            Button(role: .destructive) {
                                viewModel.removeHistory(item)
                            } label: {
                                Label("清除本条记录", systemImage: "trash")
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                viewModel.removeHistory(item)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16))
                }
            } header: {
                HStack {
                    Text("搜索历史（\(viewModel.history.count)）")
                    Spacer()
                    Button("清空所有历史", role: .destructive) {
                        showClearHistoryConfirm = true
                    }
                    .font(.caption.weight(.semibold))
                    .textCase(nil)
                }
            }
        }
        .listStyle(.plain)
    }
}
