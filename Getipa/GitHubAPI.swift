import Foundation

enum GitHubAPIError: LocalizedError {
    case rateLimited(resetAt: Date?)
    case notFound
    case http(Int)
    case network(String)
    case decoding

    var isRateLimited: Bool {
        if case .rateLimited = self { return true }
        return false
    }

    var errorDescription: String? {
        switch self {
        case .rateLimited(let resetAt):
            if let resetAt {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "zh_CN")
                formatter.dateFormat = "HH:mm"
                return "GitHub API 额度已用完（未登录每小时 60 次），约 \(formatter.string(from: resetAt)) 后恢复。到「设置 → GitHub Token」填入 Token 可提高到每小时 5000 次（设置页有教程），或稍后再试。"
            }
            return "GitHub API 额度已用完（未登录每小时 60 次）。到「设置 → GitHub Token」填入 Token 可提高到每小时 5000 次（设置页有教程），或稍后再试。"
        case .notFound:
            return "没有找到这个仓库或 Release，请确认链接是否正确。"
        case .http(let code):
            return "GitHub 返回了错误（HTTP \(code)），请稍后再试。"
        case .network(let message):
            return "网络请求失败：\(message)"
        case .decoding:
            return "GitHub 返回的数据无法解析，请稍后再试。"
        }
    }
}

/// 一次「按通道取最新 Release」的结果（v1.3.1）。
/// usedAtomFallback 为 true 时 release 来自 releases.atom 兜底：
/// 只有 tag/标题/日期，assets 为空，调用方不得拿它当可下载资产。
struct LatestReleaseResult {
    let release: GHRelease?
    let usedAtomFallback: Bool
    /// 限流恢复时间（X-RateLimit-Reset），Atom 兜底时供界面提示。
    let rateLimitResetAt: Date?
    let fromCache: Bool
}

/// GitHub REST API 客户端。零第三方依赖。
final class GitHubAPI {
    static let shared = GitHubAPI()

    private let session: URLSession
    private let decoder: JSONDecoder

    // MARK: - Release 列表缓存（v1.3.1）

    /// 检查结果缓存时长：15 分钟内同一仓库不重复打 API
    /// （内存 + 持久化文件，重启后仍有效）；过期后带 ETag 条件请求，
    /// 304 时只刷新时间戳复用旧数据。手动下拉刷新走 forceRefresh
    /// 跳过 TTL，但仍带 ETag，内容没变时依然是便宜的 304。
    static let releaseCacheTTL: TimeInterval = 15 * 60
    /// 通道过滤要看的 Release 深度：nightly 高频发布的仓库，
    /// 稳定版可能排在十几条之后；30 条是额度/流量与深度的折中，
    /// 超出深度的旧稳定版会被漏掉（手动确认版本页仍拉 100 条，不走缓存）。
    private static let checkPerPage = 30
    private static let maxCacheEntries = 60

    private struct ReleaseCacheEntry: Codable {
        var releases: [GHRelease]
        var etag: String?
        var fetchedAt: Date
        /// 是否 Atom 兜底数据（无资产）；旧缓存文件缺失时按 false。
        var isAtomFallback: Bool?
        var rateLimitResetAt: Date?
    }

    private let cacheLock = NSLock()
    private var releaseCache: [String: ReleaseCacheEntry] = [:]
    private var cacheLoaded = false

