import Foundation

// MARK: - GitHub API 模型

struct GHOwner: Codable, Hashable {
    let login: String
    let avatarURL: String?

    enum CodingKeys: String, CodingKey {
        case login
        case avatarURL = "avatar_url"
    }
}

struct GHRepository: Codable, Hashable, Identifiable {
    let id: Int
    let name: String
    let fullName: String
    let owner: GHOwner
    let description: String?
    let stargazersCount: Int
    let language: String?
    let htmlURL: String
    let updatedAt: Date?
    let topics: [String]?

    enum CodingKeys: String, CodingKey {
        case id, name, owner, description, language, topics
        case fullName = "full_name"
        case stargazersCount = "stargazers_count"
        case htmlURL = "html_url"
        case updatedAt = "updated_at"
    }

    var ownerLogin: String { owner.login }
    var repoName: String { name }
}

struct GHAsset: Codable, Hashable, Identifiable {
    let id: Int
    let name: String
    let size: Int64
    let browserDownloadURL: String
    let digest: String?
    let downloadCount: Int?
    let updatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, name, size, digest
        case browserDownloadURL = "browser_download_url"
        case downloadCount = "download_count"
        case updatedAt = "updated_at"
    }

    /// GitHub 资产 digest 形如 "sha256:abcd…"，这里取出 64 位 hex 部分。
    var sha256Hex: String? { DigestParser.sha256Hex(from: digest) }
    var isIPA: Bool { AssetFilter.isIPAAsset(name: name) }
}

struct GHRelease: Codable, Hashable, Identifiable {
    let id: Int
    let tagName: String
    let name: String?
    let body: String?
    let draft: Bool
    let prerelease: Bool
    let publishedAt: Date?
    let htmlURL: String
    let assets: [GHAsset]

    enum CodingKeys: String, CodingKey {
        case id, name, body, draft, prerelease, assets
        case tagName = "tag_name"
        case publishedAt = "published_at"
        case htmlURL = "html_url"
    }

    var ipaAssets: [GHAsset] { assets.filter { $0.isIPA } }
    var displayName: String {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        return tagName
    }
}

// MARK: - 发布通道（v1.3.1）

