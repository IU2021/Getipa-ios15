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
    var recommendationNote: String?
    var recommendationCategory: String?

    var id: String { repo.fullName.lowercased() }
    var ipaAssets: [GHAsset] { release.ipaAssets }
    var primaryAsset: GHAsset? { ipaAssets.first }
    var isRecommended: Bool { recommendationNote != nil }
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
    var id: String { "\(owner)/\(repo)/\(tag)/\(assetName)".lowercased() }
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
    var lastCheckedAt: Date?
    /// 暂停监控：留在列表里但不检查更新、不发通知，可一键恢复。
    /// 旧持久化数据没有此字段，解码时默认 false（见下方自定义 init）。
    var isPaused: Bool = false

    /// Getipa 自身仓库 ID（默认监控，不可暂停/取消）。
    static let selfID = "sngxpro3/getipa"
    var isSelf: Bool { id == Self.selfID }

    var hasUpdate: Bool {
        guard let latestTag else { return false }
        return TagCompare.isUpdate(latest: latestTag, known: knownTag)
    }
}

extension TrackedItem {
    enum CodingKeys: String, CodingKey {
        case owner, repo, repoFullName, avatarURL, isFavorite, knownTag
        case knownAssetName, knownDigest, latestTag, latestAssetName
        case latestAssetURL, latestAssetSize, latestDigest, latestPublishedAt
        case lastCheckedAt, isPaused
    }

    /// 兼容旧版 tracked.json：isPaused 缺失时默认 false，其余字段照常。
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
        lastCheckedAt = try c.decodeIfPresent(Date.self, forKey: .lastCheckedAt)
        isPaused = try c.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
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

    static func date(_ date: Date?) -> String {
        guard let date else { return "未知日期" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