    private static var cacheFileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("github-release-cache.json")
    }

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        // 走系统网络路径：不设置 connectionProxyDictionary 等绕过代理的项，
        // 开启 VPN/代理（QX 等全局或分流命中）时 API 请求自动享受节点加速。
        config.allowsCellularAccess = true
        config.multipathServiceType = .handover
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
    }

    // MARK: - 基础请求

    private func makeRequest(url: URL, etag: String? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Getipa/1.5.9 (iOS; +https://github.com/sngxpro3/Getipa)", forHTTPHeaderField: "User-Agent")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let token = KeychainStore.loadToken() {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        return request
    }

    private enum ConditionalResult<T> {
        case value(T, etag: String?)
        case notModified
    }

    private func get<T: Decodable>(_ type: T.Type, url: URL) async throws -> T {
        switch try await getConditional(type, url: url, etag: nil) {
        case .value(let value, _):
            return value
        case .notModified:
            // 没带 ETag 却收到 304，视为异常响应。
            throw GitHubAPIError.http(304)
        }
    }

    private func getConditional<T: Decodable>(
        _ type: T.Type, url: URL, etag: String?
    ) async throws -> ConditionalResult<T> {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: makeRequest(url: url, etag: etag))
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            // 视图重建等引起的取消不是网络故障，统一按取消处理，上层静默。
            throw CancellationError()
        } catch {
            throw GitHubAPIError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw GitHubAPIError.network("响应异常")
        }
        switch http.statusCode {
        case 200:
            do {
                return .value(try decoder.decode(T.self, from: data),
                              etag: http.value(forHTTPHeaderField: "ETag"))
            } catch {
                throw GitHubAPIError.decoding
            }
        case 304:
            return .notModified
        case 404:
            throw GitHubAPIError.notFound
        case 403, 429:
            // 限额识别：剩余为 0、429、Retry-After，或响应体含 rate limit 语义
            // （含 secondary rate limit）。普通 403（如权限不足）不误判为限额。
            let remaining = http.value(forHTTPHeaderField: "x-ratelimit-remaining")
            let bodyText = String(data: data, encoding: .utf8)?.lowercased() ?? ""
            let isRateLimited = remaining == "0" || http.statusCode == 429
                || http.value(forHTTPHeaderField: "retry-after") != nil
                || bodyText.contains("rate limit")
            if isRateLimited {
                var resetAt: Date?
                if let reset = http.value(forHTTPHeaderField: "x-ratelimit-reset"),
                   let seconds = TimeInterval(reset) {
                    resetAt = Date(timeIntervalSince1970: seconds)
                } else if let retryAfter = http.value(forHTTPHeaderField: "retry-after"),
                          let seconds = TimeInterval(retryAfter) {
                    resetAt = Date().addingTimeInterval(seconds)
                }
                throw GitHubAPIError.rateLimited(resetAt: resetAt)
            }
            throw GitHubAPIError.http(http.statusCode)
        default:
            throw GitHubAPIError.http(http.statusCode)
        }
    }

    private func apiURL(path: String, query: [URLQueryItem] = []) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.path = path
        if !query.isEmpty { components.queryItems = query }
        // path/query 均为内部构造，理论上不会失败；兜底返回 api 根地址。
        return components.url ?? URL(string: "https://api.github.com")!
    }

    // MARK: - 仓库与 Release

    func repository(owner: String, repo: String) async throws -> GHRepository {
        try await get(GHRepository.self, url: apiURL(path: "/repos/\(owner)/\(repo)"))
    }

    // MARK: - 缓存读写（NSLock 保护，商店批量验证会并发调用）

    private func cacheKey(owner: String, repo: String) -> String {
        "\(owner)/\(repo)".lowercased()
    }

    private func cachedEntry(owner: String, repo: String) -> ReleaseCacheEntry? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if !cacheLoaded {
            cacheLoaded = true
            if let data = try? Data(contentsOf: Self.cacheFileURL) {
                let cacheDecoder = JSONDecoder()
                cacheDecoder.dateDecodingStrategy = .iso8601
                releaseCache = (try? cacheDecoder.decode(
                    [String: ReleaseCacheEntry].self, from: data)) ?? [:]
            }
        }
        return releaseCache[cacheKey(owner: owner, repo: repo)]
    }

    private func storeCacheEntry(_ entry: ReleaseCacheEntry, owner: String, repo: String) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if !cacheLoaded {
            cacheLoaded = true
            if let data = try? Data(contentsOf: Self.cacheFileURL) {
                let cacheDecoder = JSONDecoder()
                cacheDecoder.dateDecodingStrategy = .iso8601
                releaseCache = (try? cacheDecoder.decode(
                    [String: ReleaseCacheEntry].self, from: data)) ?? [:]
            }
        }
        releaseCache[cacheKey(owner: owner, repo: repo)] = entry
        if releaseCache.count > Self.maxCacheEntries {
            let sorted = releaseCache.sorted { $0.value.fetchedAt > $1.value.fetchedAt }
            releaseCache = Dictionary(uniqueKeysWithValues:
                Array(sorted.prefix(Self.maxCacheEntries)))
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(releaseCache) {
            try? data.write(to: Self.cacheFileURL, options: .atomic)
        }
    }

    /// 按通道过滤后的 Release 列表结果（已按 GitHub 返回顺序，新在前）。
    struct ReleaseListResult {
        let releases: [GHRelease]
        let usedAtomFallback: Bool
        let rateLimitResetAt: Date?
        let fromCache: Bool
    }

    /// 更新检查/商店验证共用的 Release 列表入口（v1.3.1）：
    /// 拉 releases 列表（不再只查 /releases/latest），按通道过滤；
    /// 15 分钟缓存 + ETag 条件请求；API 限流时（allowAtomFallback）
    /// 切 releases.atom 兜底，Atom 也失败时有旧缓存就用旧缓存，
    /// 都没有才把限流错误抛给上层。缓存存未过滤的原始列表，
    /// 切换通道只需重新过滤，不重复打 API。
    func releaseListForCheck(owner: String, repo: String, channel: ReleaseChannel,
                             forceRefresh: Bool = false,
                             allowAtomFallback: Bool = true) async throws -> ReleaseListResult {
        let cached = cachedEntry(owner: owner, repo: repo)
        if let cached, !forceRefresh,
           Date().timeIntervalSince(cached.fetchedAt) < Self.releaseCacheTTL,
           !(cached.isAtomFallback == true && !allowAtomFallback) {
            return ReleaseListResult(
                releases: cached.releases.filter { channel.accepts($0) },
                usedAtomFallback: cached.isAtomFallback == true,
                rateLimitResetAt: cached.rateLimitResetAt,
                fromCache: true)
        }

        let url = apiURL(path: "/repos/\(owner)/\(repo)/releases",
                         query: [URLQueryItem(name: "per_page",
                                              value: "\(Self.checkPerPage)")])
        do {
            switch try await getConditional([GHRelease].self, url: url,
                                            etag: cached?.etag) {
            case .value(let releases, let etag):
                storeCacheEntry(ReleaseCacheEntry(
                    releases: releases, etag: etag, fetchedAt: Date(),
                    isAtomFallback: false, rateLimitResetAt: nil),
                    owner: owner, repo: repo)
                return ReleaseListResult(
                    releases: releases.filter { channel.accepts($0) },
                    usedAtomFallback: false, rateLimitResetAt: nil, fromCache: false)
            case .notModified:
                // 304：内容没变，只刷新时间戳复用缓存。
                guard let cached else { throw GitHubAPIError.http(304) }
                var refreshed = cached
                refreshed.fetchedAt = Date()
                refreshed.isAtomFallback = false
                refreshed.rateLimitResetAt = nil
                storeCacheEntry(refreshed, owner: owner, repo: repo)
                return ReleaseListResult(
                    releases: cached.releases.filter { channel.accepts($0) },
                    usedAtomFallback: false, rateLimitResetAt: nil, fromCache: true)
            }
        } catch GitHubAPIError.notFound {
            // 仓库不存在/无 Release 权限：按无 Release 处理并缓存空结果，
            // 避免每次检查都重复打不存在的仓库（forceRefresh 可绕过）。
            storeCacheEntry(ReleaseCacheEntry(
                releases: [], etag: nil, fetchedAt: Date(),
                isAtomFallback: false, rateLimitResetAt: nil),
                owner: owner, repo: repo)
            return ReleaseListResult(releases: [], usedAtomFallback: false,
                                     rateLimitResetAt: nil, fromCache: false)
        } catch let error as GitHubAPIError {
            guard case .rateLimited(let resetAt) = error else { throw error }
            if Task.isCancelled { throw CancellationError() }
            if allowAtomFallback,
               let atomReleases = try? await fetchAtomReleases(owner: owner, repo: repo) {
                storeCacheEntry(ReleaseCacheEntry(
                    releases: atomReleases, etag: nil, fetchedAt: Date(),
                    isAtomFallback: true, rateLimitResetAt: resetAt),
                    owner: owner, repo: repo)
                return ReleaseListResult(
                    releases: atomReleases.filter { channel.accepts($0) },
                    usedAtomFallback: true, rateLimitResetAt: resetAt, fromCache: false)
            }
            if Task.isCancelled { throw CancellationError() }
            // Atom 兜底不可用/失败：有旧缓存（哪怕过期）先用旧的，
            // 并把限流恢复时间带回去让界面如实提示。
            if let cached, !(cached.isAtomFallback == true && !allowAtomFallback) {
                return ReleaseListResult(
                    releases: cached.releases.filter { channel.accepts($0) },
                    usedAtomFallback: cached.isAtomFallback == true,
                    rateLimitResetAt: resetAt, fromCache: true)
            }
            throw error
        }
    }

    /// 按通道取最新 Release（列表中第一个符合通道的，不要求带 IPA，
    /// 带不带资产由调用方判断）。没有符合通道的 Release 时 release 为 nil。
    func latestRelease(owner: String, repo: String, channel: ReleaseChannel,
                       forceRefresh: Bool = false) async throws -> LatestReleaseResult {
        let result = try await releaseListForCheck(
            owner: owner, repo: repo, channel: channel,
            forceRefresh: forceRefresh, allowAtomFallback: true)
        return LatestReleaseResult(
            release: result.releases.first,
            usedAtomFallback: result.usedAtomFallback,
            rateLimitResetAt: result.rateLimitResetAt,
            fromCache: result.fromCache)
    }

    /// 旧接口兼容：includePrerelease 开 = Beta 通道，关 = 稳定通道。
    /// 商店/搜索/详情等未迁移到通道的调用方继续用这个。
    func latestRelease(owner: String, repo: String, includePrerelease: Bool) async throws -> GHRelease? {
        try await latestRelease(owner: owner, repo: repo,
                                channel: includePrerelease ? .beta : .stable).release
    }

    func releaseList(owner: String, repo: String, perPage: Int = 10) async throws -> [GHRelease] {
        do {
            return try await get(
                [GHRelease].self,
                url: apiURL(path: "/repos/\(owner)/\(repo)/releases",
                            query: [URLQueryItem(name: "per_page", value: "\(perPage)")])
            )
        } catch GitHubAPIError.notFound {
            return []
        }
    }

    /// 没有 Release 时用 tags 兜底比对版本。
    func latestTag(owner: String, repo: String) async throws -> String? {
        do {
            let tags = try await get(
                [GHTag].self,
                url: apiURL(path: "/repos/\(owner)/\(repo)/tags",
                            query: [URLQueryItem(name: "per_page", value: "1")])
            )
            return tags.first?.name
        } catch GitHubAPIError.notFound {
            return nil
        }
    }

    // MARK: - Atom 兜底（限流时）

    /// https://github.com/{owner}/{repo}/releases.atom 不走 API 额度，
    /// 限流时靠它拿最新 tag/标题/日期。没有资产信息，
    /// 构造出的 GHRelease.assets 为空、prerelease 按关键词推断。
    func fetchAtomReleases(owner: String, repo: String) async throws -> [GHRelease] {
        let encodedOwner = owner.addingPercentEncoding(
            withAllowedCharacters: .urlPathAllowed) ?? owner
        let encodedRepo = repo.addingPercentEncoding(
            withAllowedCharacters: .urlPathAllowed) ?? repo
        guard let url = URL(string:
            "https://github.com/\(encodedOwner)/\(encodedRepo)/releases.atom") else {
            throw GitHubAPIError.network("Atom 地址无效")
        }
        var request = URLRequest(url: url)
        request.setValue("application/atom+xml", forHTTPHeaderField: "Accept")
        request.setValue("Getipa/1.5.9 (iOS)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw GitHubAPIError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw GitHubAPIError.http((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        let entries = AtomFeedParser.parse(data: data)
        return entries.compactMap { entry in
            guard let tag = entry.tag, !tag.isEmpty else { return nil }
            return GHRelease(
                id: Self.atomReleaseID(owner: owner, repo: repo, tag: tag),
                tagName: tag,
                name: entry.title,
                body: nil,
                draft: false,
                prerelease: ReleaseChannel.looksPrerelease(tag: tag, title: entry.title),
                publishedAt: entry.updated,
                htmlURL: entry.link
                    ?? "https://github.com/\(encodedOwner)/\(encodedRepo)/releases/tag/\(tag)",
                assets: [])
        }
    }

    /// Atom 条目没有数字 id，用 FNV-1a 哈希生成稳定的负数 id，
    /// 与真实 GitHub Release id（正数）不冲突。
    private static func atomReleaseID(owner: String, repo: String, tag: String) -> Int {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in "\(owner)/\(repo)/\(tag)".lowercased().utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return -Int(hash % 1_000_000_000) - 1
    }

    // MARK: - 搜索

    /// sort: stars（默认，现有调用方不变）/ updated（热门扩池捞最近
    /// 还在发版的低星项目）。非法值回退 stars，避免 GitHub 422。
    func searchRepositories(query: String, perPage: Int = 30, page: Int = 1,
                            sort: String = "stars") async throws -> [GHRepository] {
        let validSort = ["stars", "updated", "forks"].contains(sort) ? sort : "stars"
        let response = try await get(
            GHSearchResponse.self,
            url: apiURL(path: "/search/repositories", query: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "sort", value: validSort),
                URLQueryItem(name: "order", value: "desc"),
                URLQueryItem(name: "per_page", value: "\(perPage)"),
                URLQueryItem(name: "page", value: "\(max(1, page))"),
            ])
        )
        return response.items
    }

    // MARK: - 验证 IPA 并组装商店条目

    /// 查一个仓库符合通道的最新带 IPA Release，带 IPA 资产才返回
    /// StoreItem，否则 nil。商店验证不走 Atom 兜底（无资产数据），
    /// 限流且无缓存时把限流错误抛给界面提示。
    func verifiedStoreItem(repo: GHRepository, channel: ReleaseChannel) async throws -> StoreItem? {
        let result = try await releaseListForCheck(
            owner: repo.ownerLogin, repo: repo.repoName, channel: channel,
            forceRefresh: false, allowAtomFallback: false)
        guard let release = result.releases.first(where: { !$0.ipaAssets.isEmpty }) else {
            return nil
        }
        return StoreItem(repo: repo, release: release)
    }

    /// 旧接口兼容：includePrerelease 开 = Beta 通道，关 = 稳定通道。
    func verifiedStoreItem(repo: GHRepository, includePrerelease: Bool) async throws -> StoreItem? {
        try await verifiedStoreItem(repo: repo,
                                    channel: includePrerelease ? .beta : .stable)
    }

    /// 批量验证（限并发，避免瞬间打爆 API 额度）。单个失败不影响其他；
    /// 但限流错误会向上抛，让界面能给出友好提示。
    func verifiedStoreItems(repos: [GHRepository], includePrerelease: Bool,
                            maxResults: Int) async throws -> [StoreItem] {
        var results: [StoreItem] = []
        let batchSize = 5
        var index = 0
        while index < repos.count && results.count < maxResults {
            let batch = Array(repos[index..<min(index + batchSize, repos.count)])
            index += batchSize
            let batchResults = try await withThrowingTaskGroup(of: StoreItem?.self) { group in
                for repo in batch {
                    group.addTask {
                        do {
                            return try await self.verifiedStoreItem(repo: repo, includePrerelease: includePrerelease)
                        } catch is CancellationError {
                            // 单个子任务被取消只丢弃该仓库，不污染整批结果。
                            return nil
                        } catch let error as GitHubAPIError {
                            if case .rateLimited = error { throw error }
                            return nil
                        } catch {
                            return nil
                        }
                    }
                }
                var collected: [StoreItem] = []
                for try await item in group {
                    if let item { collected.append(item) }
                }
                return collected
            }
            results.append(contentsOf: batchResults)
        }
        // 保持星标降序的观感
        return Array(results.sorted { $0.repo.stargazersCount > $1.repo.stargazersCount }.prefix(maxResults))
    }

    // MARK: - 推荐列表（raw 文件，不占 API 额度）

    func fetchRecommendations() async throws -> [Recommendation] {
        // 展示加速：镜像优先、失败回退直连（v1.3.5）。
        let data = try await DisplayMirror.data(
            from: "https://raw.githubusercontent.com/sngxpro3/Getipa/main/recommendations.json",
            timeout: 15, cacheBust: true)
        return try RecommendationsParser.parse(data: data)
    }
}