/// 每个监控项目独立的发布通道，决定更新检查认哪些 Release：
/// - stable：只认正式版，排除 prerelease 及 tag/标题含
///   alpha/beta/rc/nightly 的版本；
/// - beta：含 alpha/beta/rc 预发布，排除 nightly；
/// - nightly：全含（含每夜构建）。
/// 三个通道都排除 tag/标题含「do not use」的版本（作者明确弃用的包，
/// 常见于占位/误发 Release）和草稿。
enum ReleaseChannel: String, Codable, CaseIterable, Identifiable, Hashable {
    case stable
    case beta
    case nightly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .stable: return "稳定版"
        case .beta: return "Beta 测试版"
        case .nightly: return "Nightly 每夜版"
        }
    }

    var shortName: String {
        switch self {
        case .stable: return "稳定"
        case .beta: return "Beta"
        case .nightly: return "Nightly"
        }
    }

    var systemImage: String {
        switch self {
        case .stable: return "checkmark.seal"
        case .beta: return "flask"
        case .nightly: return "moon.stars"
        }
    }

    /// 该通道是否接受这个 Release（草稿一律不接受）。
    func accepts(_ release: GHRelease) -> Bool {
        accepts(tag: release.tagName, title: release.name,
                prerelease: release.prerelease, draft: release.draft)
    }

    /// Atom 兜底没有 prerelease 标记，只能按 tag/标题关键词过滤，
    /// prerelease 传 nil 表示未知：stable 通道此时只靠关键词排除，
    /// 无关键词的预发布可能漏过（限流期间的已知取舍，恢复后 API 复核）。
    func accepts(tag: String, title: String?, prerelease: Bool?, draft: Bool) -> Bool {
        if draft { return false }
        let text = "\(tag) \(title ?? "")".lowercased()
        if Self.containsDoNotUse(text) { return false }
        let isNightly = Self.containsKeyword("nightly", in: text)
        switch self {
        case .nightly:
            return true
        case .beta:
            return !isNightly
        case .stable:
            if prerelease == true { return false }
            if isNightly { return false }
            return !Self.containsKeyword("alpha", in: text)
                && !Self.containsKeyword("beta", in: text)
                && !Self.containsKeyword("rc", in: text)
                && !Self.containsReleaseCandidate(text)
        }
    }

    /// 是否带预发布关键词（Atom 兜底推断 prerelease 标记用）。
    static func looksPrerelease(tag: String, title: String?) -> Bool {
        let text = "\(tag) \(title ?? "")".lowercased()
        return containsKeyword("alpha", in: text)
            || containsKeyword("beta", in: text)
            || containsKeyword("rc", in: text)
            || containsKeyword("nightly", in: text)
            || containsReleaseCandidate(text)
    }

    /// 关键词边界匹配：前后不能是英文字母，允许数字/符号/中文相邻，
    /// 这样 v1.0rc1、beta版 能命中，source、betamax 不误命中。
    private static func containsKeyword(_ keyword: String, in text: String) -> Bool {
        let pattern = "(?<![a-z])\(keyword)(?![a-z])"
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return text.contains(keyword)
        }
        return regex.firstMatch(
            in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func containsDoNotUse(_ text: String) -> Bool {
        // do not use / do-not-use / do_not_use / donotuse 都算。
        guard let regex = try? NSRegularExpression(
            pattern: "do[\\s\\-_]*not[\\s\\-_]*use") else {
            return text.contains("do not use")
        }
        return regex.firstMatch(
            in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func containsReleaseCandidate(_ text: String) -> Bool {
        guard let regex = try? NSRegularExpression(
            pattern: "release[\\s\\-_]+candidate") else { return false }
        return regex.firstMatch(
            in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}

struct GHSearchResponse: Codable {
    let totalCount: Int
    let items: [GHRepository]

    enum CodingKeys: String, CodingKey {
        case items
        case totalCount = "total_count"
    }
}

struct GHTag: Codable, Hashable {
    let name: String
}

// MARK: - 商店条目

/// 一个已验证「最新 Release 带 IPA 资产」的商店条目。
struct StoreItem: Codable, Hashable, Identifiable {
    let repo: GHRepository
    let release: GHRelease
    /// 仅推荐链路有值：少年歌行pro 的推荐语。
    /// 可选字段全部显式给 nil 默认值：成员初始化器因此可省略这些参数，
    /// GitHubAPI/DetailView/SourceViews 等旧调用点 StoreItem(repo:release:)
    /// 不受 v1.3.2 新增字段影响。
    var recommendationNote: String? = nil
    var recommendationCategory: String? = nil
    /// 应用 bundleId（v1.3.2 新增）：AltGallery / 自定义软件源条目有值，
    /// GitHub 搜索验证条目无从得知为 nil。热门池靠它跨来源去重
    /// （同一应用不同仓库/不同源只留一条，GitHub 条目优先）。
    var bundleIdentifier: String? = nil
    /// 自定义软件源来源（v1.3.2 新增，全部可选）：热门池自动纳入
    /// 用户已启用源的应用时填写，GitHub / AltGallery / 推荐条目为 nil。
    /// originSourceURL 是源条目的可识别标记：热门加载/刷新时按已启用源
    /// 重算源条目集合，加源扩池、删源/停用同步移除、源刷新同步更新，
    /// 都靠它把源条目与 GitHub 条目区分开。originAppKey 为源内稳定键
    /// （SourceApp.key），详情页据此回查 SourceStore 的最新数据。
    var originSourceName: String? = nil
    var originSourceURL: String? = nil
    var originAppKey: String? = nil
    /// 是否合成条目（v1.3.2 新增）：源应用下载链接不是 GitHub Release
    /// 直链时，repo 是合成的展示模型（owner 固定 "source"、name 为
    /// 应用名、fullName 为 bundleId 等展示串），不存在真实仓库。
    /// true 时详情必须走 SourceAppDetailView（源版本列表/下载/收藏
    /// 监控都按源走），不能走 GitHub 详情页（历史版本/收藏会打假仓库）；
    /// false/nil 表示 repo 是真实 GitHub 仓库（源条目解析出真实
    /// owner/repo 时也为 false，详情走 GitHub 页）。
    var originIsSynthetic: Bool? = nil

    /// 合成源条目的 id 用 SourceTrackedID 的稳定哈希（与软件源监控
    /// 条目同一身份规则），因为其 repo.fullName 只是展示串、可能重名；
    /// 其余条目（GitHub / AltGallery / GitHub 型源条目）仍用仓库全名，
    /// 保证同一仓库跨来源同 id、天然去重且 GitHub 条目可顶替源条目。
    var id: String {
        if originIsSynthetic == true,
           let originSourceURL, let originAppKey {
            return SourceTrackedID.itemID(sourceURL: originSourceURL,
                                          appKey: originAppKey)
        }
        return repo.fullName.lowercased()
    }
    var ipaAssets: [GHAsset] { release.ipaAssets }
    var primaryAsset: GHAsset? { ipaAssets.first }
    var isRecommended: Bool { recommendationNote != nil }
    /// 是否来自用户已启用的自定义软件源（热门卡片标注来源源名用）。
    var isFromCustomSource: Bool { originSourceURL != nil }
    /// 是否合成源条目：详情走源应用页而非 GitHub 仓库页。
    var needsSourceDetail: Bool { originIsSynthetic == true }
}

extension StoreItem {
    enum CodingKeys: String, CodingKey {
        case repo, release, recommendationNote, recommendationCategory
        case bundleIdentifier, originSourceName, originSourceURL
        case originAppKey, originIsSynthetic
    }

    /// 兼容旧版热门池缓存 / 搜索历史 / 备份：v1.3.2 新字段缺失时
    /// 全部为 nil（旧条目按 GitHub 条目处理），不让整表解码失败。
    /// 编码走合成实现 + 上面的 CodingKeys，新字段会一并写出。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        repo = try c.decode(GHRepository.self, forKey: .repo)
        release = try c.decode(GHRelease.self, forKey: .release)
        recommendationNote = try c.decodeIfPresent(String.self, forKey: .recommendationNote)
        recommendationCategory = try c.decodeIfPresent(String.self, forKey: .recommendationCategory)
        bundleIdentifier = try c.decodeIfPresent(String.self, forKey: .bundleIdentifier)
        originSourceName = try c.decodeIfPresent(String.self, forKey: .originSourceName)
        originSourceURL = try c.decodeIfPresent(String.self, forKey: .originSourceURL)
        originAppKey = try c.decodeIfPresent(String.self, forKey: .originAppKey)
        originIsSynthetic = try c.decodeIfPresent(Bool.self, forKey: .originIsSynthetic)
    }
}

// MARK: - 推荐列表

struct Recommendation: Codable, Hashable, Identifiable {
    let owner: String
    let repo: String
    let note: String
    let category: String?
    let order: Int?

    var id: String { "\(owner)/\(repo)".lowercased() }
    var fullName: String { "\(owner)/\(repo)" }
}

struct RecommendationsFile: Codable {
    let version: Int?
    let items: [Recommendation]
}

enum RecommendationsParser {
    /// 支持两种格式：{"version":1,"items":[...]} 或直接是数组 [...]。
    /// 结果按 order 升序（无 order 的排后面，保持原有相对顺序）。
    static func parse(data: Data) throws -> [Recommendation] {
        let decoder = JSONDecoder()
        let items: [Recommendation]
        if let file = try? decoder.decode(RecommendationsFile.self, from: data) {
            items = file.items
        } else {
            items = try decoder.decode([Recommendation].self, from: data)
        }
        return items.enumerated().sorted { lhs, rhs in
            let lo = lhs.element.order ?? Int.max
            let ro = rhs.element.order ?? Int.max
            if lo != ro { return lo < ro }
            return lhs.offset < rhs.offset
        }.map { $0.element }
    }
}

// MARK: - 本地记录

struct DownloadedItem: Codable, Hashable, Identifiable {
    /// 外部导入标记（v1.5.4 分享/文档导入）；旧数据无此字段解码为 nil。
    static let externalImportOrigin = "externalImport"
    var id: String {
        // 外部导入无 owner/tag：以文件哈希作唯一 ID，同名不同文件不互相覆盖，
        // 同哈希在导入时已提示已存在跳过。
        if originKind == Self.externalImportOrigin, let sha256, !sha256.isEmpty {
            return "external/\(sha256.prefix(16))"
        }
        return "\(owner)/\(repo)/\(tag)/\(assetName)".lowercased()
    }
    var isExternalImport: Bool { originKind == Self.externalImportOrigin }
    let owner: String
    let repo: String
    let repoFullName: String
    let tag: String
    let assetName: String
    let fileName: String
    let size: Int64
    let sha256: String?
    /// 校验结果：true 通过，false 不符（警告），nil 无 digest 可比对。
    let checksumOK: Bool?
    let downloadURL: String
    let downloadedAt: Date
    let avatarURL: String?
    /// 来源标记（v1.5.4 新增，可选）：externalImport=分享/文档外部导入，
    /// 其余（含旧数据 nil）为正常下载。合成 Codable 对可选字段缺失解码 nil，
    /// 降级回旧版时未知字段被忽略，数据兼容双向安全。
    var originKind: String? = nil
}

/// 被监控更新的项目（已下载或收藏/关注）。
struct TrackedItem: Codable, Hashable, Identifiable {
    var id: String { "\(owner)/\(repo)".lowercased() }
    let owner: String
    let repo: String
    var repoFullName: String
    var avatarURL: String?
    var isFavorite: Bool
    /// 本地已知的版本（下载过或收藏时的 tag）。
    var knownTag: String
    var knownAssetName: String?
    var knownDigest: String?
    /// 最近一次检查发现的最新版本信息。
    var latestTag: String?
    var latestAssetName: String?
    var latestAssetURL: String?
    var latestAssetSize: Int64?
    var latestDigest: String?
    var latestPublishedAt: Date?
    /// latestAsset* 是否已过期（v1.3.1）：限流时 Atom 兜底只拿到新 tag、
    /// 拿不到资产直链，旧资产信息保留展示但标记过期，界面禁用一键转入，
    /// 避免拿旧包冒充新版；API 恢复后下一次检查自动清除。
    /// 旧持久化数据没有此字段，解码时默认 false。
    var latestAssetIsStale: Bool = false
    var lastCheckedAt: Date?
    /// 暂停监控：留在列表里但不检查更新、不发通知，可一键恢复。
    /// 旧持久化数据没有此字段，解码时默认 false（见下方自定义 init）。
    var isPaused: Bool = false
    /// 是否监控更新：与收藏解耦。取消监控后若已收藏，条目保留在收藏段
    /// （灰显「未监控」），但不进更新段、不检查、不通知、不计角标，
    /// 可一键恢复；未收藏时取消监控直接移除条目。
    /// 旧持久化数据没有此字段，解码时默认 true（见下方自定义 init）。
    var isMonitoring: Bool = true
    /// 发布通道（v1.3.1）：stable/beta/nightly，决定更新检查认哪些 Release。
    /// 旧持久化数据/旧备份没有此字段，解码时默认 stable；
    /// 全局 includePrerelease 旧设置开启的用户，存量条目在 LibraryStore
    /// 首次启动时一次性迁移为 beta，新建条目按 AppSettings.defaultChannel。
    /// 软件源条目不走 GitHub 通道，此字段恒为 stable、无实际作用。
    var channel: ReleaseChannel = .stable
    /// 软件源条目字段（v1.1.0 新增，全部可选，旧 tracked.json 缺失时为 nil）：
    /// sourceKind 为 SourceKind 原始值（json/web/direct），sourceURL 为源地址，
    /// sourceAppKey 为源内稳定键，sourceDownloadURL 为已知版本下载链接，
    /// known/latestFingerprint 为文件指纹（无版本号时靠它判断更新）。
    var sourceKind: String? = nil
    var sourceURL: String? = nil
    var sourceAppKey: String? = nil
    var bundleIdentifier: String? = nil
    var sourceDownloadURL: String? = nil
    var knownFingerprint: String? = nil
    var latestFingerprint: String? = nil

    /// 是否软件源条目（与 GitHub 条目区分：不走 GitHub API、不进仓库详情）。
    var isSourceItem: Bool { sourceURL != nil }

    /// Getipa 自身仓库 ID（默认监控，不可暂停/取消）。
    static let selfID = "sngxpro3/getipa"
    var isSelf: Bool { id == Self.selfID }

    /// 是否正在实际检查更新（监控中且未暂停）。
    var isActivelyMonitored: Bool { isMonitoring && !isPaused }

    /// 无版本号的源条目 latestTag 占位文案（靠指纹判定，见 hasUpdate）。
    static let sourceFileUpdatedTag = "文件已更新"

    var hasUpdate: Bool {
        if isSourceItem {
            // 指纹判定：已知与最新指纹都非空且不同 → 文件已更新。
            if let knownFingerprint, !knownFingerprint.isEmpty,
               let latestFingerprint, !latestFingerprint.isEmpty,
               knownFingerprint != latestFingerprint {
                return true
            }
            // 版本判定：两边都有真实版本号时按 TagCompare；
            // 占位文案与空版本号不参与，避免无版本条目误报。
            guard let latestTag, !latestTag.isEmpty,
                  latestTag != Self.sourceFileUpdatedTag,
                  !knownTag.isEmpty else { return false }
            return TagCompare.isUpdate(latest: latestTag, known: knownTag)
        }
        guard let latestTag else { return false }
        return TagCompare.isUpdate(latest: latestTag, known: knownTag)
    }
}

extension TrackedItem {
    enum CodingKeys: String, CodingKey {
        case owner, repo, repoFullName, avatarURL, isFavorite, knownTag
        case knownAssetName, knownDigest, latestTag, latestAssetName
        case latestAssetURL, latestAssetSize, latestDigest, latestPublishedAt
        case latestAssetIsStale, lastCheckedAt, isPaused, isMonitoring, channel
        case sourceKind, sourceURL, sourceAppKey, bundleIdentifier
        case sourceDownloadURL, knownFingerprint, latestFingerprint
    }

    /// 兼容旧版 tracked.json：isPaused 缺失时默认 false，
    /// isMonitoring 缺失时默认 true（旧条目都在监控中），其余字段照常。
    /// 编码走合成实现 + 上面的 CodingKeys，新字段会一并写出。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        owner = try c.decode(String.self, forKey: .owner)
        repo = try c.decode(String.self, forKey: .repo)
        repoFullName = try c.decode(String.self, forKey: .repoFullName)
        avatarURL = try c.decodeIfPresent(String.self, forKey: .avatarURL)
        isFavorite = try c.decode(Bool.self, forKey: .isFavorite)
        knownTag = try c.decode(String.self, forKey: .knownTag)
        knownAssetName = try c.decodeIfPresent(String.self, forKey: .knownAssetName)
        knownDigest = try c.decodeIfPresent(String.self, forKey: .knownDigest)
        latestTag = try c.decodeIfPresent(String.self, forKey: .latestTag)
        latestAssetName = try c.decodeIfPresent(String.self, forKey: .latestAssetName)
        latestAssetURL = try c.decodeIfPresent(String.self, forKey: .latestAssetURL)
        latestAssetSize = try c.decodeIfPresent(Int64.self, forKey: .latestAssetSize)
        latestDigest = try c.decodeIfPresent(String.self, forKey: .latestDigest)
        latestPublishedAt = try c.decodeIfPresent(Date.self, forKey: .latestPublishedAt)
        latestAssetIsStale = try c.decodeIfPresent(Bool.self, forKey: .latestAssetIsStale) ?? false
        lastCheckedAt = try c.decodeIfPresent(Date.self, forKey: .lastCheckedAt)
        isPaused = try c.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
        isMonitoring = try c.decodeIfPresent(Bool.self, forKey: .isMonitoring) ?? true
        // v1.3.1 发布通道：旧数据缺失/未知值时默认 stable，不让整表解码失败。
        let decodedChannel = try? c.decodeIfPresent(ReleaseChannel.self, forKey: .channel)
        channel = decodedChannel.flatMap { $0 } ?? .stable
        // v1.1.0 软件源字段：旧数据缺失时全部为 nil（GitHub 条目）。
        sourceKind = try c.decodeIfPresent(String.self, forKey: .sourceKind)
        sourceURL = try c.decodeIfPresent(String.self, forKey: .sourceURL)
        sourceAppKey = try c.decodeIfPresent(String.self, forKey: .sourceAppKey)
        bundleIdentifier = try c.decodeIfPresent(String.self, forKey: .bundleIdentifier)
        sourceDownloadURL = try c.decodeIfPresent(String.self, forKey: .sourceDownloadURL)
        knownFingerprint = try c.decodeIfPresent(String.self, forKey: .knownFingerprint)
        latestFingerprint = try c.decodeIfPresent(String.self, forKey: .latestFingerprint)
    }
}

/// 软件源监控条目的稳定身份：owner 固定 "source"，
/// repo 为 sourceURL + appKey 的 FNV-1a 64 位哈希 hex 前 16 位，
/// 同一源同一应用永远生成同一 slug（与 TrackedItem.id 拼接规则一致）。
enum SourceTrackedID {
    static let owner = "source"

    static func repoSlug(sourceURL: String, appKey: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in (sourceURL + "\u{1}" + appKey).utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }

    static func itemID(sourceURL: String, appKey: String) -> String {
        "\(owner)/\(repoSlug(sourceURL: sourceURL, appKey: appKey))"
    }
}

// MARK: - 纯逻辑：资产筛选

enum AssetFilter {
    /// 只认 .ipa / .tipa 结尾（大小写不敏感）。
    static func isIPAAsset(name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".ipa") || lower.hasSuffix(".tipa")
    }

    static func ipaAssets(from assets: [GHAsset]) -> [GHAsset] {
        assets.filter { isIPAAsset(name: $0.name) }
    }
}

// MARK: - 纯逻辑：digest 解析

enum DigestParser {
    /// 从 "sha256:<64位hex>" 中取出 hex；格式不对返回 nil。
    static func sha256Hex(from digest: String?) -> String? {
        guard let digest else { return nil }
        let trimmed = digest.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hex: String
        if trimmed.hasPrefix("sha256:") {
            hex = String(trimmed.dropFirst("sha256:".count))
        } else {
            hex = trimmed
        }
        guard hex.count == 64, hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        return hex
    }
}

// MARK: - 纯逻辑：仓库引用解析

struct RepoRef: Hashable {
    let owner: String
    let repo: String
    var fullName: String { "\(owner)/\(repo)" }
}

enum RepoRefParser {
    /// 支持：owner/repo、https://github.com/owner/repo、
    /// https://github.com/owner/repo/releases/...、git@github.com:owner/repo.git
    static func parse(_ input: String) -> RepoRef? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if text.hasPrefix("git@github.com:") {
            text = String(text.dropFirst("git@github.com:".count))
        } else if let range = text.range(of: "github.com/") {
            text = String(text[range.upperBound...])
        }
        if text.hasSuffix(".git") {
            text = String(text.dropLast(4))
        }
        let parts = text.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        let owner = parts[0]
        var repo = parts[1]
        if repo.hasSuffix(".git") { repo = String(repo.dropLast(4)) }
        let valid = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_." ))
        guard !owner.isEmpty, !repo.isEmpty,
              owner.unicodeScalars.allSatisfy({ valid.contains($0) }),
              repo.unicodeScalars.allSatisfy({ valid.contains($0) }) else {
            return nil
        }
        return RepoRef(owner: owner, repo: repo)
    }
}

