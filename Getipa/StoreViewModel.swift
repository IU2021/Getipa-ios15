import Foundation

/// 商店双链路数据：热门精选（自动）+ 少年歌行pro推荐（人工）。
///
/// 热门精选机制（v1.0.2 重构，v1.0.3 改冷却制）：
/// - 候选池只增不减地累积（本地缓存）；展示过的项目记录展示时间戳，
///   10 小时冷却期内「换一批」不重复出现，过期后可再次被推荐，
///   不是永久屏蔽。
/// - 用户手动「屏蔽」的项目永不主动出现在热门精选（持久化屏蔽名单），
///   手动搜索不受影响；可在详情页或设置里解除屏蔽。
/// - 池中可展示（未屏蔽且不在冷却期）不足一页时自动扩池：按一组搜索
///   查询逐页拉候选、逐批验证 IPA 后入池（已验证过的不再重复验证）。
/// - 扩池也凑不满时，才提前复用冷却中最早展示过的项目并给出提示。
/// - 所有刷新/扩池工作都跑在 viewModel 持有的 unstructured Task 里，
///   SwiftUI refreshable 的任务被视图重建取消时不会传导进来，
///   取消类错误一律静默，不再弹「网络请求失败。已取消。」。
@MainActor
final class StoreViewModel: ObservableObject {
    enum Track: String, CaseIterable, Identifiable {
        case hot = "热门精选"
        case recommended = "少年歌行pro推荐"
        var id: String { rawValue }
    }

    @Published var track: Track = .hot
    /// 当前展示的一批热门精选（条数由设置 hotPageSize 决定）。
    @Published private(set) var hotItems: [StoreItem] = []
    /// 热门候选池：累积增长，「换一批」从池中未展示过的里面抽。
    private(set) var hotPool: [StoreItem] = []
    @Published private(set) var recommendedItems: [StoreItem] = []
    @Published private(set) var isLoadingHot = false
    @Published private(set) var isLoadingRecommended = false
    /// 「换一批」/扩池进行中（按钮加载态、防重复点击）。
    @Published private(set) var isShufflingHot = false
    @Published var errorMessage: String?
    /// 非错误提示（如已看完一轮），内嵌展示在热门页，不弹窗。
    @Published private(set) var hotNotice: String?
    @Published private(set) var hotFromCache = false

    private let api = GitHubAPI.shared
    private var didLoad = false

    // 脱离视图生命周期的后台任务（去重：已有在跑就等待同一个）。
    private var hotRefreshTask: Task<Void, Never>?
    private var recommendedRefreshTask: Task<Void, Never>?
    private var shuffleTask: Task<Void, Never>?

    /// 已展示项目 -> 展示时间（持久化）。10 小时冷却期内不重复出现，
    /// 过期后可再次被推荐。
    private var shownAt: [String: Date] = HotHistoryStore.loadShownAt()
    static let cooldownInterval: TimeInterval = 10 * 3600
    /// 用户屏蔽名单（持久化）：永不主动出现在热门精选，搜索不受影响。
    private(set) var blockedIDs: Set<String> = HotBlockStore.loadIDs()
    /// 已验证过（无论是否带 IPA）的仓库 ID，避免重复消耗 API 额度。
    private var checkedIDs: Set<String> = HotHistoryStore.loadCheckedIDs()
    /// 待验证候选队列（搜索拉到但还没验证的仓库，持久化）。
    private var pendingCandidates: [GHRepository] = HotCache.loadPending()
    /// 扩池游标：当前查询下标与页码（持久化，重启后接着扩）。
    private var expandQueryIndex: Int = HotHistoryStore.loadExpandCursor().queryIndex
    private var expandPage: Int = HotHistoryStore.loadExpandCursor().page

    /// 内置种子：首次安装且无缓存/限流时，先验证这些仓库兜底展示。
    /// 它们仍会走「最新 Release 带 IPA 才展示」的验证，不合格自动过滤。
    private let seedRefs: [RepoRef] = [
        RepoRef(owner: "SideStore", repo: "SideStore"),
        RepoRef(owner: "LiveContainer", repo: "LiveContainer"),
        RepoRef(owner: "khcrysalis", repo: "Feather"),
        RepoRef(owner: "utmapp", repo: "UTM"),
        RepoRef(owner: "StephenDev0", repo: "StikDebug"),
        RepoRef(owner: "sngxpro3", repo: "t9-dialer"),
    ]

