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

/// GitHub REST API 客户端。零第三方依赖。
final class GitHubAPI {
    static let shared = GitHubAPI()

    private let session: URLSession
    private let decoder: JSONDecoder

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

    private func makeRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Getipa/1.1.0 (iOS; +https://github.com/sngxpro3/Getipa)", forHTTPHeaderField: "User-Agent")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let token = KeychainStore.loadToken() {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func get<T: Decodable>(_ type: T.Type, url: URL) async throws -> T {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: makeRequest(url: url))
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
                return try decoder.decode(T.self, from: data)
            } catch {
                throw GitHubAPIError.decoding
            }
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

    /// 最新 Release。includePrerelease=false 时用 /releases/latest（GitHub 自动排除预发布与草稿）；
    /// =true 时取 Release 列表中第一个非草稿。没有 Release 返回 nil。
    func latestRelease(owner: String, repo: String, includePrerelease: Bool) async throws -> GHRelease? {
        if includePrerelease {
            let releases = try await releaseList(owner: owner, repo: repo, perPage: 10)
            return releases.first { !$0.draft }
        }
        do {
            return try await get(GHRelease.self, url: apiURL(path: "/repos/\(owner)/\(repo)/releases/latest"))
        } catch GitHubAPIError.notFound {
            return nil
        }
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

    // MARK: - 搜索

    func searchRepositories(query: String, perPage: Int = 30, page: Int = 1) async throws -> [GHRepository] {
        let response = try await get(
            GHSearchResponse.self,
            url: apiURL(path: "/search/repositories", query: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "sort", value: "stars"),
                URLQueryItem(name: "order", value: "desc"),
                URLQueryItem(name: "per_page", value: "\(perPage)"),
                URLQueryItem(name: "page", value: "\(max(1, page))"),
            ])
        )
        return response.items
    }

    // MARK: - 验证 IPA 并组装商店条目

    /// 查一个仓库的最新 Release，带 IPA 资产才返回 StoreItem，否则 nil。
    func verifiedStoreItem(repo: GHRepository, includePrerelease: Bool) async throws -> StoreItem? {
        guard let release = try await latestRelease(owner: repo.ownerLogin, repo: repo.repoName,
                                                    includePrerelease: includePrerelease),
              !release.ipaAssets.isEmpty else {
            return nil
        }
        return StoreItem(repo: repo, release: release)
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
        let url = URL(string: "https://raw.githubusercontent.com/sngxpro3/Getipa/main/recommendations.json")!
        var request = URLRequest(url: url)
        request.setValue("Getipa/1.1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw GitHubAPIError.http((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        return try RecommendationsParser.parse(data: data)
    }
}