// MARK: - 纯逻辑：tag / 版本比较

enum TagCompare {
    /// 把 tag 拆成数字段： "v1.2.0-beta.3" -> [1, 2, 0, 3]
    static func numericParts(_ tag: String) -> [Int] {
        var text = tag.trimmingCharacters(in: .whitespaces).lowercased()
        if text.hasPrefix("v") { text = String(text.dropFirst()) }
        return text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    }

    /// latest 是否比 known 新。
    /// 两边都能拆出数字段时按数字逐段比较；
    /// 拆不出时只要字符串不同就视为有更新（宁可多提醒，不漏报）。
    static func isUpdate(latest: String, known: String) -> Bool {
        let l = latest.trimmingCharacters(in: .whitespaces)
        let k = known.trimmingCharacters(in: .whitespaces)
        if l == k { return false }
        let lp = numericParts(l)
        let kp = numericParts(k)
        if lp.isEmpty || kp.isEmpty { return true }
        let count = max(lp.count, kp.count)
        for i in 0..<count {
            let lv = i < lp.count ? lp[i] : 0
            let kv = i < kp.count ? kp[i] : 0
            if lv != kv { return lv > kv }
        }
        // 数字段全等但字符串不同（如 v1.0.0-beta -> v1.0.0）：视为更新。
        return true
    }
}