    /// 扩池搜索查询组：从高热度到长尾逐组推进，每组最多翻 3 页（每页 50）。
    private let expansionQueries: [String] = [
        "topic:ios stars:>300 archived:false fork:false",
        "topic:iphone stars:>100 archived:false fork:false",
        "topic:ipa stars:>50 archived:false fork:false",
        "topic:ios-app stars:>50 archived:false fork:false",
        "topic:sideload stars:>20 archived:false fork:false",
        "topic:altstore archived:false fork:false",
        "topic:trollstore archived:false fork:false",
        "language:Swift topic:ios stars:>100 archived:false fork:false",
        "topic:ios stars:>100 archived:false fork:false",
        "topic:iphone stars:>30 archived:false fork:false",
        "language:Swift stars:>2000 archived:false fork:false",
    ]
    private let expansionPerPage = 50
    private let expansionMaxPage = 3

    // MARK: - 入口

    func loadIfNeeded() async {
        guard !didLoad else { return }
        didLoad = true
        // 先读缓存立刻展示，再后台刷新
        if let cached = HotCache.load() {
            hotPool = cached
            hotFromCache = true
            drawInitialBatch()
        }
        async let hot: Void = refreshHot()
        async let rec: Void = refreshRecommended()
        _ = await (hot, rec)
    }

    /// 下拉刷新入口。实际工作在 viewModel 持有的任务里跑，
    /// refreshable 任务被取消也不会中断刷新，更不会误报「已取消」。
    func refreshCurrent() async {
        switch track {
        case .hot: await refreshHot(force: true)
        case .recommended: await refreshRecommended()
        }
    }

    /// 商店页出现 / 切回热门链路时调用：按当前设置条数校准展示，
    /// 条数变大而未展示池不足时自动扩池补足（修复改设置不生效）。
    func storeAppeared() {
        guard didLoad, track == .hot else { return }
        refreshBlocked()
        Task { await self.ensureHotDisplay() }
    }

    /// 从详情页/设置改过屏蔽名单后同步：被屏蔽的立刻从当前批移除。
    func refreshBlocked() {
        blockedIDs = HotBlockStore.loadIDs()
        hotItems.removeAll { blockedIDs.contains($0.id) }
    }

    // MARK: - 热门精选：刷新

    func refreshHot(force: Bool = false) async {
        await startHotRefresh(force: force).value
    }