// MARK: - Atom 解析

/// releases.atom 解析（XMLParser）：每条 entry 取标题、更新时间、
/// 链接与 tag。tag 优先从 entry id 末段取
/// （tag:github.com,2008:Repository/<id>/<tag>），
/// 其次从链接 /releases/tag/<tag> 取。
enum AtomFeedParser {
    struct Entry {
        var title: String?
        var updated: Date?
        var link: String?
        var tag: String?
    }

    static func parse(data: Data) -> [Entry] {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        _ = parser.parse()
        return delegate.entries
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        private(set) var entries: [Entry] = []
        private var current: Entry?
        private var currentElement = ""
        private var currentText = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String] = [:]) {
            let name = elementName.lowercased()
            if name == "entry" {
                current = Entry()
            } else if current != nil {
                currentElement = name
                currentText = ""
                if name == "link",
                   let href = attributeDict["href"],
                   attributeDict["rel"] == nil || attributeDict["rel"] == "alternate" {
                    current?.link = href
                }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if current != nil { currentText += string }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?) {
            let name = elementName.lowercased()
            guard current != nil else { return }
            let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "entry":
                if var entry = current {
                    entry.tag = Self.tag(fromID: entry.tag, link: entry.link)
                    entries.append(entry)
                }
                current = nil
            case "title":
                if current?.title == nil, !text.isEmpty { current?.title = text }
            case "updated", "published":
                if current?.updated == nil { current?.updated = Self.parseDate(text) }
            case "id":
                // 先暂存原始 id，entry 结束时再提取 tag。
                if current?.tag == nil, !text.isEmpty { current?.tag = text }
            default:
                break
            }
            if name == currentElement {
                currentElement = ""
                currentText = ""
            }
        }

        private static func tag(fromID id: String?, link: String?) -> String? {
            // 优先链接：/releases/tag/<tag> 后整段都是 tag
            // （tag 本身可含斜杠，如 release/v1.0）。
            if let link, let range = link.range(of: "/releases/tag/") {
                var raw = String(link[range.upperBound...])
                if let queryStart = raw.firstIndex(of: "?") {
                    raw = String(raw[..<queryStart])
                }
                while raw.hasSuffix("/") { raw.removeLast() }
                let decoded = raw.removingPercentEncoding ?? raw
                if !decoded.isEmpty { return decoded }
            }
            // 兜底 entry id：tag:github.com,2008:Repository/<id>/<tag>，
            // 末段为 tag；纯数字说明格式变了，不认。
            if let id, let last = id.split(separator: "/").last, !last.isEmpty {
                let decoded = String(last).removingPercentEncoding ?? String(last)
                if Int(decoded) == nil { return decoded }
            }
            return nil
        }

        private static func parseDate(_ text: String) -> Date? {
            let formatter = ISO8601DateFormatter()
            if let date = formatter.date(from: text) { return date }
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter.date(from: text)
        }
    }
}