// MARK: - 纯逻辑：LCSign URL 构造

enum LCSignURLBuilder {
    /// 构造 loadcontroller://import?url=...&name=...&sha256=...
    /// 参数值做严格 percent-encode（仅保留 RFC 3986 unreserved 字符）。
    static func importURL(downloadURL: String, fileName: String, sha256Hex: String?) -> URL? {
        guard downloadURL.hasPrefix("http://") || downloadURL.hasPrefix("https://") else {
            return nil
        }
        var query = "url=\(percentEncode(downloadURL))"
        query += "&name=\(percentEncode(fileName))"
        if let sha256Hex, DigestParser.sha256Hex(from: sha256Hex) != nil {
            query += "&sha256=\(sha256Hex.lowercased())"
        }
        return URL(string: "loadcontroller://import?\(query)")
    }

    static func percentEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

// MARK: - 纯逻辑：下载镜像

enum MirrorApplier {
    /// 镜像格式：前缀 + 原始完整 URL，例如
    /// https://gh-proxy.example.com/https://github.com/owner/repo/releases/download/...
    static func apply(prefix: String, enabled: Bool, to urlString: String) -> String {
        guard enabled else { return urlString }
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return urlString }
        if urlString.hasPrefix(trimmed) { return urlString }
        return trimmed + urlString
    }
}