    private func startHotRefresh(force: Bool) -> Task<Void, Never> {
        if let running = hotRefreshTask { return running }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performRefreshHot(force: force)
            self.hotRefreshTask = nil
        }
        hotRefreshTask = task
        return task
    }

    private func performRefreshHot(force: Bool) async {
        if !force, HotCache.isFresh(), !hotItems.isEmpty {
            return
        }
        isLoadingHot = true
        defer { isLoadingHot = false }
        let includePrerelease = AppSettings.shared.includePrerelease
        do {
            // GitHub 搜索无法直接筛「Release 带 IPA」，先按热度搜 iOS 相关仓库，再逐个验证。
            let repos = try await api.searchRepositories(
                query: expansionQueries[0], perPage: expansionPerPage, page: 1
            )
            // 刷新已拉过第一组第一页，扩池游标至少推进到第二页，避免重复拉。
            if expandQueryIndex == 0, expandPage < 2 {
                expandPage = 2
                persistExpandCursor()
            }
            enqueueCandidates(repos)
            // 验证到池里至少有 30 条（或候选耗尽），其余候选留队列供扩池。
            try await verifyPending(untilPoolCount: 30, includePrerelease: includePrerelease)
            if hotPool.isEmpty {
                try await loadSeeds(includePrerelease: includePrerelease)
            }
            hotFromCache = false
            persistPool()
            if force {
                // 下拉刷新：优先展示一批没看过的；没有新的就保持当前批。
                await drawFreshBatchOrKeep()
            } else {
                await ensureHotDisplay()
            }
        } catch is CancellationError {
            // 取消不是错误，静默。
            return
        } catch {
            // 离线/限流：有缓存就继续展示缓存；完全没数据再试种子并报错提示。
            if hotPool.isEmpty {
                try? await loadSeeds(includePrerelease: includePrerelease)
                drawInitialBatch()
            } else {
                hotFromCache = true
            }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func loadSeeds(includePrerelease: Bool) async throws {
        var repos: [GHRepository] = []
        for ref in seedRefs {
            if let repo = try? await api.repository(owner: ref.owner, repo: ref.repo) {
                repos.append(repo)
            }
        }
        enqueueCandidates(repos)
        try await verifyPending(untilPoolCount: AppSettings.shared.hotPageSize,
                                includePrerelease: includePrerelease)
    }

    // MARK: - 热门精选：展示批次

    /// 可展示池：未被屏蔽，且不在 10 小时冷却期内（从未展示或已过期）。
    private var eligiblePool: [StoreItem] {
        let cutoff = Date().addingTimeInterval(-Self.cooldownInterval)
        return hotPool.filter { item in
            guard !blockedIDs.contains(item.id) else { return false }
            guard let shown = shownAt[item.id] else { return true }
            return shown < cutoff
        }
    }

    /// 冷却中池（未屏蔽、10 小时内展示过），按展示时间从早到晚排，
    /// 扩池也凑不满一页时优先复用最早看过的。
    private var coolingPool: [StoreItem] {
        let cutoff = Date().addingTimeInterval(-Self.cooldownInterval)
        return hotPool
            .filter { item in
                guard !blockedIDs.contains(item.id),
                      let shown = shownAt[item.id] else { return false }
                return shown >= cutoff
            }
            .sorted { (shownAt[$0.id] ?? .distantPast) < (shownAt[$1.id] ?? .distantPast) }
    }

    private func markShown(_ items: [StoreItem]) {
        guard !items.isEmpty else { return }
        let now = Date()
        for item in items {
            shownAt[item.id] = now
        }
        HotHistoryStore.saveShownAt(shownAt)
    }

    /// 首次/缓存展示：从可展示池抽一页；都在冷却中则复用最早看过的；
    /// 全部被屏蔽则展示为空（设置里解除屏蔽后恢复）。
    private func drawInitialBatch() {
        let size = AppSettings.shared.hotPageSize
        let eligible = eligiblePool
        if !eligible.isEmpty {
            hotItems = Array(eligible.shuffled().prefix(size))
        } else {
            hotItems = Array(coolingPool.prefix(size))
        }
        markShown(hotItems)
    }

    /// 下拉刷新后：有可展示的就换一批新的展示，否则保持当前批。
    private func drawFreshBatchOrKeep() async {
        let size = AppSettings.shared.hotPageSize
        if eligiblePool.count < size {
            await runExpansion(untilUnseen: size)
        }
        let eligible = eligiblePool
        guard !eligible.isEmpty else {
            await ensureHotDisplay()
            return
        }
        hotNotice = nil
        hotItems = Array(eligible.shuffled().prefix(size))
        markShown(hotItems)
    }

    /// 校准当前展示到设置条数：多了裁剪，少了从可展示池补，
    /// 可展示不足先扩池，扩池耗尽才提前复用冷却中最早看过的补齐。
    func ensureHotDisplay() async {
        refreshBlocked()
        let size = AppSettings.shared.hotPageSize
        if hotItems.count > size {
            hotItems = Array(hotItems.prefix(size))
            return
        }
        guard hotItems.count < size, !hotPool.isEmpty || !pendingCandidates.isEmpty
                || !expansionExhausted else { return }
        let needed = size - hotItems.count
        if eligiblePool.count < needed {
            await runExpansion(untilUnseen: needed)
        }
        var additions = Array(eligiblePool.shuffled().prefix(needed))
        if additions.count < needed {
            // 扩池已耗尽：提前复用冷却中最早展示过的（排除当前批）。
            let currentIDs = Set(hotItems.map(\.id))
            let rest = coolingPool.filter { !currentIDs.contains($0.id) && !additions.contains($0) }
            additions += Array(rest.prefix(needed - additions.count))
            if !additions.isEmpty {
                hotNotice = "10 小时内看过的项目已轮完一圈，提前重新推荐最早看过的。"
            }
        }
        guard !additions.isEmpty else { return }
        hotItems += additions
        markShown(additions)
    }

    /// 设置里改了每页条数后调用（商店页 onAppear 也会校准，双保险）。
    func applyHotPageSize() {
        Task { await self.ensureHotDisplay() }
    }

    /// 「换一批」：只抽可展示的（未屏蔽、10 小时内没看过）；
    /// 不足一页先扩池，扩池耗尽才提前复用冷却中最早看过的并提示。
    func shuffleHot() async {
        if let running = shuffleTask {
            await running.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performShuffleHot()
            self.shuffleTask = nil
        }
        shuffleTask = task
        await task.value
    }

    private func performShuffleHot() async {
        refreshBlocked()
        guard !hotPool.isEmpty || !pendingCandidates.isEmpty || !expansionExhausted else { return }
        isShufflingHot = true
        defer { isShufflingHot = false }
        let size = AppSettings.shared.hotPageSize

        if eligiblePool.count < size {
            await runExpansion(untilUnseen: size)
        }
        var batch = Array(eligiblePool.shuffled().prefix(size))
        if batch.count < size {
            // 可展示的凑不满一页且扩池已耗尽：提前复用冷却中最早看过的，
            // 但排除当前正在展示的这一批，避免原地重复。
            let currentIDs = Set(hotItems.map(\.id))
            let rest = coolingPool.filter { !currentIDs.contains($0.id) && !batch.contains($0) }
            batch += Array(rest.prefix(size - batch.count))
            if batch.count > 0 {
                hotNotice = "10 小时内看过的项目已轮完一圈，提前重新推荐最早看过的。"
            }
        } else {
            hotNotice = nil
        }
        guard !batch.isEmpty else { return }
        hotItems = batch
        markShown(batch)
    }

    // MARK: - 热门精选：扩池

    private var expansionExhausted: Bool {
        expandQueryIndex >= expansionQueries.count && pendingCandidates.isEmpty
    }

    /// 扩池包装：统一处理限流/错误提示，取消静默。
    private func runExpansion(untilUnseen target: Int) async {
        do {
            try await expandPool(untilUnseen: target)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// 增量扩池：逐页拉搜索候选、逐批验证，直到未展示数量达标或候选耗尽。
    /// 每轮最多推进 8 个搜索页，避免一次点击烧光 API 额度。
    private func expandPool(untilUnseen target: Int) async throws {
        let includePrerelease = AppSettings.shared.includePrerelease
        var searchSteps = 0
        while eligiblePool.count < target {
            if pendingCandidates.isEmpty {
                guard expandQueryIndex < expansionQueries.count, searchSteps < 8 else { return }
                searchSteps += 1
                let repos = try await api.searchRepositories(
                    query: expansionQueries[expandQueryIndex],
                    perPage: expansionPerPage,
                    page: expandPage
                )
                advanceExpandCursor(resultCount: repos.count)
                enqueueCandidates(repos)
                if pendingCandidates.isEmpty {
                    continue
                }
            }
            try await verifyPending(untilUnseen: target, includePrerelease: includePrerelease)
        }
    }

    private func advanceExpandCursor(resultCount: Int) {
        if resultCount < expansionPerPage || expandPage >= expansionMaxPage {
            expandQueryIndex += 1
            expandPage = 1
        } else {
            expandPage += 1
        }
        persistExpandCursor()
    }

    private func persistExpandCursor() {
        HotHistoryStore.saveExpandCursor(queryIndex: expandQueryIndex, page: expandPage)
    }

    /// 候选入队：跳过已验证、已在池、已在队列的仓库。
    private func enqueueCandidates(_ repos: [GHRepository]) {
        let poolIDs = Set(hotPool.map(\.id))
        let pendingIDs = Set(pendingCandidates.map { $0.fullName.lowercased() })
        var added = false
        for repo in repos {
            let id = repo.fullName.lowercased()
            guard !blockedIDs.contains(id),
                  !checkedIDs.contains(id), !poolIDs.contains(id), !pendingIDs.contains(id)
            else { continue }
            pendingCandidates.append(repo)
            added = true
        }
        if added { HotCache.savePending(pendingCandidates) }
    }

    /// 从待验证队列逐批（每批 5 个）验证 IPA，达标即停，
    /// 没验证到的候选留在队列里下次接着用，不浪费额度。
    private func verifyPending(untilUnseen target: Int, includePrerelease: Bool) async throws {
        while eligiblePool.count < target, !pendingCandidates.isEmpty {
            try await verifyNextChunk(includePrerelease: includePrerelease)
        }
    }

    private func verifyPending(untilPoolCount target: Int, includePrerelease: Bool) async throws {
        while hotPool.count < target, !pendingCandidates.isEmpty {
            try await verifyNextChunk(includePrerelease: includePrerelease)
        }
    }

    private func verifyNextChunk(includePrerelease: Bool) async throws {
        let chunk = Array(pendingCandidates.prefix(5))
        pendingCandidates.removeFirst(chunk.count)
        let items: [StoreItem]
        do {
            items = try await api.verifiedStoreItems(
                repos: chunk, includePrerelease: includePrerelease, maxResults: chunk.count
            )
        } catch {
            // 限流等失败时把这批候选放回队首，下次接着验证，不丢失。
            pendingCandidates.insert(contentsOf: chunk, at: 0)
            HotCache.savePending(pendingCandidates)
            throw error
        }
        // 无论是否带 IPA，验证过的都不再重复验证。
        for repo in chunk {
            checkedIDs.insert(repo.fullName.lowercased())
        }
        HotHistoryStore.saveCheckedIDs(checkedIDs)
        HotCache.savePending(pendingCandidates)
        mergeIntoPool(items)
    }

    private func mergeIntoPool(_ items: [StoreItem]) {
        guard !items.isEmpty else { return }
        var byID = Dictionary(uniqueKeysWithValues: hotPool.map { ($0.id, $0) })
        for item in items {
            byID[item.id] = item
        }
        hotPool = byID.values.sorted { $0.repo.stargazersCount > $1.repo.stargazersCount }
        persistPool()
    }

    private func persistPool() {
        if !hotPool.isEmpty {
            HotCache.save(hotPool)
        }
    }

    // MARK: - 少年歌行pro推荐

    func refreshRecommended() async {
        if let running = recommendedRefreshTask {
            await running.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performRefreshRecommended()
            self.recommendedRefreshTask = nil
        }
        recommendedRefreshTask = task
        await task.value
    }

    private func performRefreshRecommended() async {
        isLoadingRecommended = true
        defer { isLoadingRecommended = false }
        let includePrerelease = AppSettings.shared.includePrerelease

        let recommendations: [Recommendation]
        if let fetched = try? await api.fetchRecommendations(), !fetched.isEmpty {
            recommendations = fetched
        } else if let bundled = Self.bundledRecommendations() {
            recommendations = bundled
        } else {
            recommendations = []
        }

        var items: [StoreItem] = []
        for rec in recommendations {
            do {
                let repo = try await api.repository(owner: rec.owner, repo: rec.repo)
                if var item = try await api.verifiedStoreItem(repo: repo, includePrerelease: includePrerelease) {
                    item.recommendationNote = rec.note
                    item.recommendationCategory = rec.category
                    items.append(item)
                }
            } catch is CancellationError {
                return
            } catch let error as GitHubAPIError {
                if case .rateLimited = error {
                    errorMessage = error.errorDescription
                    break
                }
                continue
            } catch {
                continue
            }
        }
        if !items.isEmpty || recommendedItems.isEmpty {
            recommendedItems = items
        }
    }

    static func bundledRecommendations() -> [Recommendation]? {
        guard let url = Bundle.main.url(forResource: "recommendations", withExtension: "json"),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? RecommendationsParser.parse(data: data)
    }
}

// MARK: - 热门精选历史记录（UserDefaults）

enum HotHistoryStore {
    private static let shownKey = "hotShownHistoryIDs"
    private static let shownAtKey = "hotShownAtTimestamps"
    private static let checkedKey = "hotCheckedRepoIDs"
    private static let cursorQueryKey = "hotExpandQueryIndex"
    private static let cursorPageKey = "hotExpandPage"

    /// 读取展示时间戳。旧版只有 ID 列表（永久不重复），迁移时统一记为
    /// 升级时刻展示过：10 小时冷却后即可再次出现，不再永久屏蔽。
    static func loadShownAt() -> [String: Date] {
        if let raw = UserDefaults.standard.dictionary(forKey: shownAtKey) as? [String: Double] {
            return raw.mapValues { Date(timeIntervalSince1970: $0) }
        }
        let legacy = UserDefaults.standard.stringArray(forKey: shownKey) ?? []
        guard !legacy.isEmpty else { return [:] }
        let now = Date()
        let migrated = Dictionary(uniqueKeysWithValues: legacy.map { ($0, now) })
        saveShownAt(migrated)
        UserDefaults.standard.removeObject(forKey: shownKey)
        return migrated
    }

    static func saveShownAt(_ shownAt: [String: Date]) {
        // 只保留最近 30 天、上限 5000 条，避免无限膨胀。
        let cutoff = Date().addingTimeInterval(-30 * 24 * 3600)
        var kept = shownAt.filter { $0.value >= cutoff }
        if kept.count > 5000 {
            kept = Dictionary(uniqueKeysWithValues:
                kept.sorted { $0.value > $1.value }.prefix(5000).map { ($0.key, $0.value) })
        }
        UserDefaults.standard.set(
            kept.mapValues { $0.timeIntervalSince1970 }, forKey: shownAtKey)
    }

    static func loadCheckedIDs() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: checkedKey) ?? [])
    }

    static func saveCheckedIDs(_ ids: Set<String>) {
        UserDefaults.standard.set(Array(ids), forKey: checkedKey)
    }

    static func loadExpandCursor() -> (queryIndex: Int, page: Int) {
        let queryIndex = UserDefaults.standard.integer(forKey: cursorQueryKey)
        let page = UserDefaults.standard.integer(forKey: cursorPageKey)
        return (max(0, queryIndex), page == 0 ? 1 : max(1, page))
    }

    static func saveExpandCursor(queryIndex: Int, page: Int) {
        UserDefaults.standard.set(queryIndex, forKey: cursorQueryKey)
        UserDefaults.standard.set(page, forKey: cursorPageKey)
    }
}

