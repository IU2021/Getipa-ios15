import Foundation

/// 商店双链路数据：热门精选（自动）+ 少年歌行pro推荐（人工）。
///
/// 热门精选机制（v1.0.2 重构，v1.3.1 改轮次洗牌制）：
/// - 候选池只增不减地累积（本地缓存）：GitHub 搜索验证入池 +
///   AltGallery 精选（all-apps.json，失败静默）映射入池，两者按
///   repo fullName 去重，GitHub 已验证条目优先于 AltGallery 合成条目。
/// - v1.3.2 起池子再加一路：用户已启用自定义软件源的已缓存应用自动
///   入池（syncCustomSourcePool）。源条目带 originSourceURL 标记，
///   热门加载/出现/换一批/下拉刷新时按当前已启用源重算集合——加源
///   扩池、删源/停用同步移除、源刷新同步更新，都不需要源侧通知。
///   与 GitHub/AltGallery 按 repo id + bundleId 去重（已有条目优先，
///   源条目不重复入池）；单源上限 50 个按更新时间取新，防大源淹没。
///   下载链接是 GitHub Release 直链的源应用解析出真实 owner/repo，
///   详情走 GitHub 页；非 GitHub 直链合成展示条目，详情走源应用页
///   （SourceAppDetailView），下载/收藏监控按源走，不打假仓库。
/// - 轮次洗牌替代旧 10 小时冷却：本轮展示过的项目记录进已展示集
///   （持久化），一轮内「换一批」不重复；整池（未屏蔽）抽完才开
///   新一轮并给出提示。分类换一批与「全部」共享同一已展示集——
///   在任一分类看过的项目本轮在其他分类/全部也不重复，避免换个
///   分类就刷到刚看过的；代价是单类池可能先被「全部」抽干，此时
///   只重置该类已展示（见 drawRoundBatch），不打乱其他类的轮次。
/// - 用户手动「屏蔽」的项目永不主动出现在热门精选（持久化屏蔽名单），
///   手动搜索不受影响；可在详情页或设置里解除屏蔽。屏蔽不计入轮次：
///   整池抽完的判定只看未屏蔽项目。
/// - 池中可展示（未屏蔽且本轮未展示）不足一页时自动扩池：按一组搜索
///   查询（星标排序 + 最近更新排序两段）逐页拉候选、逐批验证 IPA 后
///   入池（已验证过的不再重复验证）；查询组全部扫完后游标重置、
///   从头再扫一轮（新仓库/新 Release 会被重新发现）。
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
    /// 单类换一批后整批都是该类项目；该类本轮剩余不足一页时先扩池，
    /// 仍不足则只重置该类已展示开新一轮补满（见 drawRoundBatch）；
    /// 该类池总量本身少于一页时条数可少于 hotPageSize。
    @Published private(set) var hotItems: [StoreItem] = []
    /// 当前批是按哪一类抽的（.all = 混合批）。条数校准时据此决定能否补位：
    /// 只有当前批本身就是选中单类的批，才从该类本轮未展示池里补，避免把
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
    private var altGalleryTask: Task<Void, Never>?

    /// 本轮已展示集：项目 id -> 展示时间（持久化）。键集即已展示集，
    /// 时间戳只用来在开新一轮补位时优先避开刚看过的、以及兼容旧版
    /// 10 小时冷却数据（旧时间戳直接当作本轮已展示，升级后不会立刻
    /// 把刚看过的刷回来；整池抽完开新一轮时整集清空）。
    private var shownAt: [String: Date] = HotHistoryStore.loadShownAt()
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

    /// 一条扩池搜索：查询串 + GitHub search 排序（stars / updated）。
    /// updated 段能捞到星标低但最近还在发版的新项目，是星标排序的盲区。
    private struct ExpansionQuery {
        let query: String
        let sort: String
        init(_ query: String, sort: String = "stars") {
            self.query = query
            self.sort = sort
        }
    }

    /// 扩池搜索查询组（v1.3.1 降低星标门槛并加最近更新段）：
    /// 先星标排序从高热度到长尾，再最近更新排序扫一遍，每组最多翻
    /// 3 页（每页 50）。整组扫完后游标重置从头再扫（见 expandPool），
    /// 已验证注册表保证不重复验证老候选，再扫只发现新面孔。
    /// 注意：查询组内容/顺序变更时必须递增 expansionQueryVersion，
    /// 旧游标下标对新查询组无意义，升级时统一重置游标。
    private static let expansionQueryVersion = 2
    private let expansionQueries: [ExpansionQuery] = [
        ExpansionQuery("topic:ios stars:>100 archived:false fork:false"),
        ExpansionQuery("topic:iphone stars:>50 archived:false fork:false"),
        ExpansionQuery("topic:ipa stars:>20 archived:false fork:false"),
        ExpansionQuery("topic:ios-app stars:>20 archived:false fork:false"),
        ExpansionQuery("topic:sideload stars:>10 archived:false fork:false"),
        ExpansionQuery("topic:altstore archived:false fork:false"),
        ExpansionQuery("topic:trollstore archived:false fork:false"),
        ExpansionQuery("language:Swift topic:ios stars:>50 archived:false fork:false"),
        ExpansionQuery("topic:ios stars:>30 archived:false fork:false"),
        ExpansionQuery("topic:iphone stars:>10 archived:false fork:false"),
        ExpansionQuery("topic:ios stars:>10 archived:false fork:false"),
        ExpansionQuery("topic:swiftui stars:>50 archived:false fork:false"),
        // 最近更新段：门槛更低，靠 updated 排序保证活跃度。
        ExpansionQuery("topic:ios stars:>10 archived:false fork:false", sort: "updated"),
        ExpansionQuery("topic:iphone stars:>5 archived:false fork:false", sort: "updated"),
        ExpansionQuery("topic:ipa stars:>5 archived:false fork:false", sort: "updated"),
        ExpansionQuery("topic:sideload archived:false fork:false", sort: "updated"),
        ExpansionQuery("topic:altstore archived:false fork:false", sort: "updated"),
        ExpansionQuery("topic:trollstore archived:false fork:false", sort: "updated"),
        ExpansionQuery("language:Swift topic:ios stars:>10 archived:false fork:false", sort: "updated"),
    ]
    private let expansionPerPage = 50
    private let expansionMaxPage = 3

    /// 单类扩池搜索查询组：topic 关键词与 HotCategoryClassifier 的分类
    /// 关键词对齐（topic 命中权重最高），搜回来的候选大概率推断为该类；
    /// 入池前仍逐个用分类器预筛，只验证推断为该类的候选，不浪费额度
    /// 在别类项目上（别类候选留在共享待验证队列，供「全部」/别类复用）。
    /// 「其他」没有关键词可搜（推断不出或打平才归其他），扩池走通用查询组。
    private let categoryExpansionQueries: [HotCategory: [ExpansionQuery]] = [
        .tool: [
            ExpansionQuery("topic:ios topic:utilities stars:>10 archived:false fork:false"),
            ExpansionQuery("topic:ios topic:utility stars:>10 archived:false fork:false"),
            ExpansionQuery("topic:iphone topic:tools stars:>5 archived:false fork:false"),
            ExpansionQuery("topic:ios topic:downloader stars:>5 archived:false fork:false"),
            ExpansionQuery("topic:ios topic:browser stars:>5 archived:false fork:false"),
            ExpansionQuery("topic:ios topic:keyboard stars:>5 archived:false fork:false"),
            ExpansionQuery("topic:ios topic:utilities archived:false fork:false", sort: "updated"),
            ExpansionQuery("topic:iphone topic:tools archived:false fork:false", sort: "updated"),
        ],
        .media: [
            ExpansionQuery("topic:ios topic:video stars:>10 archived:false fork:false"),
            ExpansionQuery("topic:ios topic:music stars:>10 archived:false fork:false"),
            ExpansionQuery("topic:ios topic:media stars:>10 archived:false fork:false"),
            ExpansionQuery("topic:ios topic:manga stars:>5 archived:false fork:false"),
            ExpansionQuery("topic:iphone topic:anime stars:>5 archived:false fork:false"),
            ExpansionQuery("topic:ios topic:reader stars:>5 archived:false fork:false"),
            ExpansionQuery("topic:ios topic:video archived:false fork:false", sort: "updated"),
            ExpansionQuery("topic:ios topic:music archived:false fork:false", sort: "updated"),
        ],
        .game: [
            ExpansionQuery("topic:ios topic:game stars:>10 archived:false fork:false"),
            ExpansionQuery("topic:ios topic:emulator stars:>10 archived:false fork:false"),
            ExpansionQuery("topic:iphone topic:games stars:>5 archived:false fork:false"),
            ExpansionQuery("topic:ios topic:gaming stars:>5 archived:false fork:false"),
            ExpansionQuery("topic:ios topic:retro stars:>5 archived:false fork:false"),
            ExpansionQuery("topic:ios topic:game archived:false fork:false", sort: "updated"),
            ExpansionQuery("topic:ios topic:emulator archived:false fork:false", sort: "updated"),
        ],
        .system: [
            ExpansionQuery("topic:ios topic:jailbreak stars:>5 archived:false fork:false"),
            ExpansionQuery("topic:ios topic:tweak stars:>5 archived:false fork:false"),
            ExpansionQuery("topic:iphone topic:wallpaper stars:>5 archived:false fork:false"),
            ExpansionQuery("topic:ios topic:rootless archived:false fork:false"),
            ExpansionQuery("topic:ios topic:wallpapers stars:>5 archived:false fork:false"),
            ExpansionQuery("topic:ios topic:jailbreak archived:false fork:false", sort: "updated"),
            ExpansionQuery("topic:ios topic:tweak archived:false fork:false", sort: "updated"),
        ],
    ]
    /// 单类扩池每类独立游标（持久化）：重启/下次换一批接着上次进度扩，
    /// 不重复搜同一页。类查询组耗尽后转通用查询组（与「全部」共享游标）；
    /// 两组都扫完后双游标重置、换回星标段从头再扫（见 expandCategoryPool）。
    private var categoryExpandCursors: [HotCategory: (queryIndex: Int, page: Int)] = [:]
    /// 单次单类扩池上限：最多推进 4 个搜索页、最多验证 20 个候选，
    /// 避免一次点击烧光未登录每小时 60 次额度。达上限仍凑不满就先
    /// 显示已有数量并提示；游标/待验证队列/已验证注册表都已保存，
    /// 再点一次「换一批」会从断点继续，不重复验证。
    private let categoryExpansionMaxSearchSteps = 4
    private let categoryExpansionMaxVerifyCandidates = 20

    init() {
        // 查询组版本变更（v1.3.1 降门槛 + 加 updated 段）：旧游标下标
        // 指向的查询已变，通用/单类游标统一重置从头扫；已验证注册表
        // 不动，再扫不会重复验证老候选，只多花几次搜索额度。
        if HotHistoryStore.loadExpansionQueryVersion() != Self.expansionQueryVersion {
            expandQueryIndex = 0
            expandPage = 1
            persistExpandCursor()
            HotHistoryStore.resetCategoryExpandCursors()
            HotHistoryStore.saveExpansionQueryVersion(Self.expansionQueryVersion)
        }
    }

    // MARK: - 入口

    func loadIfNeeded() async {
        guard !didLoad else { return }
        didLoad = true
        // 先读缓存立刻展示，再后台刷新。缓存里的源条目先与当前已启用源
        // 对齐（上次会话删源/停用后杀掉 App，缓存里还留着旧源条目），
        // 对齐后再抽首批，避免已删源的应用闪现一帧。
        if let cached = HotCache.load() {
            hotPool = cached
            hotFromCache = true
            syncCustomSourcePool()
            drawInitialBatch()
        } else {
            // 无缓存（首装/缓存被清）：源条目不依赖网络，先入池，
            // GitHub/AltGallery 还没回来时也能先展示一批源应用。
            syncCustomSourcePool()
            if !hotPool.isEmpty {
                drawInitialBatch()
            }
        }
        // AltGallery 入池与 GitHub 刷新并行：raw 文件不占 API 额度，
        // 失败静默（见 refreshAltGalleryPool），不影响现有池展示。
        // 推荐页缓存（v1.5.7）：先显上次完整列表秒开，后台静默更新。
        if recommendedItems.isEmpty, let cached = RecommendedCache.load() {
            recommendedItems = cached
        }
        async let alt: Void = refreshAltGalleryPool()
        async let hot: Void = refreshHot()
        async let rec: Void = refreshRecommended()
        _ = await (alt, hot, rec)
    }

    /// 下拉刷新入口。实际工作在 viewModel 持有的任务里跑，
    /// refreshable 任务被取消也不会中断刷新，更不会误报「已取消」。
    func refreshCurrent() async {
        switch track {
        case .hot: await refreshHot(force: true)
        case .recommended: await refreshRecommended(force: true)
        case .sources: break // 软件源页自带下拉刷新（SourceStore.refreshAllEnabled）
        }
    }

    /// 商店页出现 / 切回热门链路时调用：按当前设置条数校准展示，
    /// 条数变大而未展示池不足时自动扩池补足（修复改设置不生效）。
    func storeAppeared() {
        guard didLoad, track == .hot else { return }
        refreshBlocked()
        // 从软件源页加源/删源/停用/刷新后切回热门：先重算源条目集合
        // （加源扩池、删停用移除并从当前批剔除），再校准展示条数补位。
        syncCustomSourcePool()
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
            // 若当前批正是该类短批，校准会从本轮未展示池补位并恢复凑不满提示
            // （单类校准不扩池、不打 API，见 ensureHotDisplay）。
            Task { await self.ensureHotDisplay() }
        }
    }

    /// 从详情页/设置改过屏蔽名单后同步：被屏蔽的立刻从当前批移除。
    func refreshBlocked() {
        blockedIDs = HotBlockStore.loadIDs()
        hotItems.removeAll { blockedIDs.contains($0.id) }
    }

    /// 热门卡片长按屏蔽（v1.3.2）：合成源条目的详情走源应用页、
    /// 没有 GitHub 详情页的屏蔽按钮，屏蔽入口统一放在卡片长按菜单，
    /// 保证源条目与 GitHub 条目一样可屏蔽、屏蔽名单对源条目生效。
    /// 屏蔽后立刻从当前批移除；源条目同时被同步移出池子（不占单源
    /// 名额），GitHub 条目留在池中仅展示过滤，与详情页屏蔽一致。
    func blockHotItem(_ item: StoreItem) {
        let displayName = item.originSourceName.map {
            "\(item.repo.name)（\($0)）"
        } ?? item.repo.fullName
        HotBlockStore.block(id: item.id, fullName: displayName)
        refreshBlocked()
        syncCustomSourcePool()
    }

    /// 热门卡片长按解除屏蔽：源条目下一次同步即重新入池，
    /// 这里直接同步让它立刻回到池子（本轮是否展示仍由轮次决定）。
    func unblockHotItem(_ item: StoreItem) {
        HotBlockStore.unblock(id: item.id)
        refreshBlocked()
        syncCustomSourcePool()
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
        if force {
            // 下拉刷新先重算自定义源条目（源在别处刷新/增删后同步），
            // 再顺带强制更新 AltGallery 池（失败静默，不弹窗）。
            syncCustomSourcePool()
            await refreshAltGalleryPool(force: true)
        }
        let includePrerelease = AppSettings.shared.includePrerelease
        do {
            // GitHub 搜索无法直接筛「Release 带 IPA」，先按热度搜 iOS 相关仓库，再逐个验证。
            let repos = try await api.searchRepositories(
                query: expansionQueries[0].query, perPage: expansionPerPage, page: 1,
                sort: expansionQueries[0].sort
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

    /// 未屏蔽池：轮次判定的全集（屏蔽项目不计入「整池抽完」）。
    private var unblockedPool: [StoreItem] {
        hotPool.filter { !blockedIDs.contains($0.id) }
    }

    /// 可展示池：未被屏蔽，且本轮还没展示过。
    private var eligiblePool: [StoreItem] {
        unblockedPool.filter { shownAt[$0.id] == nil }
    }

    /// 本轮已展示池（未屏蔽），按展示时间从早到晚排；
    /// 开新一轮补位时优先挑最早看过的、避开当前批。
    private var shownPool: [StoreItem] {
        unblockedPool
            .filter { shownAt[$0.id] != nil }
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

    /// 某类的可展示池：未屏蔽、本轮未展示、且推断为该类。
    /// 已展示集 shownAt 全分类共用同一套（理由见文件头）：在「全部」
    /// 或别类看过的项目，本轮在该类换一批也不会重复出现，反之亦然。
    private func eligibleItems(for category: HotCategory) -> [StoreItem] {
        guard category != .all else { return eligiblePool }
        return eligiblePool.filter { self.category(of: $0) == category }
    }

    /// 单类凑不满一页时的内嵌提示（不弹窗；限额错误另走 errorMessage 弹窗）。
    /// 轮次制下只有该类池总量本身少于一页才会走到这里（本轮剩余不足
    /// 会先重置该类开新一轮补满，见 drawRoundBatch）。
    private func categoryShortfallNotice(category: HotCategory, count: Int, size: Int) -> String {
        "「\(category.rawValue)」类暂时只找到 \(count) 个（每页 \(size) 个），已全部显示；可再点「换一批」继续查找，或切换到「全部」。"
    }

    /// 加权洗牌（v1.3.2）：轮次制不变（仍从本轮未展示池无放回抽取、
    /// 已展示集照常记录），只是抽取概率按更新时间加权，让最近更新的
    /// 项目（含刚刷新出新版的自定义源应用）更容易先被看到，而不是
    /// 与几年没更新的项目同概率。权重：基础 1；7 天内更新 +1.0、
    /// 30 天内 +0.6、90 天内 +0.3、一年内 +0.1（无日期不加）；
    /// 自定义源条目再 +0.25——用户亲手加的源适度优先，但单源已有
    /// 50 个入池上限，加权幅度也压得低，不会把整批刷成同一个源。
    /// GitHub/AltGallery 条目同规则按 Release 日期加权，混排口径一致。
    /// 实现用 Efraimidis-Spirakis 加权无放回抽样：key = u^(1/w)，
    /// 按 key 降序即加权随机顺序，一次排序 O(n log n)，池规模无压力。
    private func weightedShuffled(_ items: [StoreItem]) -> [StoreItem] {
        guard items.count > 1 else { return items }
        let now = Date()
        return items
            .map { item -> (key: Double, item: StoreItem) in
                let weight = Self.hotDrawWeight(item: item, now: now)
                // u 取 (0,1] 避免 pow(0, …) 把 key 压成 0 扎堆垫底。
                let u = 1.0 - Double.random(in: 0..<1)
                return (pow(u, 1.0 / weight), item)
            }
            .sorted { $0.key > $1.key }
            .map { $0.item }
    }

    private static func hotDrawWeight(item: StoreItem, now: Date) -> Double {
        var weight = 1.0
        if let publishedAt = item.release.publishedAt {
            let ageDays = now.timeIntervalSince(publishedAt) / 86_400
            switch ageDays {
            case ..<7.0: weight += 1.0     // 含未来日期（源日期写错）按最新算
            case ..<30.0: weight += 0.6
            case ..<90.0: weight += 0.3
            case ..<365.0: weight += 0.1
            default: break
            }
        }
        if item.isFromCustomSource { weight += 0.25 }
        return weight
    }

    /// 轮次抽批：先从本轮未展示池随机抽；不足一页且该范围（全部/单类）
    /// 已有本轮展示过的项目时，判定该范围已看完一轮——重置其已展示集
    /// 开新一轮，再从上一轮项目里补满本批（优先最早看过的、避开当前批，
    /// 实在避不开才允许与上一批重叠）。本批尾巴（上一轮最后几个）与
    /// 新一轮补位同批出现、批内不重复，调用方 markShown 后它们同属
    /// 新一轮已展示，不会在新一轮里马上再出现。
    /// - 单类只重置该类项目的已展示标记：其他类/「全部」的轮次进度
    ///   不受影响；代价是该类项目在「全部」里也重新变得可抽（共享
    ///   已展示集的必然结果，换来的是跨分类不重复）。
    /// - 返回 notice 非 nil 表示本批跨了轮次，文案直接给 hotNotice 用。
    /// 调用前应先扩池（扩池能找到新面孔就不用提前开新一轮）。
    private func drawRoundBatch(category: HotCategory, size: Int)
        -> (batch: [StoreItem], notice: String?) {
        var batch = Array(weightedShuffled(eligibleItems(for: category)).prefix(size))
        guard batch.count < size else { return (batch, nil) }
        let batchIDs = Set(batch.map(\.id))
        let scopeShown = shownPool.filter {
            !batchIDs.contains($0.id)
                && (category == .all || self.category(of: $0) == category)
        }
        guard !scopeShown.isEmpty else { return (batch, nil) }
        // 开新一轮：全部 = 清空整个已展示集；单类 = 只清该类项目。
        if category == .all {
            shownAt.removeAll()
        } else {
            for item in unblockedPool where self.category(of: item) == category {
                shownAt.removeValue(forKey: item.id)
            }
        }
        HotHistoryStore.saveShownAt(shownAt)
        let currentIDs = Set(hotItems.map(\.id))
        let refill = scopeShown.filter { !currentIDs.contains($0.id) }
            + scopeShown.filter { currentIDs.contains($0.id) }
        batch += Array(refill.prefix(size - batch.count))
        let notice = category == .all
            ? "已看完一轮，开始新一轮。"
            : "「\(category.rawValue)」类已看完一轮，开始新一轮。"
        return (batch, notice)
    }

    /// 单类一个本轮未展示项目都没找到、且当前批为空（如整批被屏蔽移除）时兜底：
    /// 切回「全部」并抽一混合批。否则空列表下分类 chips 与换一批按钮都不
    /// 渲染，用户无从切回全部。返回 true 表示已按兜底处理（池也空时只切回
    /// 全部，列表仍为空，与「全部」无数据时一致）。
    private func fallbackToAllBatchIfEmpty(size: Int) -> Bool {
        guard hotItems.isEmpty else { return false }
        hotCategory = .all
        // 本轮未展示为空但池里有看过的 = 整池已看完一轮，drawRoundBatch
        // 会重置开新一轮；池空/全屏蔽时 batch 为空，只切回全部。
        let (batch, _) = drawRoundBatch(category: .all, size: size)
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

    /// 首次/缓存展示：从本轮未展示池抽一页；整池本轮都看过则开新一轮
    /// 抽一页并提示；全部被屏蔽则展示为空（设置里解除屏蔽后恢复）。
    private func drawInitialBatch() {
        let size = AppSettings.shared.hotPageSize
        let (batch, notice) = drawRoundBatch(category: .all, size: size)
        hotItems = batch
        hotBatchCategory = .all
        if let notice { hotNotice = notice }
        markShown(hotItems)
    }

    /// 下拉刷新后：换一批本轮没看过的展示；选中单类时只抽该类
    /// （不足先按该类扩池，上限同换一批），该类看完一轮则只重置
    /// 该类开新一轮补满；一个都没有（池空/全屏蔽）才保留当前批。
    private func drawFreshBatchOrKeep() async {
        let size = AppSettings.shared.hotPageSize
        let category = hotCategory
        if category == .all {
            if eligiblePool.count < size {
                await runExpansion(untilUnseen: size)
            }
        } else if eligibleItems(for: category).count < size {
            await runCategoryExpansion(category: category, target: size)
        }
        let (batch, notice) = drawRoundBatch(category: category, size: size)
        guard !batch.isEmpty else {
            if category != .all {
                hotNotice = fallbackToAllBatchIfEmpty(size: size)
                    ? "暂时没找到「\(category.rawValue)」类项目，已切回「全部」显示。"
                    : "暂时没找到「\(category.rawValue)」类项目，已保留当前列表；可稍后再下拉刷新或点「换一批」，或切换到「全部」。"
            } else {
                await ensureHotDisplay()
            }
            return
        }
        hotItems = batch
        hotBatchCategory = category
        markShown(batch)
        hotNotice = notice ?? (category != .all && batch.count < size
            ? categoryShortfallNotice(category: category, count: batch.count, size: size)
            : nil)
    }

    /// 校准当前展示到设置条数：多了裁剪，少了从本轮未展示池补，
    /// 未展示不足先扩池，扩池后仍不足说明整池已看完一轮——开新一轮
    /// 从上一轮项目里补齐（当前批重新记入新一轮已展示，避免下次
    /// 换一批立刻重复当前批）。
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
        // 池空时不校准：首次加载/下拉刷新负责拉数据，避免每次页面
        // 出现都打搜索 API 甚至弹限额错误。
        guard hotItems.count < size, !hotPool.isEmpty else { return }
        let needed = size - hotItems.count
        if hotCategory != .all {
            // 选中单类时的校准（页面出现/改条数）：只在当前批本身就是该类批时，
            // 从该类本轮未展示池里补位；不扩池、不开新一轮——本函数会在每次
            // 页面出现时调用，扩池/重置轮次都交给用户点「换一批」触发。
            // 当前批是混合批/别类批时不动（展示仍按选中类过滤当前批）。
            guard hotBatchCategory == hotCategory else { return }
            let currentIDs = Set(hotItems.map(\.id))
            let additions = Array(weightedShuffled(eligibleItems(for: hotCategory)
                .filter { !currentIDs.contains($0.id) }).prefix(needed))
            if !additions.isEmpty {
                hotItems += additions
                markShown(additions)
            }
            hotNotice = hotItems.count < size
                ? categoryShortfallNotice(category: hotCategory, count: hotItems.count, size: size)
                : nil
            return
        }
        // 只有池总量本身凑不满一页才扩池；池够大只是本轮看完了的，
        // 直接开新一轮补齐——校准是页面出现时自动跑的，不为找新面孔
        // 烧 API 额度，找新面孔交给用户点「换一批」/下拉刷新。
        if unblockedPool.count < size {
            await runExpansion(untilUnseen: needed)
        }
        var additions = Array(weightedShuffled(eligiblePool).prefix(needed))
        var startedNewRound = false
        if additions.count < needed {
            // 本轮未展示凑不齐补位：整池已看完一轮，开新一轮补齐。
            // 先记下当前批与已抽补位，清空已展示集后把它们重新记入
            // 新一轮（见下方 markShown），补位从上一轮其余项目里挑。
            let currentIDs = Set(hotItems.map(\.id))
            let additionIDs = Set(additions.map(\.id))
            let rest = shownPool.filter {
                !currentIDs.contains($0.id) && !additionIDs.contains($0.id)
            }
            if !rest.isEmpty {
                shownAt.removeAll()
                HotHistoryStore.saveShownAt(shownAt)
                startedNewRound = true
                additions += Array(rest.prefix(needed - additions.count))
            }
        }
        guard !additions.isEmpty else { return }
        hotItems += additions
        // 「全部」校准补进的是混合项目，当前批不再是纯单类批。
        hotBatchCategory = .all
        // 开新一轮时整批（含原当前批）都记入新一轮已展示；
        // 未开新一轮时只记新增补位，原当前批本来就在已展示集里。
        markShown(startedNewRound ? hotItems : additions)
        if startedNewRound {
            hotNotice = "已看完一轮，开始新一轮。"
        }
    }

    /// 设置里改了每页条数后调用（商店页 onAppear 也会校准，双保险）。
    func applyHotPageSize() {
        Task { await self.ensureHotDisplay() }
    }

    /// 「换一批」：轮次洗牌——只抽本轮没看过的（未屏蔽），不足一页
    /// 先扩池找新面孔，扩池后仍不足说明该范围已看完一轮，开新一轮
    /// 补满并提示（全部=整池重置，单类=只重置该类，见 drawRoundBatch）。
    /// 选中单类时只刷该类，扩池按该类关键词（有上限）；该类池总量
    /// 本身少于一页时显示已有数量并提示。已展示集全分类共用一套。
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
        // 换一批前重算源条目集合：新加源的应用本批即可抽到，
        // 已删/停用源的应用不会再被抽出（当前批的剔除由同步负责）。
        syncCustomSourcePool()
        // 捕获点击时的选中类：换一批进行中视图会禁用分类 chips，
        // 整批抽完必然与选中类一致，不会出现抽了 A 类却在看 B 类。
        let category = hotCategory
        isShufflingHot = true
        defer { isShufflingHot = false }
        let size = AppSettings.shared.hotPageSize

        // 先用池里本轮未展示的，不够才扩池（单类按该类关键词、搜索/验证
        // 都有单次上限，见 categoryExpansionMax*）。扩池限额等错误已由
        // runExpansion/runCategoryExpansion 走 errorMessage 弹窗（与
        // v1.0.8 相同文案，含「去设置填 Token」入口），这里仍把已找到的
        // 项目展示出来，不因限额整批落空；扩池失败且本轮剩余不足时，
        // drawRoundBatch 会开新一轮补满，不会卡在空批。
        if category == .all {
            if eligiblePool.count < size {
                await runExpansion(untilUnseen: size)
            }
        } else if eligibleItems(for: category).count < size {
            await runCategoryExpansion(category: category, target: size)
        }
        let (batch, notice) = drawRoundBatch(category: category, size: size)
        guard !batch.isEmpty else {
            // 一个该范围项目都没有（池空/全屏蔽/扩池失败）：保留当前批
            // （清空会让分类 chips 与换一批按钮一起消失，用户无从操作）；
            // 当前批本就为空且选中单类时兜底切回「全部」抽混合批。
            if category != .all {
                hotNotice = fallbackToAllBatchIfEmpty(size: size)
                    ? "暂时没找到「\(category.rawValue)」类项目，已切回「全部」显示。"
                    : "暂时没找到「\(category.rawValue)」类项目，已保留当前列表；可稍后再点「换一批」，或切换到「全部」。"
            }
            return
        }
        hotItems = batch
        hotBatchCategory = category
        markShown(batch)
        hotNotice = notice ?? (category != .all && batch.count < size
            ? categoryShortfallNotice(category: category, count: batch.count, size: size)
            : nil)
    }

    // MARK: - 热门精选：扩池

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

    /// 单类增量扩池：直到该类本轮未展示数量达标，或单次上限到达。
    /// 类查询组与通用查询组都扫完时双游标重置、从星标段再扫一轮
    /// （updated 段已在查询组尾部，重置即换回星标排序重扫）。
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
            let expansionQuery: ExpansionQuery
            let page: Int
            let isCategoryQuery: Bool
            if let queries = categoryExpansionQueries[category],
               categoryCursor(for: category).queryIndex < queries.count {
                let cursor = categoryCursor(for: category)
                expansionQuery = queries[cursor.queryIndex]
                page = cursor.page
                isCategoryQuery = true
            } else if expandQueryIndex < expansionQueries.count {
                // 该类查询组耗尽（或「其他」本就无类查询）：转通用查询组，
                // 与「全部」扩池共享游标和候选池，搜回来的别类候选也不浪费。
                expansionQuery = expansionQueries[expandQueryIndex]
                page = expandPage
                isCategoryQuery = false
            } else {
                // 类组 + 通用组都扫完（含 updated 段）：双游标重置，
                // 换回星标段从头再扫，发现期间新出现的仓库/Release。
                // 已验证注册表不清空，老候选入队时会被跳过不重复验证。
                // 本次调用仍受 searchSteps 上限约束，不会无限搜。
                resetExpandCursor()
                if let queries = categoryExpansionQueries[category], let first = queries.first {
                    categoryExpandCursors[category] = (0, 1)
                    HotHistoryStore.saveCategoryExpandCursor(
                        category: category, queryIndex: 0, page: 1)
                    expansionQuery = first
                    page = 1
                    isCategoryQuery = true
                } else {
                    expansionQuery = expansionQueries[0]
                    page = 1
                    isCategoryQuery = false
                }
            }
            searchSteps += 1
            let repos = try await api.searchRepositories(
                query: expansionQuery.query, perPage: expansionPerPage, page: page,
                sort: expansionQuery.sort)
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

    /// 增量扩池：逐页拉搜索候选、逐批验证，直到本轮未展示数量达标。
    /// 单次最多推进 8 个搜索页、最多验证 40 个候选，避免一次点击烧光
    /// API 额度（待验证队列很长时旧逻辑会一口气验完整个队列）。
    /// 查询组全部扫完（含 updated 段）后游标重置、换回星标段从头再扫；
    /// 已验证注册表保证老候选不重复验证，再扫只发现新面孔。
    private func expandPool(untilUnseen target: Int) async throws {
        let includePrerelease = AppSettings.shared.includePrerelease
        var searchSteps = 0
        var verifiedCandidates = 0
        while eligiblePool.count < target {
            if pendingCandidates.isEmpty {
                guard searchSteps < 8 else { return }
                if expandQueryIndex >= expansionQueries.count {
                    resetExpandCursor()
                }
                searchSteps += 1
                let expansionQuery = expansionQueries[expandQueryIndex]
                let repos = try await api.searchRepositories(
                    query: expansionQuery.query,
                    perPage: expansionPerPage,
                    page: expandPage,
                    sort: expansionQuery.sort
                )
                advanceExpandCursor(resultCount: repos.count)
                enqueueCandidates(repos)
                if pendingCandidates.isEmpty {
                    continue
                }
            }
            guard verifiedCandidates < 40 else { return }
            let before = pendingCandidates.count
            try await verifyPending(untilUnseen: target, includePrerelease: includePrerelease,
                                    maxCandidates: 40 - verifiedCandidates)
            verifiedCandidates += before - pendingCandidates.count
        }
    }

    /// 游标重置到查询组开头（星标段），供扫完一整轮后重扫。
    private func resetExpandCursor() {
        expandQueryIndex = 0
        expandPage = 1
        persistExpandCursor()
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

    /// 从待验证队列逐批（每批 5 个）验证 IPA，达标或达单次上限即停，
    /// 没验证到的候选留在队列里下次接着用，不浪费额度。
    private func verifyPending(untilUnseen target: Int, includePrerelease: Bool,
                               maxCandidates: Int = .max) async throws {
        var verified = 0
        while eligiblePool.count < target, !pendingCandidates.isEmpty,
              verified < maxCandidates {
            let chunkCount = min(5, pendingCandidates.count, maxCandidates - verified)
            try await verifyNextChunk(includePrerelease: includePrerelease,
                                      chunkCount: chunkCount)
            verified += chunkCount
        }
    }

    private func verifyPending(untilPoolCount target: Int, includePrerelease: Bool) async throws {
        while hotPool.count < target, !pendingCandidates.isEmpty {
            try await verifyNextChunk(includePrerelease: includePrerelease)
        }
    }

    private func verifyNextChunk(includePrerelease: Bool, chunkCount: Int = 5) async throws {
        let chunk = Array(pendingCandidates.prefix(chunkCount))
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

    // MARK: - 热门精选：AltGallery 入池

    /// AltGallery 精选源（bebound/AltGallery，134 个应用，all-apps.json
    /// 每 6 小时更新）。raw 文件不占 GitHub API 额度；拉取/解析失败
    /// 一律静默，现有池照常展示，绝不弹窗打扰。
    private static let altGalleryURL =
        URL(string: "https://raw.githubusercontent.com/bebound/AltGallery/master/all-apps.json")!
    private static let altGalleryRefreshInterval: TimeInterval = 6 * 3600
    private static let altGalleryDateFormatter = ISO8601DateFormatter()

    func refreshAltGalleryPool(force: Bool = false) async {
        if let running = altGalleryTask {
            await running.value
            // 已有任务在跑时 force 请求被合并掉：下拉刷新与启动拉取
            // 撞车时数据本来就是刚拉的，无需再拉一遍。
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performRefreshAltGalleryPool(force: force)
            self.altGalleryTask = nil
        }
        altGalleryTask = task
        await task.value
    }

    private func performRefreshAltGalleryPool(force: Bool) async {
        // 6 小时内拉过且池里已有 AltGallery 合成条目就跳过；
        // 池缓存被清/合成条目全被 GitHub 验证条目顶替时强制重拉，
        // 避免时间戳新鲜但池里其实没有 AltGallery 项目。
        if !force,
           let fetchedAt = HotHistoryStore.loadAltGalleryFetchedAt(),
           Date().timeIntervalSince(fetchedAt) < Self.altGalleryRefreshInterval,
           hotPool.contains(where: { $0.repo.id < 0 }) {
            return
        }
        // 展示加速：镜像优先、失败回退直连（v1.3.5），首装热门池更快出内容。
        guard let data = try? await DisplayMirror.data(
                from: Self.altGalleryURL.absoluteString, timeout: 15),
              let file = try? JSONDecoder().decode(AltGalleryFile.self, from: data)
        else { return }
        let items = file.apps.compactMap { Self.storeItem(fromAltGalleryApp: $0) }
        guard !items.isEmpty else { return }
        mergeAltGalleryIntoPool(items)
        HotHistoryStore.saveAltGalleryFetchedAt(Date())
        // 首次安装 GitHub 还没回来/限流时，先用 AltGallery 池展示一批；
        // 已有展示批时不打扰，下一批换一批自然包含新入池项目。
        if hotItems.isEmpty, hotCategory == .all {
            drawInitialBatch()
        }
    }

    /// AltGallery 条目入池：按 id（repo fullName 小写）与现有池去重。
    /// 已有 GitHub 验证条目（repo.id > 0，真实星标/语言/Release）优先，
    /// 不被合成条目覆盖；已有自定义源条目（originSourceURL 非 nil）
    /// 同样优先——用户亲手加的源信息更全（源版本列表/sha256/源名标注），
    /// 不被 AltGallery 顶掉；已有 AltGallery 合成条目（repo.id < 0 且
    /// 无来源标记）则用新数据更新版本/下载链接，避免池里冻着旧版。
    /// 再按 bundleId 去重：同一应用已以别的仓库/源条目在池时跳过，
    /// 避免热门里同应用出现两次。入池后走同一套 HotCache 持久化。
    private func mergeAltGalleryIntoPool(_ items: [StoreItem]) {
        var byID = Dictionary(uniqueKeysWithValues: hotPool.map { ($0.id, $0) })
        var bundleOwners: [String: String] = [:] // bundleId 小写 -> 占用条目 id
        for item in hotPool {
            if let bundle = item.bundleIdentifier?.lowercased(), !bundle.isEmpty {
                bundleOwners[bundle] = item.id
            }
        }
        var changed = false
        for item in items {
            if let existing = byID[item.id],
               existing.repo.id > 0 || existing.isFromCustomSource {
                continue
            }
            if let bundle = item.bundleIdentifier?.lowercased(), !bundle.isEmpty,
               let ownerID = bundleOwners[bundle], ownerID != item.id {
                continue
            }
            byID[item.id] = item
            if let bundle = item.bundleIdentifier?.lowercased(), !bundle.isEmpty {
                bundleOwners[bundle] = item.id
            }
            categoryCache.removeValue(forKey: item.id)
            changed = true
        }
        guard changed else { return }
        hotPool = byID.values.sorted { $0.repo.stargazersCount > $1.repo.stargazersCount }
        persistPool()
    }

    /// 把一个 AltGallery 应用映射为 StoreItem：owner/repo/tag/文件名
    /// 全部从 downloadURL 的 github.com/{owner}/{repo}/releases/download/
    /// {tag}/{file} 解析，解析不了（非 GitHub Release 直链、非 IPA）
    /// 直接跳过——不造 bundleId 假仓库，因为详情页历史版本、收藏监控、
    /// 转 LCSign 都靠真实 owner/repo/tag 打 GitHub API，假仓库会全线
    /// 失效。tag 用 URL 里的真实 release tag（不是 version 字段，
    /// 两者常不一致如 version 2.3.1 / tag v2.3），收藏监控的 knownTag
    /// 才能与 GitHub 最新 tag 对得上。repo.name 必须是真实仓库名
    /// （repoName 计算属性即 name），应用名放 release.name 展示。
    /// 星标/语言 AltGallery 没有，给 0/nil（卡片显示 0 星，属已知取舍；
    /// 该仓库日后被 GitHub 搜索验证入池时会顶替为真实元数据）。
    private static func storeItem(fromAltGalleryApp app: AltGalleryApp) -> StoreItem? {
        guard let version = app.versions?.first,
              let downloadURL = version.downloadURL,
              let parsed = parseGitHubReleaseURL(downloadURL)
        else { return nil }
        let owner = parsed.owner
        let repo = parsed.repo
        let tag = parsed.tag
        let fileName = parsed.fileName
        let fullName = "\(owner)/\(repo)"
        let date = version.date.flatMap { Self.altGalleryDateFormatter.date(from: $0) }
        // tag 可能含中文/特殊字符，拼 Release 链接前编码（iOS 16 的
        // URL(string:) 对未编码非 ASCII 返回 nil，详情页链接会消失）。
        let encodedTag = tag.addingPercentEncoding(
            withAllowedCharacters: .urlPathAllowed) ?? tag
        let asset = GHAsset(
            id: syntheticID("altgallery-asset|\(fullName.lowercased())|\(tag)|\(fileName)"),
            name: fileName,
            size: version.size ?? 0,
            browserDownloadURL: downloadURL,
            digest: nil,
            downloadCount: nil,
            updatedAt: date
        )
        let release = GHRelease(
            id: syntheticID("altgallery-release|\(fullName.lowercased())|\(tag)"),
            tagName: tag,
            name: [app.name, version.version].compactMap { $0 }
                .filter { !$0.isEmpty }.joined(separator: " "),
            body: version.localizedDescription ?? app.localizedDescription,
            draft: false,
            prerelease: false,
            publishedAt: date,
            htmlURL: "https://github.com/\(owner)/\(repo)/releases/tag/\(encodedTag)",
            assets: [asset]
        )
        let repository = GHRepository(
            id: syntheticID("altgallery-repo|\(fullName.lowercased())"),
            name: repo,
            fullName: fullName,
            owner: GHOwner(login: owner, avatarURL: app.iconURL),
            description: app.subtitle ?? app.localizedDescription,
            stargazersCount: 0,
            language: nil,
            htmlURL: "https://github.com/\(owner)/\(repo)",
            updatedAt: date,
            topics: sourceCategoryTopics(category: app.category)
        )
        // bundleId 一并带上：与自定义源条目跨来源去重（见 merge 函数）。
        // origin* 不填：AltGallery 是内置精选、不是用户自定义源，
        // 不能被 syncCustomSourcePool 当源条目误删。
        return StoreItem(repo: repository, release: release,
                         bundleIdentifier: app.bundleIdentifier)
    }

    /// 解析 GitHub Release 下载直链：
    /// (http|https)://github.com/{owner}/{repo}/releases/download/{tag}/{file}
    /// 且 file 必须是 IPA 资产。AltGallery 入池与自定义源入池共用：
    /// 解析成功说明有真实仓库，详情/历史版本/收藏监控可走 GitHub 页。
    private static func parseGitHubReleaseURL(_ downloadURL: String)
        -> (owner: String, repo: String, tag: String, fileName: String)? {
        guard let components = URLComponents(string: downloadURL),
              components.scheme == "https" || components.scheme == "http",
              components.host == "github.com" || components.host == "www.github.com"
        else { return nil }
        // path 切分（百分号编码已解码）: [owner, repo, "releases", "download", tag, file]
        let parts = components.path.split(separator: "/").map(String.init)
        guard parts.count == 6, parts[2] == "releases", parts[3] == "download" else {
            return nil
        }
        let owner = parts[0]
        let repo = parts[1]
        let tag = parts[4]
        let fileName = parts[5]
        guard !owner.isEmpty, !repo.isEmpty, !tag.isEmpty,
              AssetFilter.isIPAAsset(name: fileName) else { return nil }
        return (owner, repo, tag, fileName)
    }

    /// AltSource 分类 -> topics，让现有 HotCategoryClassifier 能推断：
    /// utilities/developer/productivity→工具，entertainment/photo-video/
    /// music→影音，games→游戏，其余（social/lifestyle/未知等）只给 ios，
    /// 靠应用名/副标题/描述推断，推断不出归「其他」。AltGallery 与
    /// 自定义源共用同一映射，保证同一应用两条链路分类一致。
    private static func sourceCategoryTopics(category: String?) -> [String] {
        switch category?.lowercased() {
        case "utilities", "utility", "tools", "developer", "developer-tools",
             "productivity":
            return ["ios", "utilities"]
        case "entertainment", "music": return ["ios", "media"]
        case "photo-video", "photo", "video": return ["ios", "photo"]
        case "games", "game": return ["ios", "game"]
        default: return ["ios"]
        }
    }

    /// 合成条目稳定负 ID：与 GitHub 真实正 ID 永不撞号，
    /// mergeAltGalleryIntoPool 靠符号区分合成/验证条目。
    private static func syntheticID(_ key: String) -> Int {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return -(Int(hash & 0x7FFF_FFFF) + 1)
    }

    // MARK: - 热门精选：自定义软件源入池（v1.3.2）

    /// 单源入池上限：一个大源（如 AltGallery 134 个）不能把热门池
    /// 淹没成单源列表；按最新版本日期取新 50 个，其余仍可在软件源页
    /// 浏览/下载，只是不进热门随机池。
    private static let customSourcePoolCapPerSource = 50

    /// 按当前已启用自定义源重算池中源条目集合（同步、只读 SourceStore
    /// 已缓存应用，不发网络请求；源本身的刷新由软件源页负责）。
    /// 调用时机：首载（缓存对齐）、切回热门页、换一批、下拉刷新——
    /// 加源扩池、删源/停用同步移除、源刷新后版本/日期同步更新，
    /// 都在这几个时机收敛，不需要源侧发通知。
    /// 规则：
    /// - 只纳入已启用源；每源按最新版本日期降序（无日期垫底、精选
    ///   优先）取至多 50 个可入池应用（被去重/屏蔽跳过的不占名额）；
    /// - 与池中非源条目（GitHub 验证/AltGallery）按 id（仓库全名）
    ///   与 bundleId 去重，已有条目优先，源条目不重复入池——同一
    ///   仓库日后被 GitHub 验证顶替后，源版本也不会再挤回来；
    /// - 源条目之间同样按 id + bundleId 去重，先到先得（源顺序即
    ///   SourceStore 存储顺序，源内新版本优先）；
    /// - 被屏蔽的源应用不入池（不占单源名额），解除屏蔽后下次同步
    ///   自动回来；屏蔽判定与展示过滤共用同一 blockedIDs；
    /// - 当前批同步对齐：源条目被移除（删源/停用/被去重）时从当前批
    ///   剔除，版本更新时换成新数据；若该仓库已被 GitHub 验证条目
    ///   顶替入池，当前批换成 GitHub 版继续展示，不无故缩批。
    ///   剔除造成的短批由 ensureHotDisplay 在页面出现时补位。
    /// - 已展示集 shownAt 不动：移除的源应用若同轮重新加回，仍算
    ///   本轮看过、不重复出现，保住轮次洗牌不重复的承诺；新加源的
    ///   新应用没有展示记录，下一批即可抽到。
    private func syncCustomSourcePool() {
        let enabledSources: [SoftwareSource] =
            SourceStore.shared.sources.filter { $0.isEnabled }
        let nonSourceItems: [StoreItem] = hotPool.filter { !$0.isFromCustomSource }
        let nonSourceByID: [String: StoreItem] = Dictionary(
            uniqueKeysWithValues: nonSourceItems.map { ($0.id, $0) })
        var takenIDs = Set(nonSourceByID.keys)
        var takenBundles = Set<String>()
        for item in nonSourceItems {
            if let bundle = item.bundleIdentifier?.lowercased(), !bundle.isEmpty {
                takenBundles.insert(bundle)
            }
        }

        var desired: [StoreItem] = []
        for source in enabledSources {
            // 源内按更新时间取新：最新版本日期降序，无日期垫底，
            // 同日期精选优先、再按名称，保证截断结果稳定可预期。
            let sortedApps: [SourceApp] = source.apps.sorted {
                (lhs: SourceApp, rhs: SourceApp) -> Bool in
                let lhsDate = lhs.latestVersion?.date
                let rhsDate = rhs.latestVersion?.date
                if lhsDate != rhsDate {
                    return (lhsDate ?? .distantPast) > (rhsDate ?? .distantPast)
                }
                if lhs.isFeatured != rhs.isFeatured { return lhs.isFeatured }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            var acceptedFromSource = 0
            for app in sortedApps {
                guard acceptedFromSource < Self.customSourcePoolCapPerSource else { break }
                guard let item = Self.storeItem(fromSourceApp: app, source: source)
                else { continue }
                guard !blockedIDs.contains(item.id),
                      !takenIDs.contains(item.id) else { continue }
                if let bundle = item.bundleIdentifier?.lowercased(), !bundle.isEmpty,
                   takenBundles.contains(bundle) {
                    continue
                }
                desired.append(item)
                takenIDs.insert(item.id)
                if let bundle = item.bundleIdentifier?.lowercased(), !bundle.isEmpty {
                    takenBundles.insert(bundle)
                }
                acceptedFromSource += 1
            }
        }

        let desiredByID: [String: StoreItem] = Dictionary(
            uniqueKeysWithValues: desired.map { ($0.id, $0) })
        // 当前批对齐（池子没变也要做：批里可能留着已被 GitHub 版
        // 顶替或刚被屏蔽的旧源条目）。
        hotItems = hotItems.compactMap { (item: StoreItem) -> StoreItem? in
            guard item.isFromCustomSource else { return item }
            return desiredByID[item.id] ?? nonSourceByID[item.id]
        }

        let currentSourceItems = hotPool.filter { $0.isFromCustomSource }
        guard Set(currentSourceItems) != Set(desired)
                || currentSourceItems.count != desired.count else { return }
        for item in currentSourceItems + desired {
            categoryCache.removeValue(forKey: item.id)
        }
        hotPool = (nonSourceItems + desired).sorted {
            if $0.repo.stargazersCount != $1.repo.stargazersCount {
                return $0.repo.stargazersCount > $1.repo.stargazersCount
            }
            return ($0.release.publishedAt ?? .distantPast)
                > ($1.release.publishedAt ?? .distantPast)
        }
        // 直接写缓存（含池被清空的情况）：删光源后旧缓存不能在下次
        // 启动把源条目复活；空池缓存 load 时按无缓存处理、首载同步
        // 也会再对齐一遍，双保险。
        HotCache.save(hotPool)
    }

    /// 把一个自定义源应用映射为热门 StoreItem。只取最新版本入池
    /// （历史版本在详情页看：GitHub 型走仓库 Release 列表，合成型
    /// 走源版本列表）。两条路径：
    /// - 下载链接是 GitHub Release IPA 直链：解析真实 owner/repo/tag，
    ///   与 AltGallery 入池同构，详情/历史/收藏监控走 GitHub 页，
    ///   id 即仓库全名，天然与 GitHub/AltGallery 条目去重顶替；
    /// - 非 GitHub 直链（第三方托管、网页嗅探、直链源等）：合成展示
    ///   条目，repo.name 为应用名、fullName 为 bundleId/开发者/源名
    ///   展示串、owner 固定 "source"，originIsSynthetic=true，
    ///   StoreView 据此把详情路由到 SourceAppDetailView，下载直链、
    ///   sha256 校验、源级镜像、收藏监控全部按源走，不打假仓库。
    /// 跳过（不入池）的情况：无版本、下载链接非 http(s) 或无法解析、
    /// 链接明确指向非 IPA 文件（zip/dmg/apk 等）。无扩展名的下载
    /// 接口链接照常入池，资产名合成补 .ipa 后缀保证可下载展示。
    private static func storeItem(fromSourceApp app: SourceApp,
                                  source: SoftwareSource) -> StoreItem? {
        guard let version = app.latestVersion else { return nil }
        let downloadURL = version.downloadURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: downloadURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else { return nil }
        let pathExtension = url.pathExtension.lowercased()
        let nonIPAExtensions: Set<String> = [
            "zip", "dmg", "pkg", "apk", "exe", "deb", "tar", "gz",
            "7z", "rar", "pdf", "mp4", "mov",
        ]
        guard !nonIPAExtensions.contains(pathExtension) else { return nil }

        let appName = nonEmpty(app.name) ?? "未命名应用"
        let sourceName = nonEmpty(source.name) ?? "软件源"
        let bundleID = nonEmpty(app.bundleIdentifier)
        let date = version.date
        let digest = DigestParser.sha256Hex(from: version.sha256)
            .map { "sha256:" + $0 }
        let versionLabel = nonEmpty(version.version)
        // 显式标 [String?]：appName 是 String、versionLabel 是 String?，
        // 不靠数组字面量可选提升推断元素类型。
        let releaseNameParts: [String?] = [appName, versionLabel]
        let releaseName = releaseNameParts.compactMap { $0 }
            .joined(separator: " ")
        let description = nonEmpty(app.subtitle) ?? nonEmpty(app.descriptionText)
        let topics = sourceCategoryTopics(category: app.category)

        if let parsed = parseGitHubReleaseURL(downloadURL) {
            let fullName = "\(parsed.owner)/\(parsed.repo)"
            // tag 可能含中文/特殊字符，拼 Release 链接前编码（同 AltGallery）。
            let encodedTag = parsed.tag.addingPercentEncoding(
                withAllowedCharacters: .urlPathAllowed) ?? parsed.tag
            let asset = GHAsset(
                id: syntheticID("source-asset|\(source.url.lowercased())|\(app.key)|\(downloadURL)"),
                name: parsed.fileName,
                size: version.size ?? 0,
                browserDownloadURL: downloadURL,
                digest: digest,
                downloadCount: nil,
                updatedAt: date
            )
            let release = GHRelease(
                id: syntheticID("source-release|\(source.url.lowercased())|\(app.key)|\(parsed.tag)"),
                tagName: parsed.tag,
                name: releaseName,
                body: nonEmpty(version.notes) ?? nonEmpty(app.descriptionText),
                draft: false,
                prerelease: false,
                publishedAt: date,
                htmlURL: "https://github.com/\(parsed.owner)/\(parsed.repo)/releases/tag/\(encodedTag)",
                assets: [asset]
            )
            let repository = GHRepository(
                id: syntheticID("source-repo|\(fullName.lowercased())"),
                name: parsed.repo,
                fullName: fullName,
                owner: GHOwner(login: parsed.owner, avatarURL: app.iconURL),
                description: description,
                stargazersCount: 0,
                language: nil,
                htmlURL: "https://github.com/\(parsed.owner)/\(parsed.repo)",
                updatedAt: date,
                topics: topics
            )
            return StoreItem(
                repo: repository, release: release,
                bundleIdentifier: bundleID,
                originSourceName: sourceName,
                originSourceURL: source.url,
                originAppKey: app.key,
                originIsSynthetic: false
            )
        }

        // 合成条目：资产名优先链接文件名并确保 IPA 后缀（与源详情页
        // SourceSynthetic 同规则），链接无可用文件名时用应用名。
        let assetName = syntheticAssetName(downloadURL: downloadURL, appName: appName)
        let tag = versionLabel ?? "latest"
        let asset = GHAsset(
            id: syntheticID("source-asset|\(source.url.lowercased())|\(app.key)|\(downloadURL)"),
            name: assetName,
            size: version.size ?? 0,
            browserDownloadURL: downloadURL,
            digest: digest,
            downloadCount: nil,
            updatedAt: date
        )
        let release = GHRelease(
            id: syntheticID("source-release|\(source.url.lowercased())|\(app.key)|\(tag)"),
            tagName: tag,
            name: releaseName,
            body: nonEmpty(version.notes) ?? nonEmpty(app.descriptionText),
            draft: false,
            prerelease: false,
            publishedAt: date,
            htmlURL: source.url,
            assets: [asset]
        )
        let repository = GHRepository(
            id: syntheticID("source-repo|\(source.url.lowercased())|\(app.key)"),
            name: appName,
            fullName: bundleID ?? nonEmpty(app.developerName) ?? sourceName,
            owner: GHOwner(login: SourceTrackedID.owner, avatarURL: app.iconURL),
            description: description,
            stargazersCount: 0,
            language: nil,
            htmlURL: source.url,
            updatedAt: date,
            topics: topics
        )
        return StoreItem(
            repo: repository, release: release,
            bundleIdentifier: bundleID,
            originSourceName: sourceName,
            originSourceURL: source.url,
            originAppKey: app.key,
            originIsSynthetic: true
        )
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// 合成资产文件名：链接文件名是 IPA 就用它；有可用名字但后缀
    /// 不是 IPA（如无扩展名下载接口）补 .ipa；完全无名字用应用名
    /// （斜杠/冒号替换掉，避免下载落盘路径出问题）。
    private static func syntheticAssetName(downloadURL: String, appName: String) -> String {
        let path = URL(string: downloadURL)?.path ?? downloadURL
        var name = (path as NSString).lastPathComponent
        name = name.removingPercentEncoding ?? name
        let lower = name.lowercased()
        if lower.hasSuffix(".ipa") || lower.hasSuffix(".tipa") {
            let stem = String(name.dropLast(lower.hasSuffix(".tipa") ? 5 : 4))
            if stem.contains(where: { $0.isLetter || $0.isNumber }) {
                return name
            }
        }
        if !name.isEmpty, name.contains(where: { $0.isLetter || $0.isNumber }) {
            return name + ".ipa"
        }
        let fallback = appName
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return (fallback.isEmpty ? "app" : fallback) + ".ipa"
    }

    // MARK: - 少年歌行pro推荐

    /// force=true 为用户下拉刷新：强制联网，失败时提示；
    /// 后台静默更新（force=false）失败/限流一律保留缓存不打扰。
    func refreshRecommended(force: Bool = false) async {
        if let running = recommendedRefreshTask {
            await running.value
            if !force { return }
            // 下拉刷新撞上后台更新：等它结束后再强制跑一轮，
            // 保证手动刷新一定拿到最新结果。
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performRefreshRecommended(force: force)
            self.recommendedRefreshTask = nil
        }
        recommendedRefreshTask = task
        await task.value
    }

    private func performRefreshRecommended(force: Bool) async {
        // 有缓存时后台更新不转圈，列表直接可看；无缓存或手动刷新才显示加载态。
        isLoadingRecommended = recommendedItems.isEmpty || force
        defer { isLoadingRecommended = false }
        let includePrerelease = AppSettings.shared.includePrerelease
        let hasCache = !recommendedItems.isEmpty

        let recommendations: [Recommendation]
        if let fetched = try? await api.fetchRecommendations(), !fetched.isEmpty {
            recommendations = fetched
        } else if hasCache {
            return // 拉不到新名单：保留缓存列表，静默结束
        } else if let bundled = Self.bundledRecommendations() {
            recommendations = bundled
        } else {
            recommendations = []
        }

        // 并发验证（v1.5.7，旧版 13 项串行）：每批 5 个，结果按名单顺序回填。
        var slots: [StoreItem?] = Array(repeating: nil, count: recommendations.count)
        var rateLimited = false
        var index = 0
        while index < recommendations.count {
            let batch = Array(recommendations[index..<min(index + 5, recommendations.count)])
            let base = index
            index += batch.count
            let api = self.api
            let results = await withTaskGroup(of: (Int, StoreItem?, Bool).self) { group in
                for (offset, rec) in batch.enumerated() {
                    group.addTask {
                        do {
                            let repo = try await api.repository(owner: rec.owner, repo: rec.repo)
                            if var item = try await api.verifiedStoreItem(repo: repo, includePrerelease: includePrerelease) {
                                item.recommendationNote = rec.note
                                item.recommendationCategory = rec.category
                                return (base + offset, item, false)
                            }
                            return (base + offset, nil, false)
                        } catch let error as GitHubAPIError {
                            if case .rateLimited = error {
                                return (base + offset, nil, true)
                            }
                            return (base + offset, nil, false)
                        } catch {
                            return (base + offset, nil, false)
                        }
                    }
                }
                var collected: [(Int, StoreItem?, Bool)] = []
                for await result in group { collected.append(result) }
                return collected
            }
            for (slot, item, limited) in results {
                slots[slot] = item
                if limited { rateLimited = true }
            }
            if rateLimited { break }
        }
        let items = slots.compactMap { $0 }

        if rateLimited {
            // 限流：有缓存保留缓存；手动刷新或无缓存时才提示。
            if force || !hasCache {
                errorMessage = GitHubAPIError.rateLimited(resetAt: nil).errorDescription
            }
            if hasCache { return }
        }
        if !items.isEmpty {
            if items != recommendedItems {
                recommendedItems = items
            }
            RecommendedCache.save(items)
        } else if recommendedItems.isEmpty {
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
    /// 扩池查询组版本：查询组变更时递增，旧游标统一重置。
    private static let expansionVersionKey = "hotExpansionQueryVersion"
    /// AltGallery 上次成功拉取时间（6 小时内不重复拉）。
    private static let altGalleryFetchedAtKey = "hotAltGalleryFetchedAt"

    /// 读取本轮已展示集（id -> 展示时间）。兼容两代旧数据：
    /// 10 小时冷却版的时间戳直接当作本轮已展示（升级后不立刻重复
    /// 刚看过的，整池抽完开新一轮时清空）；更早的纯 ID 列表版迁移时
    /// 统一记为升级时刻展示过。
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
        // 轮次制下不能按时间过期（轮次可能持续数周，过期会破坏
        // 一轮内不重复）；只设 10000 条上限防无限膨胀，超限保留
        // 最近展示的（被挤掉的最早展示项目可能提前重现，池规模
        // 远小于上限时不会触发）。
        var kept = shownAt
        if kept.count > 10000 {
            kept = Dictionary(uniqueKeysWithValues:
                kept.sorted { $0.value > $1.value }.prefix(10000).map { ($0.key, $0.value) })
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

    static func resetCategoryExpandCursors() {
        UserDefaults.standard.removeObject(forKey: categoryCursorKey)
    }

    static func loadExpansionQueryVersion() -> Int {
        UserDefaults.standard.integer(forKey: expansionVersionKey)
    }

    static func saveExpansionQueryVersion(_ version: Int) {
        UserDefaults.standard.set(version, forKey: expansionVersionKey)
    }

    static func loadAltGalleryFetchedAt() -> Date? {
        let raw = UserDefaults.standard.double(forKey: altGalleryFetchedAtKey)
        return raw > 0 ? Date(timeIntervalSince1970: raw) : nil
    }

    static func saveAltGalleryFetchedAt(_ date: Date) {
        UserDefaults.standard.set(date.timeIntervalSince1970, forKey: altGalleryFetchedAtKey)
    }
}

// MARK: - AltGallery 数据模型（all-apps.json，字段全可选容忍上游漂移）

private struct AltGalleryFile: Decodable {
    let apps: [AltGalleryApp]
}

private struct AltGalleryApp: Decodable {
    let name: String?
    let bundleIdentifier: String?
    let subtitle: String?
    let localizedDescription: String?
    let iconURL: String?
    let category: String?
    let versions: [AltGalleryVersion]?
}

private struct AltGalleryVersion: Decodable {
    let version: String?
    /// ISO8601 字符串；个别条目格式异常时只丢日期，不拖垮整文件解析。
    let date: String?
    let localizedDescription: String?
    let downloadURL: String?
    let size: Int64?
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

    /// 整体替换屏蔽名单（v1.5.8 备份导入合并/全覆盖共用），空字典即清空。
    static func replaceAll(_ all: [String: String]) {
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

// MARK: - 少年歌行pro推荐本地缓存（v1.5.7）

/// 完整推荐列表落盘：进页先显缓存秒开，后台静默更新替换。
/// 结构带时间戳；新字段 decodeIfPresent 兼容，旧缓存解码失败
/// 只当无缓存处理，不影响联网刷新。
enum RecommendedCache {
    private struct Payload: Codable {
        var savedAt: Date?
        var items: [StoreItem]?

        enum CodingKeys: String, CodingKey { case savedAt, items }

        init(savedAt: Date, items: [StoreItem]) {
            self.savedAt = savedAt
            self.items = items
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            savedAt = try container.decodeIfPresent(Date.self, forKey: .savedAt)
            items = try container.decodeIfPresent([StoreItem].self, forKey: .items)
        }
    }

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("recommended-items-cache.json")
    }

    static func save(_ items: [StoreItem]) {
        guard !items.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(Payload(savedAt: Date(), items: items)) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    static func load() -> [StoreItem]? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: fileURL),
              let payload = try? decoder.decode(Payload.self, from: data),
              let items = payload.items, !items.isEmpty else {
            return nil
        }
        return items
    }
}