// MARK: - 纯逻辑：热门精选粗分类推断

/// 热门精选筛选用的粗分类。GitHub 项目没有统一类目，只能按
/// topics / 仓库名 / 描述关键词推断；推断不出或多类打平归「其他」，宁缺毋滥。
enum HotCategory: String, CaseIterable, Identifiable {
    case all = "全部"
    case tool = "工具"
    case media = "影音"
    case game = "游戏"
    case system = "系统"
    case other = "其他"

    var id: String { rawValue }
}

enum HotCategoryClassifier {
    private static let keywords: [HotCategory: [String]] = [
        .game: ["game", "games", "gaming", "emulator", "retro", "gamepad",
                "nintendo", "playstation", "psp", "游戏", "模拟器", "手柄"],
        .media: ["video", "music", "audio", "player", "streaming", "media",
                 "photo", "camera", "reader", "ebook", "manga", "anime",
                 "影音", "视频", "音乐", "播放器", "直播", "相册", "漫画", "小说", "阅读"],
        .system: ["jailbreak", "tweak", "system", "rootless", "wallpaper",
                  "location", "越狱", "系统", "插件", "壁纸", "美化", "状态栏", "虚拟定位"],
        .tool: ["tool", "tools", "utility", "utilities", "download", "downloader",
                "converter", "editor", "dialer", "keyboard", "browser", "manager",
                "工具", "下载", "转换", "编辑", "拨号", "键盘", "浏览器", "文件管理"],
    ]