// MARK: - 热门精选屏蔽名单（UserDefaults）

/// 用户手动屏蔽的项目：永不主动出现在热门精选，手动搜索仍可搜到。
/// 存 id -> 仓库全名，设置页列出并可解除屏蔽。
enum HotBlockStore {
    private static let key = "hotBlockedRepos"

    static func loadAll() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
    }

    static func loadIDs() -> Set<String> {
        Set(loadAll().keys)
    }

    static func isBlocked(id: String) -> Bool {
        loadAll()[id] != nil
    }

    static func block(id: String, fullName: String) {
        var all = loadAll()
        all[id] = fullName
        UserDefaults.standard.set(all, forKey: key)
    }

    static func unblock(id: String) {
        var all = loadAll()
        all.removeValue(forKey: id)
        UserDefaults.standard.set(all, forKey: key)
    }
}

// MARK: - 热门精选本地缓存

enum HotCache {
    private struct Payload: Codable {
        let savedAt: Date
        let items: [StoreItem]
    }

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("hot-items-cache.json")
    }

    private static var pendingFileURL: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("hot-pending-candidates.json")
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    static func save(_ items: [StoreItem]) {
        let payload = Payload(savedAt: Date(), items: items)
        if let data = try? encoder().encode(payload) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    static func load() -> [StoreItem]? {
        guard let data = try? Data(contentsOf: fileURL),
              let payload = try? decoder().decode(Payload.self, from: data),
              !payload.items.isEmpty else {
            return nil
        }
        return payload.items
    }

    /// 缓存 6 小时内视为新鲜，避免频繁消耗 API 额度。
    static func isFresh() -> Bool {
        guard let data = try? Data(contentsOf: fileURL),
              let payload = try? decoder().decode(Payload.self, from: data) else {
            return false
        }
        return Date().timeIntervalSince(payload.savedAt) < 6 * 3600
    }

    static func savePending(_ repos: [GHRepository]) {
        if let data = try? encoder().encode(repos) {
            try? data.write(to: pendingFileURL, options: .atomic)
        }
    }

    static func loadPending() -> [GHRepository] {
        guard let data = try? Data(contentsOf: pendingFileURL),
              let repos = try? decoder().decode([GHRepository].self, from: data) else {
            return []
        }
        return repos
    }
}
