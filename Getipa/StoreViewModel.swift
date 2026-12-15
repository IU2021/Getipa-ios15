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
        case sources = "软件源"
        var id: String { rawValue }
    }

    @Published var track: Track = .hot
    /// 热门精选粗分类选择（.all = 全部）。放在 viewModel 而非视图 @State，
    /// 是为了让「换一批」/下拉刷新/条数校准都知道当前选中哪一类：
    /// 选中单类时换一批只刷该类并凑满一页；选类本身只过滤当前批，不打 API。
    @Published private(set) var hotCategory: HotCategory = .all
    /// 当前展示的一批热门精选（条数由设置 hotPageSize 决定）。
    /// 单类换一批后整批都是该类项目；单类实在凑不满时条数可少于 hotPageSize，
    /// 不拿冷却中项目凑数（见 performShuffleHot 的单类分支）。
    @Published private(set) var hotItems: [StoreItem] = []
    /// 当前批是按哪一类抽的（.all = 混合批）。条数校准时据此决定能否补位：
    /// 只有当前批本身就是选中单类的批，才从该类冷却外池里补，避免把
    /// 混合批/别类批悄悄掺进选中类项目。
    private var hotBatchCategory: HotCategory = .all
    /// 项目推断分类缓存（id -> 分类），池/待验证队列共用，避免扩池循环里
    /// 对同一批项目反复分词分类。池中项目元数据更新时失效对应条目。
    private var categoryCache: [String: HotCategory] = [:]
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

    /// 单类扩池搜索查询组：topic 关键词与 HotCategoryClassifier 的分类
    /// 关键词对齐（topic 命中权重最高），搜回来的候选大概率推断为该类；
    /// 入池前仍逐个用分类器预筛，只验证推断为该类的候选，不浪费额度
    /// 在别类项目上（别类候选留在共享待验证队列，供「全部」/别类复用）。
    /// 「其他」没有关键词可搜（推断不出或打平才归其他），扩池走通用查询组。
    private let categoryExpansionQueries: [HotCategory: [String]] = [
        .tool: [
            "topic:ios topic:utilities stars:>30 archived:false fork:false",
            "topic:ios topic:utility stars:>30 archived:false fork:false",
            "topic:iphone topic:tools stars:>20 archived:false fork:false",
            "topic:ios topic:downloader stars:>20 archived:false fork:false",
            "topic:ios topic:browser stars:>20 archived:false fork:false",
            "topic:ios topic:keyboard stars:>20 archived:false fork:false",
        ],
        .media: [
            "topic:ios topic:video stars:>30 archived:false fork:false",
            "topic:ios topic:music stars:>30 archived:false fork:false",
            "topic:ios topic:media stars:>30 archived:false fork:false",
            "topic:ios topic:manga stars:>20 archived:false fork:false",
            "topic:iphone topic:anime stars:>20 archived:false fork:false",
            "topic:ios topic:reader stars:>20 archived:false fork:false",
        ],
        .game: [
            "topic:ios topic:game stars:>30 archived:false fork:false",
            "topic:ios topic:emulator stars:>30 archived:false fork:false",
            "topic:iphone topic:games stars:>20 archived:false fork:false",
            "topic:ios topic:gaming stars:>20 archived:false fork:false",
            "topic:ios topic:retro stars:>20 archived:false fork:false",
        ],
        .system: [
            "topic:ios topic:jailbreak stars:>20 archived:false fork:false",
            "topic:ios topic:tweak stars:>10 archived:false fork:false",
            "topic:iphone topic:wallpaper stars:>10 archived:false fork:false",
            "topic:ios topic:rootless stars:>10 archived:false fork:false",
            "topic:ios topic:wallpapers stars:>10 archived:false fork:false",
        ],
    ]
    /// 单类扩池每类独立游标（持久化）：重启/下次换一批接着上次进度扩，
    /// 不重复搜同一页。类查询组耗尽后转通用查询组（与「全部」共享游标）。
    private var categoryExpandCursors: [HotCategory: (queryIndex: Int, page: Int)] = [:]
    /// 单次单类扩池上限：最多推进 4 个搜索页、最多验证 20 个候选，
    /// 避免一次点击烧光未登录每小时 60 次额度。达上限仍凑不满就先
    /// 显示已有数量并提示；游标/待验证队列/已验证注册表都已保存，
    /// 再点一次「换一批」会从断点继续，不重复验证。
    private let categoryExpansionMaxSearchSteps = 4
    private let categoryExpansionMaxVerifyCandidates = 20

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
        case .sources: break // 软件源页自带下拉刷新（SourceStore.refreshAllEnabled）
        }
    }

    /// 商店页出现 / 切回热门链路时调用：按当前设置条数校准展示，
    /// 条数变大而未展示池不足时自动扩池补足（修复改设置不生效）。
    func storeAppeared() {
        guard didLoad, track == .hot else { return }
        refreshBlocked()
        Task { await self.ensureHotDisplay() }
    }

    /// 切换热门分类：只过滤当前批展示，不自动换一批、不打 API；
    /// 凑满一页该类项目由用户点「换一批」触发。切换时清掉上一类的
    /// 内嵌提示（如单类凑不满），避免提示与当前分类对不上。
    func selectHotCategory(_ category: HotCategory) {
        guard hotCategory != category else { return }
        hotCategory = category
        hotNotice = nil
        if category != .all {
            // 若当前批正是该类短批，校准会从冷却外池补位并恢复凑不满提示
            // （单类校准不扩池、不打 API，见 ensureHotDisplay）。
            Task { await self.ensureHotDisplay() }
        }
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

    /// 推断分类（带缓存）。分类器本体在 Models.swift，这里只调用不改规则；
    /// StoreItem 与待验证的 GHRepository 用同一套字段推断，保证预筛结果
    /// 与入池后展示过滤的分类一致。
    private func category(id: String, topics: [String]?, language: String?,
                          name: String, description: String?) -> HotCategory {
        if let cached = categoryCache[id] { return cached }
        let inferred = HotCategoryClassifier.classify(
            topics: topics, language: language, name: name, description: description)
        categoryCache[id] = inferred
        return inferred
    }

    private func category(of item: StoreItem) -> HotCategory {
        category(id: item.id, topics: item.repo.topics, language: item.repo.language,
                 name: item.repo.name, description: item.repo.description)
    }

    private func category(of repo: GHRepository) -> HotCategory {
        category(id: repo.fullName.lowercased(), topics: repo.topics,
                 language: repo.language, name: repo.name, description: repo.description)
    }

    /// 某类的可展示池：未屏蔽、10 小时冷却外、且推断为该类。
    /// 冷却时间戳 shownAt 全分类共用同一套：在「全部」或别类看过的项目，
    /// 10 小时内在该类换一批也不会重复出现，反之亦然。
    private func eligibleItems(for category: HotCategory) -> [StoreItem] {
        guard category != .all else { return eligiblePool }
        return eligiblePool.filter { self.category(of: $0) == category }
    }

    /// 单类凑不满一页时的内嵌提示（不弹窗；限额错误另走 errorMessage 弹窗）。
    private func categoryShortfallNotice(category: HotCategory, count: Int, size: Int) -> String {
        "「\(category.rawValue)」类在 10 小时冷却外暂时只找到 \(count) 个（每页 \(size) 个），已全部显示；可再点「换一批」继续查找，或切换到「全部」。"
    }

    /// 单类一个冷却外项目都没找到、且当前批为空（如整批被屏蔽移除）时兜底：
    /// 切回「全部」并抽一混合批。否则空列表下分类 chips 与换一批按钮都不
    /// 渲染，用户无从切回全部。返回 true 表示已按兜底处理（池也空时只切回
    /// 全部，列表仍为空，与「全部」无数据时一致）。
    private func fallbackToAllBatchIfEmpty(size: Int) -> Bool {
        guard hotItems.isEmpty else { return false }
        hotCategory = .all
        let source = eligiblePool.isEmpty ? coolingPool : eligiblePool.shuffled()
        let batch = Array(source.prefix(size))
        if !batch.isEmpty {
            hotItems = batch
            hotBatchCategory = .all
            markShown(batch)
        }
        return true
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
        hotBatchCategory = .all
        markShown(hotItems)
    }

    /// 下拉刷新后：有可展示的就换一批新的展示，否则保持当前批。
    /// 选中单类时只抽该类冷却外项目（不足先按该类扩池，上限同换一批），
    /// 凑不满显示已有数量并提示，不拿冷却中项目凑数；一个都没有则保留当前批。
    private func drawFreshBatchOrKeep() async {
        let size = AppSettings.shared.hotPageSize
        let category = hotCategory
        guard category != .all else {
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
            hotBatchCategory = .all
            markShown(hotItems)
            return
        }
        if eligibleItems(for: category).count < size {
            await runCategoryExpansion(category: category, target: size)
        }
        let batch = Array(eligibleItems(for: category).shuffled().prefix(size))
        guard !batch.isEmpty else {
            hotNotice = fallbackToAllBatchIfEmpty(size: size)
                ? "暂时没找到冷却外的「\(category.rawValue)」类新项目，已切回「全部」显示。"
                : "暂时没找到冷却外的「\(category.rawValue)」类新项目，已保留当前列表；可稍后再下拉刷新或点「换一批」，或切换到「全部」。"
            return
        }
        hotItems = batch
        hotBatchCategory = category
        markShown(batch)
        hotNotice = batch.count < size
            ? categoryShortfallNotice(category: category, count: batch.count, size: size)
            : nil
    }

    /// 校准当前展示到设置条数：多了裁剪，少了从可展示池补，
    /// 可展示不足先扩池，扩池耗尽才提前复用冷却中最早看过的补齐。
    func ensureHotDisplay() async {
        refreshBlocked()
        let size = AppSettings.shared.hotPageSize
        if hotCategory != .all, hotBatchCategory == hotCategory, hotItems.count >= size {
            // 条数改小后短批已算凑满，清掉过期的凑不满提示。
            hotNotice = nil
        }
        if hotItems.count > size {
            hotItems = Array(hotItems.prefix(size))
            return
        }
        guard hotItems.count < size, !hotPool.isEmpty || !pendingCandidates.isEmpty
                || !expansionExhausted else { return }
        let needed = size - hotItems.count
        if hotCategory != .all {
            // 选中单类时的校准（页面出现/改条数）：只在当前批本身就是该类批时，
            // 从该类冷却外池里补位；不扩池、不复用冷却——本函数会在每次页面
            // 出现时调用，扩池会反复打 API，凑满一页交给用户点「换一批」。
            // 当前批是混合批/别类批时不动（展示仍按选中类过滤当前批）。
            guard hotBatchCategory == hotCategory else { return }
            let currentIDs = Set(hotItems.map(\.id))
            let additions = Array(eligibleItems(for: hotCategory)
                .filter { !currentIDs.contains($0.id) }
                .shuffled().prefix(needed))
            if !additions.isEmpty {
                hotItems += additions
                markShown(additions)
            }
            hotNotice = hotItems.count < size
                ? categoryShortfallNotice(category: hotCategory, count: hotItems.count, size: size)
                : nil
            return
        }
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
        // 「全部」校准补进的是混合项目，当前批不再是纯单类批。
        hotBatchCategory = .all
        markShown(additions)
    }

    /// 设置里改了每页条数后调用（商店页 onAppear 也会校准，双保险）。
    func applyHotPageSize() {
        Task { await self.ensureHotDisplay() }
    }

    /// 「换一批」：「全部」时只抽可展示的（未屏蔽、10 小时内没看过），
    /// 不足一页先扩池，扩池耗尽才提前复用冷却中最早看过的并提示；
    /// 选中单类时只刷该类——从候选池挑推断为该类且冷却外的项目凑满
    /// 每页条数，不够按该类关键词扩池（有上限），实在凑不满显示已有
    /// 数量并提示，不拿冷却中项目凑数。冷却时间戳全分类共用同一套。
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
        // 捕获点击时的选中类：换一批进行中视图会禁用分类 chips，
        // 整批抽完必然与选中类一致，不会出现抽了 A 类却在看 B 类。
        let category = hotCategory
        guard !hotPool.isEmpty || !pendingCandidates.isEmpty
                || canExpand(for: category) else { return }
        isShufflingHot = true
        defer { isShufflingHot = false }
        let size = AppSettings.shared.hotPageSize

        guard category == .all else {
            // 单类：先用池里冷却外的该类项目，不够才按该类关键词扩池
            // （搜索/验证都有单次上限，见 categoryExpansionMax*）。
            // 扩池限额等错误已由 runCategoryExpansion 走 errorMessage
            // 弹窗（与 v1.0.8 相同文案，含「去设置填 Token」入口），
            // 这里仍把已找到的该类项目展示出来，不因限额整批落空。
            if eligibleItems(for: category).count < size {
                await runCategoryExpansion(category: category, target: size)
            }
            let batch = Array(eligibleItems(for: category).shuffled().prefix(size))
            guard !batch.isEmpty else {
                // 一个冷却外的该类项目都没有：保留当前批（清空会让
                // 分类 chips 与换一批按钮一起消失，用户无从操作）；
                // 当前批本就为空时兜底切回「全部」抽混合批。
                hotNotice = fallbackToAllBatchIfEmpty(size: size)
                    ? "暂时没找到冷却外的「\(category.rawValue)」类新项目，已切回「全部」显示。"
                    : "暂时没找到冷却外的「\(category.rawValue)」类新项目，已保留当前列表；可稍后再点「换一批」，或切换到「全部」。"
                return
            }
            hotItems = batch
            hotBatchCategory = category
            markShown(batch)
            hotNotice = batch.count < size
                ? categoryShortfallNotice(category: category, count: batch.count, size: size)
                : nil
            return
        }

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
        hotBatchCategory = .all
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

    /// 某类是否还有可推进的搜索页：该类查询组未耗尽，或通用查询组未耗尽
    /// （单类扩池在类查询组耗尽后会转通用组；「其他」只走通用组）。
    private func canExpand(for category: HotCategory) -> Bool {
        if expandQueryIndex < expansionQueries.count { return true }
        guard let queries = categoryExpansionQueries[category] else { return false }
        return categoryCursor(for: category).queryIndex < queries.count
    }

    /// 单类扩池包装：限流/错误提示与通用扩池完全一致——errorMessage 弹窗，
    /// 限额文案来自 GitHubAPIError（v1.0.8 已有，含恢复时间与填 Token 指引，
    /// 视图据「额度」二字显示「去设置填 Token」按钮）；取消静默。
    private func runCategoryExpansion(category: HotCategory, target: Int) async {
        do {
            try await expandCategoryPool(category: category, target: target)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// 单类增量扩池：直到该类冷却外数量达标，或单次上限/查询组耗尽。
    /// 顺序是先复用共享待验证队列里已推断为该类的候选（通用扩池搜回来
    /// 但还没验证的），不够再按该类关键词搜索；搜索结果走同一套
    /// enqueueCandidates 入队（屏蔽/已验证/已在池/已在队列的跳过），
    /// 验证只挑推断为该类的候选，别类候选留在队列供「全部」/别类复用，
    /// 验证通过的入共享候选池并持久化缓存。单次搜索页数与验证候选数
    /// 都有上限（categoryExpansionMax*），不会无限打 API。
    private func expandCategoryPool(category: HotCategory, target: Int) async throws {
        let includePrerelease = AppSettings.shared.includePrerelease
        var searchSteps = 0
        var verifiedCandidates = 0
        while eligibleItems(for: category).count < target {
            if verifiedCandidates < categoryExpansionMaxVerifyCandidates {
                let chunk = takePendingCandidates(
                    for: category,
                    limit: min(5, categoryExpansionMaxVerifyCandidates - verifiedCandidates))
                if !chunk.isEmpty {
                    verifiedCandidates += chunk.count
                    try await verifyCategoryChunk(chunk, includePrerelease: includePrerelease)
                    continue
                }
            }
            // 队列里没有该类候选可验证（或验证上限已达）：搜下一页。
            // 验证上限已达时不再搜索，避免搜回来也验不了、白烧搜索额度。
            guard verifiedCandidates < categoryExpansionMaxVerifyCandidates,
                  searchSteps < categoryExpansionMaxSearchSteps else { return }
            let query: String
            let page: Int
            let isCategoryQuery: Bool
            if let queries = categoryExpansionQueries[category],
               categoryCursor(for: category).queryIndex < queries.count {
                let cursor = categoryCursor(for: category)
                query = queries[cursor.queryIndex]
                page = cursor.page
                isCategoryQuery = true
            } else if expandQueryIndex < expansionQueries.count {
                // 该类查询组耗尽（或「其他」本就无类查询）：转通用查询组，
                // 与「全部」扩池共享游标和候选池，搜回来的别类候选也不浪费。
                query = expansionQueries[expandQueryIndex]
                page = expandPage
                isCategoryQuery = false
            } else {
                return
            }
            searchSteps += 1
            let repos = try await api.searchRepositories(
                query: query, perPage: expansionPerPage, page: page)
            if isCategoryQuery {
                advanceCategoryCursor(category: category, resultCount: repos.count)
            } else {
                advanceExpandCursor(resultCount: repos.count)
            }
            enqueueCandidates(repos)
            // 回到循环头挑该类候选验证；这一页一个该类候选都没有时
            // 继续搜下一页，受 searchSteps 上限约束，不会无限搜。
        }
    }

    private func categoryCursor(for category: HotCategory) -> (queryIndex: Int, page: Int) {
        if let cursor = categoryExpandCursors[category] { return cursor }
        let loaded = HotHistoryStore.loadCategoryExpandCursor(category: category)
        categoryExpandCursors[category] = loaded
        return loaded
    }

    private func advanceCategoryCursor(category: HotCategory, resultCount: Int) {
        var cursor = categoryCursor(for: category)
        if resultCount < expansionPerPage || cursor.page >= expansionMaxPage {
            cursor.queryIndex += 1
            cursor.page = 1
        } else {
            cursor.page += 1
        }
        categoryExpandCursors[category] = cursor
        HotHistoryStore.saveCategoryExpandCursor(
            category: category, queryIndex: cursor.queryIndex, page: cursor.page)
    }

    /// 从共享待验证队列里取出至多 limit 个推断为该类的候选（内存中移除，
    /// 持久化由验证成功/失败放回时统一写，与通用 verifyNextChunk 一致）。
    /// 被屏蔽、已验证、已在池的跳过且留在队列（解除屏蔽后仍可用）；
    /// 别类候选原样留在队列，不被单类扩池消耗或丢弃。
    private func takePendingCandidates(for category: HotCategory, limit: Int) -> [GHRepository] {
        guard limit > 0 else { return [] }
        let poolIDs = Set(hotPool.map(\.id))
        var taken: [GHRepository] = []
        var takenIDs: Set<String> = []
        for repo in pendingCandidates {
            if taken.count >= limit { break }
            let id = repo.fullName.lowercased()
            guard !takenIDs.contains(id),
                  !blockedIDs.contains(id), !checkedIDs.contains(id), !poolIDs.contains(id),
                  self.category(of: repo) == category else { continue }
            taken.append(repo)
            takenIDs.insert(id)
        }
        if !taken.isEmpty {
            pendingCandidates.removeAll { takenIDs.contains($0.fullName.lowercased()) }
        }
        return taken
    }

    /// 验证单类扩池取出的候选；限流等失败时放回队首（相对顺序保留）、
    /// 不标已验证，下次换一批接着验证，不丢失也不重复消耗。
    private func verifyCategoryChunk(_ chunk: [GHRepository],
                                     includePrerelease: Bool) async throws {
        do {
            try await verifyChunk(chunk, includePrerelease: includePrerelease)
        } catch {
            pendingCandidates.insert(contentsOf: chunk, at: 0)
            HotCache.savePending(pendingCandidates)
            throw error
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
        do {
            try await verifyChunk(chunk, includePrerelease: includePrerelease)
        } catch {
            // 限流等失败时把这批候选放回队首，下次接着验证，不丢失。
            pendingCandidates.insert(contentsOf: chunk, at: 0)
            HotCache.savePending(pendingCandidates)
            throw error
        }
    }

    /// 验证一批已从待验证队列取出的候选（通用扩池取队首、单类扩池
    /// 挑该类，共用此核心）：成功才标已验证注册表、持久化队列、
    /// 入共享候选池并写池缓存；失败向上抛，由调用方把候选放回队列。
    private func verifyChunk(_ chunk: [GHRepository], includePrerelease: Bool) async throws {
        let items = try await api.verifiedStoreItems(
            repos: chunk, includePrerelease: includePrerelease, maxResults: chunk.count
        )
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
            // 元数据可能已更新，推断分类缓存失效后按新元数据重算。
            categoryCache.removeValue(forKey: item.id)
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
    /// 单类扩池游标：分类 rawValue -> [查询下标, 页码]。
    private static let categoryCursorKey = "hotCategoryExpandCursors"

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

    static func loadCategoryExpandCursor(category: HotCategory) -> (queryIndex: Int, page: Int) {
        let all = UserDefaults.standard.dictionary(forKey: categoryCursorKey) as? [String: [Int]] ?? [:]
        guard let saved = all[category.rawValue], saved.count == 2 else {
            return (0, 1)
        }
        return (max(0, saved[0]), max(1, saved[1]))
    }

    static func saveCategoryExpandCursor(category: HotCategory, queryIndex: Int, page: Int) {
        var all = UserDefaults.standard.dictionary(forKey: categoryCursorKey) as? [String: [Int]] ?? [:]
        all[category.rawValue] = [queryIndex, page]
        UserDefaults.standard.set(all, forKey: categoryCursorKey)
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