    /// topics 命中权重 2，仓库名/描述命中权重 1；最高分不唯一或为 0 时归「其他」。
    /// 语言只对强信号（GDScript 游戏脚本）计分，其余语言不作为分类依据。
    static func classify(topics: [String]?, language: String?,
                         name: String, description: String?) -> HotCategory {
        var scores: [HotCategory: Int] = [:]
        let topicText = (topics ?? []).joined(separator: " ")
        for (category, words) in keywords {
            var score = 0
            for word in words {
                if matches(word, in: topicText) { score += 2 }
                if matches(word, in: name) { score += 1 }
                if let description, matches(word, in: description) { score += 1 }
            }
            if score > 0 { scores[category] = score }
        }
        if language?.lowercased() == "gdscript" {
            scores[.game, default: 0] += 2
        }
        guard let best = scores.values.max(), best > 0 else { return .other }
        let winners = scores.filter { $0.value == best }.map { $0.key }
        return winners.count == 1 ? winners[0] : .other
    }

    static func classify(item: StoreItem) -> HotCategory {
        classify(topics: item.repo.topics, language: item.repo.language,
                 name: item.repo.name, description: item.repo.description)
    }

    /// 英文关键词按词元匹配（避免 "nes" 命中 "business" 这类误判，
    /// 允许词元以关键词开头如 emulators）；中文关键词按子串匹配。
    private static func matches(_ keyword: String, in text: String) -> Bool {
        let lowerText = text.lowercased()
        let lowerKeyword = keyword.lowercased()
        if lowerKeyword.unicodeScalars.contains(where: { $0.value > 127 }) {
            return lowerText.contains(lowerKeyword)
        }
        let tokens = lowerText.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return tokens.contains { $0 == lowerKeyword || $0.hasPrefix(lowerKeyword) }
    }
}

// MARK: - 纯逻辑：自更新弹窗策略

/// 打开 App 时是否弹自更新提醒：
/// - 最新 tag 不比当前版本新：不弹；
/// - 该版本被「跳过」：永不弹（下个版本 tag 不同，自然恢复提醒）；
/// - 该版本今天已点「稍后」：今天不弹，明天恢复。
enum SelfUpdatePromptPolicy {
    static func shouldPrompt(latestTag: String?, currentTag: String,
                             skippedTag: String?,
                             snoozedTag: String?, snoozedDay: String?,
                             today: String) -> Bool {
        guard let latestTag,
              TagCompare.isUpdate(latest: latestTag, known: currentTag) else {
            return false
        }
        if skippedTag == latestTag { return false }
        if snoozedTag == latestTag && snoozedDay == today { return false }
        return true
    }

    /// 本地日期串 yyyy-MM-dd，用作「稍后」的天粒度标记。
    static func dayString(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

// MARK: - 格式化

enum Format {
    static func fileSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    /// 下载速度，如 "1.2 MB/s"；速度为 0 时返回空串（界面不显示）。
    static func speed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "" }
        if bytesPerSecond >= 1024 * 1024 {
            return String(format: "%.1f MB/s", bytesPerSecond / (1024 * 1024))
        }
        return String(format: "%.0f KB/s", bytesPerSecond / 1024)
    }

    static func stars(_ count: Int) -> String {
        if count >= 10_000 {
            return String(format: "%.1f万", Double(count) / 10_000)
        }
        if count >= 1_000 {
            return String(format: "%.1fk", Double(count) / 1_000)
        }
        return "\(count)"
    }

    /// 相对更新日期（v1.3.0）：今天 / 昨天 / N 天前（30 天内），
    /// 更早显示 yyyy-MM-dd；无日期返回 nil，界面不显示。
    static func relativeDate(_ date: Date?, now: Date = Date()) -> String? {
        guard let date else { return nil }
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: date),
            to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<0: return Self.date(date)
        case 0: return "今天"
        case 1: return "昨天"
        case 2...30: return "\(days) 天前"
        default: return Self.date(date)
        }
    }

    static func date(_ date: Date?) -> String {
        guard let date else { return "未知日期" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
