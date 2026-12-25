import Foundation
import Combine

// MARK: - 软件源数据层
//
// 支持三类源：
// - json：AltStore / SideStore 兼容的 AltSource JSON（apps 数组）；
// - web：普通网页，嗅探页面里的 .ipa 链接（每条链接一个应用）；
// - direct：单个 .ipa 直链，靠 HEAD 指纹（ETag / Last-Modified / 长度）判断更新。
//
// 本文件只负责数据层：链接解包、预览、刷新、持久化。UI 与更新监控集成另行接入。

enum SourceKind: String, Codable, Hashable {
    case json
    case web
    case direct

    var label: String {
        switch self {
        case .json: return "JSON源"
        case .web: return "网页源"
        case .direct: return "直链"
        }
    }
}

struct SourceVersion: Codable, Hashable, Identifiable {
    /// 版本号，可为空串（无版本号时靠 fingerprint 判断更新）。
    var version: String
    var buildVersion: String?
    var date: Date?
    var notes: String?
    var downloadURL: String
    var size: Int64?
    var sha256: String?
    var minOSVersion: String?
    /// ETag|Last-Modified|Length 组合指纹（网页源 / 直链用）。
    var fingerprint: String?

    var id: String { downloadURL + "|" + version }

    var displayVersion: String {
        version.trimmingCharacters(in: .whitespaces).isEmpty ? "版本未知" : version
    }

    init(version: String = "",
         buildVersion: String? = nil,
         date: Date? = nil,
         notes: String? = nil,
         downloadURL: String,
         size: Int64? = nil,
         sha256: String? = nil,
         minOSVersion: String? = nil,
         fingerprint: String? = nil) {
        self.version = version
        self.buildVersion = buildVersion
        self.date = date
        self.notes = notes
        self.downloadURL = downloadURL
        self.size = size
        self.sha256 = sha256
        self.minOSVersion = minOSVersion
        self.fingerprint = fingerprint
    }
}

struct SourceApp: Codable, Hashable, Identifiable {
    /// 源内稳定键：bundleId 优先，否则首个 downloadURL。
    /// 网页源刷新时 key 保持不变，保证已有的更新监控条目不断链。
    var key: String
    var name: String
    var bundleIdentifier: String?
    var developerName: String?
    var subtitle: String?
    var descriptionText: String?
    var iconURL: String?
    /// AltSource category 原始值（如 utilities / games），v1.2.0 新增。
    var category: String?
    /// AltSource tintColor 原始值（如 #7838E8），v1.2.0 新增。
    var tintColor: String?
    /// 截图 URL 列表，v1.2.0 新增。
    var screenshotURLs: [String] = []
    /// 是否在源 featuredApps 精选名单内，v1.2.0 新增。
    var isFeatured: Bool = false
    /// 版本列表，新在前。
    var versions: [SourceVersion]

    var id: String { key }
    var latestVersion: SourceVersion? { versions.first }

    init(key: String,
         name: String,
         bundleIdentifier: String? = nil,
         developerName: String? = nil,
         subtitle: String? = nil,
         descriptionText: String? = nil,
         iconURL: String? = nil,
         category: String? = nil,
         tintColor: String? = nil,
         screenshotURLs: [String] = [],
         isFeatured: Bool = false,
         versions: [SourceVersion] = []) {
        self.key = key
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.developerName = developerName
        self.subtitle = subtitle
        self.descriptionText = descriptionText
        self.iconURL = iconURL
        self.category = category
        self.tintColor = tintColor
        self.screenshotURLs = screenshotURLs
        self.isFeatured = isFeatured
        self.versions = versions
    }

    private enum CodingKeys: String, CodingKey {
        case key, name, bundleIdentifier, developerName, subtitle
        case descriptionText, iconURL, category, tintColor
        case screenshotURLs, isFeatured, versions
    }

    /// 旧版 sources.json / 备份缺 v1.2.0 新字段时按默认处理，不整源丢失。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(String.self, forKey: .key)
        name = try container.decode(String.self, forKey: .name)
        bundleIdentifier = try container.decodeIfPresent(String.self, forKey: .bundleIdentifier)
        developerName = try container.decodeIfPresent(String.self, forKey: .developerName)
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        descriptionText = try container.decodeIfPresent(String.self, forKey: .descriptionText)
        iconURL = try container.decodeIfPresent(String.self, forKey: .iconURL)
        category = try container.decodeIfPresent(String.self, forKey: .category)
        tintColor = try container.decodeIfPresent(String.self, forKey: .tintColor)
        screenshotURLs = try container.decodeIfPresent([String].self, forKey: .screenshotURLs) ?? []
        isFeatured = try container.decodeIfPresent(Bool.self, forKey: .isFeatured) ?? false
        versions = try container.decodeIfPresent([SourceVersion].self, forKey: .versions) ?? []
    }
}

/// 源公告（AltSource news 条目），v1.2.0 新增。
struct SourceNews: Codable, Hashable, Identifiable {
    var title: String
    var caption: String?
    var date: Date?
    var imageURL: String?
    /// 点击打开的链接（页面链接，不套镜像）。
    var url: String?

    var id: String { title + "|" + (url ?? "") + "|" + (date.map { "\($0.timeIntervalSince1970)" } ?? "") }

    init(title: String, caption: String? = nil, date: Date? = nil,
         imageURL: String? = nil, url: String? = nil) {
        self.title = title
        self.caption = caption
        self.date = date
        self.imageURL = imageURL
        self.url = url
    }

    private enum CodingKeys: String, CodingKey {
        case title, caption, date, imageURL, url
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        caption = try container.decodeIfPresent(String.self, forKey: .caption)
        date = try container.decodeIfPresent(Date.self, forKey: .date)
        imageURL = try container.decodeIfPresent(String.self, forKey: .imageURL)
        url = try container.decodeIfPresent(String.self, forKey: .url)
    }
}

struct SoftwareSource: Codable, Hashable, Identifiable {
    /// 规范化后的源地址（SourceLink.unwrap 的结果）。
    var url: String
    var name: String
    var kind: SourceKind
    var iconURL: String?
    var subtitle: String?
    /// 源主题色原始值（如 #1080F0），v1.2.0 新增。
    var tintColor: String?
    var isEnabled: Bool
    /// 该源下载走镜像（套用设置里的镜像前缀，仅 GitHub 域名），v1.2.0 新增，默认关。
    var useMirror: Bool = false
    var apps: [SourceApp]
    /// 源公告列表（AltSource news），v1.2.0 新增。
    var news: [SourceNews] = []
    var lastRefreshedAt: Date?
    var lastError: String?

    var id: String { url.lowercased() }

    init(url: String,
         name: String,
         kind: SourceKind,
         iconURL: String? = nil,
         subtitle: String? = nil,
         tintColor: String? = nil,
         isEnabled: Bool = true,
         useMirror: Bool = false,
         apps: [SourceApp] = [],
         news: [SourceNews] = [],
         lastRefreshedAt: Date? = nil,
         lastError: String? = nil) {
        self.url = url
        self.name = name
        self.kind = kind
        self.iconURL = iconURL
        self.subtitle = subtitle
        self.tintColor = tintColor
        self.isEnabled = isEnabled
        self.useMirror = useMirror
        self.apps = apps
        self.news = news
        self.lastRefreshedAt = lastRefreshedAt
        self.lastError = lastError
    }

    private enum CodingKeys: String, CodingKey {
        case url, name, kind, iconURL, subtitle, tintColor
        case isEnabled, useMirror, apps, news, lastRefreshedAt, lastError
    }

    /// 旧版 sources.json / 旧备份缺 v1.2.0 新字段时按默认处理。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = try container.decode(String.self, forKey: .url)
        name = try container.decode(String.self, forKey: .name)
        kind = try container.decode(SourceKind.self, forKey: .kind)
        iconURL = try container.decodeIfPresent(String.self, forKey: .iconURL)
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        tintColor = try container.decodeIfPresent(String.self, forKey: .tintColor)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        useMirror = try container.decodeIfPresent(Bool.self, forKey: .useMirror) ?? false
        apps = try container.decodeIfPresent([SourceApp].self, forKey: .apps) ?? []
        news = try container.decodeIfPresent([SourceNews].self, forKey: .news) ?? []
        lastRefreshedAt = try container.decodeIfPresent(Date.self, forKey: .lastRefreshedAt)
        lastError = try container.decodeIfPresent(String.self, forKey: .lastError)
    }
}

/// 添加源前的预览：source.apps 即预览 / 可选条目，用户选定后再写入 SourceStore。
struct SourcePreview {
    var source: SoftwareSource
}

// MARK: - 源级镜像（v1.2.0）

/// 源级「下载走镜像」：只改写实际要下载 / 加载的 GitHub 域名 URL
/// （github.com、*.github.com、raw.githubusercontent.com），
/// 页面链接（news url、源地址本身）不动；已带前缀的不重复套。
enum SourceMirror {
    static func isGitHubHosted(_ urlString: String) -> Bool {
        let host = URL(string: urlString)?.host?.lowercased() ?? ""
        return host == "github.com" || host.hasSuffix(".github.com")
            || host == "raw.githubusercontent.com"
    }

    /// useMirror 开且前缀非空且为 GitHub 域名时套前缀，否则原样返回。
    static func apply(prefix: String, useMirror: Bool, to urlString: String?) -> String? {
        guard let urlString else { return nil }
        guard useMirror, isGitHubHosted(urlString) else { return urlString }
        return MirrorApplier.apply(prefix: prefix, enabled: true, to: urlString)
    }
}

// MARK: - 源内列表排序（v1.3.0）

/// 源内应用列表排序方式，选择持久化在 UserDefaults（sourceAppSort）。
enum SourceAppSort: String, CaseIterable {
    case updated   // 最新更新（日期降序，默认）
    case name      // 名称（本地化排序）
    case size      // 大小（降序）

    var label: String {
        switch self {
        case .updated: return "最新更新"
        case .name: return "名称"
        case .size: return "大小"
        }
    }

    var icon: String {
        switch self {
        case .updated: return "clock.arrow.circlepath"
        case .name: return "textformat.abc"
        case .size: return "arrow.down.circle"
        }
    }

    func sorted(_ apps: [SourceApp]) -> [SourceApp] {
        switch self {
        case .updated:
            return apps.sorted {
                let lhs = $0.latestVersion?.date ?? .distantPast
                let rhs = $1.latestVersion?.date ?? .distantPast
                if lhs != rhs { return lhs > rhs }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        case .name:
            return apps.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        case .size:
            return apps.sorted {
                let lhs = $0.latestVersion?.size ?? 0
                let rhs = $1.latestVersion?.size ?? 0
                if lhs != rhs { return lhs > rhs }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
    }
}

// MARK: - 分类中文标签（v1.2.0）

enum SourceCategory {
    /// AltSource category 原始值 → 中文标签；未知值原样显示。
    static func label(_ raw: String) -> String {
        switch raw.lowercased() {
        case "utilities", "utility", "tools": return "工具"
        case "entertainment": return "影音娱乐"
        case "games", "game": return "游戏"
        case "social", "social-networking": return "社交"
        case "developer", "developer-tools": return "开发"
        case "photo-video", "photo", "video": return "影音"
        case "lifestyle": return "生活"
        case "productivity": return "效率"
        case "education": return "教育"
        case "finance": return "财务"
        case "health-fitness", "health", "fitness": return "健康"
        case "music": return "音乐"
        case "news": return "新闻"
        case "navigation", "travel": return "出行"
        case "shopping": return "购物"
        case "sports": return "体育"
        case "weather": return "天气"
        case "books", "reference": return "阅读"
        case "business": return "商务"
        case "graphics-design", "design": return "设计"
        case "other": return "其他"
        default: return raw
        }
    }
}

// MARK: - 预置精选源（v1.2.0）

/// 软件源页一键添加的口碑聚合源。只预置地址与文案，
/// 添加时走与手动添加相同的预览 / 信任流程。
struct PresetSource: Identifiable {
    var name: String
    var subtitle: String
    var appCountText: String
    var url: String
    var icon: String

    var id: String { url }
}

enum PresetSources {
    static let all: [PresetSource] = [
        PresetSource(
            name: "AltGallery 精选源",
            subtitle: "开源 iOS 应用精选聚合，每 6 小时自动更新",
            appCountText: "130+ 个应用",
            url: "https://raw.githubusercontent.com/bebound/AltGallery/master/all-apps.json",
            icon: "photo.stack.fill"),
        PresetSource(
            name: "AltGallery 镜像版",
            subtitle: "同上，图标与下载链接已套镜像，国内直连更稳",
            appCountText: "130+ 个应用",
            url: "https://raw.githubusercontent.com/bebound/AltGallery/master/all-apps-proxy.json",
            icon: "bolt.horizontal.circle.fill"),
    ]
}

// MARK: - 少年歌行精选源（远程推送，v1.3.2）

/// 仓库根 featured-sources.json 里的一条推送源：
/// {name, url, note, category, appCount?}。note 为推荐语，
/// category 为分类文案（如「工具 · 影音」），appCount 可缺省
/// （缺省时金卡不显示应用数，点开详情以实际解析为准）。
struct FeaturedSource: Codable, Hashable, Identifiable {
    var name: String
    var url: String
    var note: String?
    var category: String?
    var appCount: Int?
    /// 卡片头像（v1.3.5）：后台可直接指定，优先于自动解析。
    var iconURL: String?
    /// 卡片样式（v1.3.5，可选）：blackGold/starPurple/emerald/lava/
    /// aurora/pearl（或中文名），缺省按推送顺序轮换 6 套。
    var style: String?

    var id: String { url.lowercased() }

    init(name: String, url: String, note: String? = nil,
         category: String? = nil, appCount: Int? = nil,
         iconURL: String? = nil, style: String? = nil) {
        self.name = name
        self.url = url
        self.note = note
        self.category = category
        self.appCount = appCount
        self.iconURL = iconURL
        self.style = style
    }

    private enum CodingKeys: String, CodingKey {
        case name, url, note, category, appCount, iconURL, style
    }

    /// 容错解码：字段缺失 / 空串 / appCount 写成字符串都不拖垮整表，
    /// 无效条目在 FeaturedSourcesService.validated 里过滤。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = Self.trimmed(try container.decodeIfPresent(String.self, forKey: .name)) ?? ""
        url = Self.trimmed(try container.decodeIfPresent(String.self, forKey: .url)) ?? ""
        note = Self.trimmed(try container.decodeIfPresent(String.self, forKey: .note))
        category = Self.trimmed(try container.decodeIfPresent(String.self, forKey: .category))
        iconURL = Self.trimmed(try container.decodeIfPresent(String.self, forKey: .iconURL))
        style = Self.trimmed(try container.decodeIfPresent(String.self, forKey: .style))
        // decodeIfPresent 返回 Int?，try? 再包一层成 Int??；
        // 用 ?? nil 压平，避免双重可选让类型推断绕弯。
        if let count = (try? container.decodeIfPresent(Int.self, forKey: .appCount)) ?? nil {
            appCount = count
        } else if let text = (try? container.decodeIfPresent(String.self, forKey: .appCount)) ?? nil {
            appCount = Int(text.filter { $0.isNumber })
        } else {
            appCount = nil
        }
    }

    private static func trimmed(_ raw: String?) -> String? {
        let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }
}

enum FeaturedSourcesService {
    /// 后台推送文件（仓库根 featured-sources.json，与 recommendations.json 同模式）。
    static let remoteURL = URL(
        string: "https://raw.githubusercontent.com/sngxpro3/Getipa/main/featured-sources.json")!

    /// 内置兜底：拉取失败 / 远程为空时用。目前为空，
    /// 精选源页只显示预设 AltGallery 卡 + 暂无推送源提示。
    static let fallback: [FeaturedSource] = []

    /// 拉取推送源。成功返回校验后的数组（可能为空，调用方换 fallback）；
    /// 网络 / 状态码 / 解码失败返回 nil，调用方保留已有列表或用 fallback，
    /// 不因一次抖动把已展示的金卡清空。
    static func fetch() async -> [FeaturedSource]? {
        do {
            // 展示加速：镜像优先、失败回退直连（v1.3.5）。
            let data = try await DisplayMirror.data(from: remoteURL.absoluteString,
                                                    timeout: 15, cacheBust: true)
            let payload = try JSONDecoder().decode(FeaturedSourcesPayload.self, from: data)
            return validated(payload.sources ?? [])
        } catch {
            return nil
        }
    }

    /// 过滤无效条目：地址须能解包成 http(s)（包装链接一并规范化），
    /// 名称缺失时用域名兜底；按规范化地址去重，保留首次出现。
    static func validated(_ sources: [FeaturedSource]) -> [FeaturedSource] {
        var seen = Set<String>()
        var result: [FeaturedSource] = []
        for source in sources {
            guard let normalized = SourceLink.unwrap(source.url) else { continue }
            var item = source
            item.url = normalized
            if item.name.isEmpty {
                item.name = URL(string: normalized)?.host ?? "精选源"
            }
            if let count = item.appCount, count <= 0 {
                item.appCount = nil
            }
            guard seen.insert(item.id).inserted else { continue }
            result.append(item)
        }
        return result
    }
}

/// 推送源卡头像三级解析（v1.3.5，6 套卡共用）：
/// ① featured 数据 iconURL / 标准源 JSON 的 iconURL；
/// ② GitHub 仓库类源取开发者头像（github.com/{owner}.png）；
/// ③ 网页嗅探源抓网页头像（og:image / favicon，复用预览解析）；
/// 都没有返回 nil，卡片用文字缩略兜底。
enum FeaturedIconResolver {
    static func resolve(_ featured: FeaturedSource) async -> String? {
        if let iconURL = featured.iconURL, !iconURL.isEmpty {
            return iconURL
        }
        let urlString = featured.url
        // 标准源 JSON：拉取并读顶层 iconURL/icon。
        if looksLikeJSONSource(urlString),
           let icon = await jsonIconURL(from: urlString) {
            return icon
        }
        // GitHub 仓库类：开发者头像。
        if let owner = gitHubOwner(from: urlString) {
            return "https://github.com/\(owner).png?size=256"
        }
        // 网页嗅探：预览解析的页面头像（og:image / favicon）。
        if let preview = try? await SourceService.preview(urlString: urlString),
           let icon = preview.source.iconURL, !icon.isEmpty {
            return icon
        }
        return nil
    }

    private static func looksLikeJSONSource(_ urlString: String) -> Bool {
        let lower = urlString.lowercased()
        return lower.contains(".json")
    }

    private static func jsonIconURL(from urlString: String) async -> String? {
        guard let data = try? await DisplayMirror.data(from: urlString, timeout: 12),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else { return nil }
        for key in ["iconURL", "icon"] {
            if let value = dict[key] as? String,
               !value.trimmingCharacters(in: .whitespaces).isEmpty {
                return value
            }
        }
        return nil
    }

    /// github.com/{owner}/{repo}… 或 raw.githubusercontent.com/{owner}/… → owner。
    private static func gitHubOwner(from urlString: String) -> String? {
        guard let url = URL(string: urlString),
              let host = url.host?.lowercased(),
              host == "github.com" || host == "raw.githubusercontent.com"
        else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard let owner = parts.first, !owner.isEmpty else { return nil }
        return owner
    }
}

private struct FeaturedSourcesPayload: Decodable {
    var sources: [FeaturedSource]?
}

// MARK: - GitHub 直链反推仓库 / 分享目标（v1.3.2）

/// 从下载直链反推出的 GitHub 仓库标识。
struct GitHubRepoRef: Hashable {
    var owner: String
    var repo: String

    var displayName: String { "\(owner)/\(repo)" }
    var urlString: String { "https://github.com/\(owner)/\(repo)" }
}

enum GitHubReleaseLink {
    /// github.com/{owner}/{repo}/releases/download/... → 仓库；
    /// 镜像前缀拼在前面的直链（…/https://github.com/…）也能识别。
    /// 非 GitHub / 非 releases 下载路径返回 nil。
    static func repo(fromDownloadURL urlString: String) -> GitHubRepoRef? {
        var candidates = [urlString]
        if let range = urlString.range(of: "github.com/", options: .caseInsensitive),
           range.lowerBound != urlString.startIndex {
            candidates.append("https://" + String(urlString[range.lowerBound...]))
        }
        for candidate in candidates {
            guard let url = URL(string: candidate),
                  let host = url.host?.lowercased(),
                  host == "github.com" || host == "www.github.com" else {
                continue
            }
            let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            guard parts.count >= 5,
                  parts[2].lowercased() == "releases",
                  parts[3].lowercased() == "download" else {
                continue
            }
            let owner = parts[0]
            var repo = parts[1]
            if repo.lowercased().hasSuffix(".git") {
                repo = String(repo.dropLast(4))
            }
            guard isValidName(owner), isValidName(repo) else { continue }
            return GitHubRepoRef(owner: owner, repo: repo)
        }
        return nil
    }

    private static func isValidName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        return name.allSatisfy {
            $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "."
        }
    }
}

/// 源应用分享目标：GitHub 直链分享仓库地址；网页嗅探型源分享
/// 发布页本身（源页面 URL）；其他分享下载直链。
struct SourceShareTarget: Hashable {
    var urlString: String
    /// 分享文案里的链接说明（GitHub 仓库 / 发布页 / 下载直链）。
    var label: String

    static func resolve(sourceKind: SourceKind, sourceURL: String,
                        downloadURL: String) -> SourceShareTarget {
        if let repo = GitHubReleaseLink.repo(fromDownloadURL: downloadURL) {
            return SourceShareTarget(urlString: repo.urlString, label: "GitHub 仓库")
        }
        if sourceKind == .web {
            return SourceShareTarget(urlString: sourceURL, label: "发布页")
        }
        return SourceShareTarget(urlString: downloadURL, label: "下载直链")
    }
}

enum SourceError: LocalizedError {
    case invalidURL
    case httpStatus(Int)
    case responseTooLarge
    case invalidJSON(String)
    case emptySource
    case noIPAFound
    case sourceChanged
    case network(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "链接无效：请粘贴软件源 JSON、含 IPA 下载链接的网页，或 .ipa 直链。"
        case .httpStatus(let code):
            return "请求失败（HTTP \(code)），请检查链接是否有效或稍后再试。"
        case .responseTooLarge:
            return "响应内容过大（超过 5MB），无法作为软件源解析。"
        case .invalidJSON(let detail):
            return "源 JSON 解析失败：\(detail)"
        case .emptySource:
            return "源里没有可用的应用条目（缺少下载链接），无法添加。"
        case .noIPAFound:
            return "页面里没有找到 .ipa 下载链接。页面可能需要登录或由 JS 动态渲染，建议改用源 JSON 地址或 .ipa 直链。"
        case .sourceChanged:
            return "源内容类型已变化，与添加时不一致，已保留本地缓存。"
        case .network(let detail):
            return "网络请求失败：\(detail)"
        }
    }
}

// MARK: - 链接解包

enum SourceLink {
    /// 把各种商店的「添加源」包装链接解包成真实的 http(s) 源地址。
    /// 支持 altdirect.app、altstore://、altstore-classic://、sidestore://、
    /// livecontainer://、stikstore://、trollapps://、feather://source/<内嵌>，
    /// 以及无 scheme 的裸域名。解不出 http(s) 地址时返回 nil。
    static func unwrap(_ raw: String) -> String? {
        var current = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else { return nil }

        // 内嵌地址可能被 percent 编码一层甚至多层，循环解到 http 开头为止（上限防死循环）。
        for _ in 0..<6 {
            let lower = current.lowercased()

            if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                if let host = URL(string: current)?.host?.lowercased(),
                   host == "altdirect.app" || host == "www.altdirect.app",
                   let inner = queryValue(of: current, name: "url") {
                    current = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                    continue
                }
                return validatedHTTPURLString(current)
            }

            if lower.hasPrefix("feather://") {
                if let inner = queryValue(of: current, name: "url") {
                    current = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                    continue
                }
                // feather://source/<内嵌地址>：取 source/ 之后全部并解码。
                let prefix = "feather://source/"
                if lower.hasPrefix(prefix) {
                    let embedded = String(current.dropFirst(prefix.count))
                    current = (embedded.removingPercentEncoding ?? embedded)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    continue
                }
                return nil
            }

            let wrapperSchemes = ["altstore://", "altstore-classic://", "sidestore://",
                                  "livecontainer://", "stikstore://", "trollapps://"]
            if wrapperSchemes.contains(where: { lower.hasPrefix($0) }) {
                guard let inner = queryValue(of: current, name: "url") else { return nil }
                current = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                continue
            }

            if current.hasPrefix("//") {
                current = "https:" + current
                continue
            }

            // 整串被 percent 编码（如 https%3A%2F%2F…）：解一层再判断。
            if !lower.contains("://"), let decoded = current.removingPercentEncoding,
               decoded != current,
               decoded.lowercased().hasPrefix("http://") || decoded.lowercased().hasPrefix("https://") {
                current = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
                continue
            }

            if lower.contains("://") {
                // 其它未知 scheme 不处理。
                return nil
            }

            // 无 scheme：补 https://（要求看起来像域名，避免把普通文字当链接）。
            guard !current.contains(" "), current.contains(".") else { return nil }
            current = "https://" + current
        }
        return validatedHTTPURLString(current)
    }

    private static func validatedHTTPURLString(_ string: String) -> String? {
        guard let url = URL(string: string),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return string
    }

    /// 取 query 参数值（URLComponents 已做一层 percent 解码）。
    private static func queryValue(of string: String, name: String) -> String? {
        if let components = URLComponents(string: string),
           let value = components.queryItems?.first(where: { $0.name == name })?.value,
           !value.isEmpty {
            return value
        }
        // URLComponents 解析不了时（内嵌地址未编码等）手工找 url= 之后的部分。
        for marker in ["?\(name)=", "&\(name)="] {
            if let range = string.range(of: marker, options: .caseInsensitive) {
                let rest = String(string[range.upperBound...])
                let value = rest.split(separator: "&", maxSplits: 1).first.map(String.init) ?? rest
                let decoded = value.removingPercentEncoding ?? value
                if !decoded.isEmpty { return decoded }
            }
        }
        return nil
    }
}

// MARK: - 源服务（预览 / 刷新 / 指纹）

enum SourceService {
    private static let userAgent = "Getipa/1.5.9 (iOS)"
    private static let maxResponseBytes = 5 * 1024 * 1024
    private static let maxWebApps = 50
    private static let headConcurrency = 4

    /// 预览一个源地址（可传包装链接或裸域名，内部先 unwrap）。
    /// .ipa 结尾 → 直链；含 apps 数组的 JSON → JSON源；否则按网页嗅探 .ipa 链接。
    static func preview(urlString: String) async throws -> SourcePreview {
        guard let normalized = SourceLink.unwrap(urlString),
              let url = URL(string: normalized) else {
            throw SourceError.invalidURL
        }

        if url.path.lowercased().hasSuffix(".ipa") {
            return SourcePreview(source: try await directPreview(url: url, normalized: normalized))
        }

        let data = try await fetch(url: url)

        if let object = try? JSONSerialization.jsonObject(with: data),
           let dict = object as? [String: Any],
           let rawApps = dict["apps"] as? [Any] {
            let source = try parseAltSource(dict: dict, rawApps: rawApps, sourceURL: url, normalized: normalized)
            return SourcePreview(source: source)
        }

        if url.path.lowercased().hasSuffix(".json") {
            throw SourceError.invalidJSON("内容不是含 apps 数组的 AltSource JSON，请确认链接指向源文件本身。")
        }

        guard let html = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1) else {
            throw SourceError.noIPAFound
        }
        let source = try await webPreview(html: html, pageURL: url, normalized: normalized)
        return SourcePreview(source: source)
    }

    /// 重新拉取并与旧源对齐，返回更新后的源（保留 isEnabled 与 url）。
    /// 失败抛错，由 SourceStore 保留缓存并记录 lastError。
    static func refreshed(_ source: SoftwareSource) async throws -> SoftwareSource {
        switch source.kind {
        case .json:
            let preview = try await preview(urlString: source.url)
            guard preview.source.kind == .json else { throw SourceError.sourceChanged }
            var result = source
            result.name = preview.source.name
            result.iconURL = preview.source.iconURL
            result.subtitle = preview.source.subtitle
            result.tintColor = preview.source.tintColor
            result.apps = preview.source.apps
            result.news = preview.source.news
            result.lastRefreshedAt = Date()
            result.lastError = nil
            return result

        case .web:
            let preview = try await preview(urlString: source.url)
            guard preview.source.kind == .web else { throw SourceError.sourceChanged }
            var result = source
            result.name = preview.source.name
            result.iconURL = preview.source.iconURL ?? source.iconURL
            result.subtitle = preview.source.subtitle
            result.apps = alignWebApps(old: source.apps, fresh: preview.source.apps)
            result.lastRefreshedAt = Date()
            result.lastError = nil
            return result

        case .direct:
            guard let url = URL(string: source.url) else { throw SourceError.invalidURL }
            let info = try await headInfo(url: url)
            if let status = info.status, status == 404 || status == 410 {
                throw SourceError.httpStatus(status)
            }
            if let status = info.status, !(200..<300).contains(status), status != 405, status != 501 {
                throw SourceError.httpStatus(status)
            }
            var result = source
            if result.apps.isEmpty {
                result.apps = try await directPreview(url: url, normalized: source.url).apps
            } else {
                var app = result.apps[0]
                var version = app.latestVersion ?? SourceVersion(downloadURL: source.url)
                version.downloadURL = source.url
                version.version = versionFromURL(source.url) ?? version.version
                // HEAD 偶尔不回指纹头时保留旧指纹，避免误报更新。
                version.fingerprint = info.fingerprint ?? version.fingerprint
                version.size = info.size ?? version.size
                app.versions = [version]
                result.apps = [app]
            }
            result.lastRefreshedAt = Date()
            result.lastError = nil
            return result
        }
    }

    /// HEAD 指纹：ETag / Last-Modified / Content-Length 任一存在即拼串，全无或失败返回 nil。
    static func fingerprint(for urlString: String) async -> String? {
        guard let url = URL(string: urlString) else { return nil }
        return (try? await headInfo(url: url))?.fingerprint
    }

    /// 从 URL 路径段 / 文件名提取版本号，如 /2.2.0-30/ → 2.2.0、App-1.2.3.ipa → 1.2.3。
    /// 段须含点（纯日期 / 长数字不误判）；latest 等无版本返回 nil。
    static func versionFromURL(_ urlString: String) -> String? {
        guard let url = URL(string: urlString) else { return nil }
        let segments = url.pathComponents
            .map { $0.removingPercentEncoding ?? $0 }
            .filter { $0 != "/" && !$0.isEmpty }
        // 文件名离应用最近，优先从后往前找。
        for segment in segments.reversed() {
            if let version = firstVersion(in: segment) {
                return version
            }
        }
        return nil
    }

    // MARK: 直链预览

    private static func directPreview(url: URL, normalized: String) async throws -> SoftwareSource {
        let info = (try? await headInfo(url: url)) ?? HeadInfo(fingerprint: nil, size: nil, status: nil)
        if let status = info.status, status == 404 || status == 410 {
            throw SourceError.httpStatus(status)
        }
        let name = inferredAppName(fromURLString: normalized)
        let version = SourceVersion(version: versionFromURL(normalized) ?? "",
                                    downloadURL: normalized,
                                    size: info.size,
                                    fingerprint: info.fingerprint)
        let app = SourceApp(key: normalized, name: name, versions: [version])
        return SoftwareSource(url: normalized,
                              name: name,
                              kind: .direct,
                              subtitle: "IPA 直链",
                              apps: [app],
                              lastRefreshedAt: Date())
    }

    // MARK: 网页源对齐

    /// 旧 app 按 key / 下载链接 / 文件名匹配新嗅探条目并更新版本信息；
    /// 新出现的链接不自动加入（以用户添加时选定的集合为准）；
    /// 旧集合为空时全收。匹配不到的旧 app 保留，避免监控断链。
    private static func alignWebApps(old: [SourceApp], fresh: [SourceApp]) -> [SourceApp] {
        guard !old.isEmpty else { return fresh }
        var usedFreshIndices = Set<Int>()
        var result: [SourceApp] = []

        for oldApp in old {
            let oldDownload = oldApp.latestVersion?.downloadURL
            let oldFileName = oldDownload.map { fileName(of: $0) }
            var matchIndex: Int?
            for (index, freshApp) in fresh.enumerated() where !usedFreshIndices.contains(index) {
                let freshDownload = freshApp.latestVersion?.downloadURL
                if freshApp.key == oldApp.key
                    || (oldDownload != nil && freshDownload == oldDownload)
                    || (oldFileName != nil && freshDownload.map { fileName(of: $0) } == oldFileName) {
                    matchIndex = index
                    break
                }
            }
            // 旧源只有 1 个 app、新嗅探只有 1 条时直接更新该 app（key 保持旧 key）。
            if matchIndex == nil, old.count == 1, fresh.count == 1 {
                matchIndex = 0
            }

            guard let index = matchIndex, let freshVersion = fresh[index].latestVersion else {
                result.append(oldApp)
                continue
            }
            usedFreshIndices.insert(index)
            var updated = oldApp
            let oldVersion = oldApp.latestVersion
            var merged = freshVersion
            if merged.version.isEmpty { merged.version = oldVersion?.version ?? "" }
            merged.fingerprint = merged.fingerprint ?? oldVersion?.fingerprint
            merged.size = merged.size ?? oldVersion?.size
            merged.date = merged.date ?? oldVersion?.date
            merged.notes = merged.notes ?? oldVersion?.notes
            merged.sha256 = merged.sha256 ?? oldVersion?.sha256
            merged.minOSVersion = merged.minOSVersion ?? oldVersion?.minOSVersion
            updated.versions = [merged]
            result.append(updated)
        }
        return result
    }

    private static func fileName(of urlString: String) -> String {
        let path = URL(string: urlString)?.path ?? urlString
        let last = (path as NSString).lastPathComponent
        return (last.removingPercentEncoding ?? last).lowercased()
    }

    // MARK: 网络

    private struct HeadInfo {
        var fingerprint: String?
        var size: Int64?
        var status: Int?
    }

    private static func makeRequest(url: URL, method: String, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, text/html, */*", forHTTPHeaderField: "Accept")
        return request
    }

    private static func fetch(url: URL) async throws -> Data {
        let request = makeRequest(url: url, method: "GET", timeout: 30)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw SourceError.network(networkMessage(for: error))
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw SourceError.httpStatus(http.statusCode)
        }
        guard data.count <= maxResponseBytes else { throw SourceError.responseTooLarge }
        return data
    }

    private static func headInfo(url: URL) async throws -> HeadInfo {
        let request = makeRequest(url: url, method: "HEAD", timeout: 20)
        let response: URLResponse
        do {
            (_, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw SourceError.network(networkMessage(for: error))
        }
        guard let http = response as? HTTPURLResponse else {
            return HeadInfo(fingerprint: nil, size: nil, status: nil)
        }
        guard (200..<300).contains(http.statusCode) else {
            return HeadInfo(fingerprint: nil, size: nil, status: http.statusCode)
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String, let value = value as? String {
                headers[key.lowercased()] = value
            }
        }
        let etag = headers["etag"]?.trimmingCharacters(in: .whitespaces)
        let modified = headers["last-modified"]?.trimmingCharacters(in: .whitespaces)
        var length: Int64?
        if let raw = headers["content-length"], let value = Int64(raw.trimmingCharacters(in: .whitespaces)), value > 0 {
            length = value
        } else if http.expectedContentLength > 0 {
            length = http.expectedContentLength
        }
        var parts: [String] = []
        if let etag, !etag.isEmpty { parts.append("etag:\(etag)") }
        if let modified, !modified.isEmpty { parts.append("modified:\(modified)") }
        if let length { parts.append("length:\(length)") }
        return HeadInfo(fingerprint: parts.isEmpty ? nil : parts.joined(separator: "|"),
                        size: length,
                        status: http.statusCode)
    }

    private static func networkMessage(for error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return "请求超时，请稍后再试。"
            case .notConnectedToInternet: return "当前无网络连接。"
            case .cannotFindHost, .dnsLookupFailed: return "无法解析服务器地址，请检查链接。"
            case .cannotConnectToHost: return "无法连接到服务器。"
            case .secureConnectionFailed: return "安全连接失败（证书或 TLS 问题）。"
            default: break
            }
        }
        return error.localizedDescription
    }
}

// MARK: - AltSource JSON 解析（手工容错解析，单个 app 坏不拖垮整源）

private extension SourceService {
    static func parseAltSource(dict: [String: Any], rawApps: [Any],
                               sourceURL: URL, normalized: String) throws -> SoftwareSource {
        // featuredApps：bundleId 字符串数组（个别源写成对象数组，取 bundleIdentifier）。
        var featuredKeys = Set<String>()
        if let rawFeatured = dict["featuredApps"] as? [Any] {
            for entry in rawFeatured {
                if let string = entry as? String {
                    featuredKeys.insert(string)
                } else if let entryDict = entry as? [String: Any],
                          let bundleID = stringValue(entryDict,
                                                     ["bundleIdentifier", "bundleID", "bundleId"]) {
                    featuredKeys.insert(bundleID)
                }
            }
        }
        var apps: [SourceApp] = []
        var seenKeys = Set<String>()
        for rawApp in rawApps {
            guard let appDict = rawApp as? [String: Any],
                  var app = parseAltApp(appDict, baseURL: sourceURL),
                  !seenKeys.contains(app.key) else { continue }
            if featuredKeys.contains(app.key)
                || (app.bundleIdentifier.map { featuredKeys.contains($0) } ?? false) {
                app.isFeatured = true
            }
            seenKeys.insert(app.key)
            apps.append(app)
        }
        guard !apps.isEmpty else { throw SourceError.emptySource }

        let name = stringValue(dict, ["name"]) ?? sourceURL.host ?? "未命名源"
        let subtitle = stringValue(dict, ["subtitle"])
            ?? stringValue(dict, ["description"]).map { firstLine(of: $0) }
        return SoftwareSource(url: normalized,
                              name: name,
                              kind: .json,
                              iconURL: resolvedURLString(stringValue(dict, ["iconURL", "icon"]), base: sourceURL),
                              subtitle: subtitle,
                              tintColor: stringValue(dict, ["tintColor", "tint"]),
                              apps: apps,
                              news: parseAltNews(dict["news"], baseURL: sourceURL),
                              lastRefreshedAt: Date())
    }

    /// 解析 news 公告数组；标题缺失的条目丢弃，单条坏不拖垮整源。
    static func parseAltNews(_ raw: Any?, baseURL: URL) -> [SourceNews] {
        guard let rawNews = raw as? [Any] else { return [] }
        var news: [SourceNews] = []
        for entry in rawNews {
            guard let entryDict = entry as? [String: Any],
                  let title = stringValue(entryDict, ["title"]) else { continue }
            news.append(SourceNews(
                title: title,
                caption: stringValue(entryDict, ["caption", "subtitle", "description"]),
                date: dateValue(entryDict, ["date"]),
                imageURL: resolvedURLString(
                    stringValue(entryDict, ["imageURL", "image", "iconURL"]), base: baseURL),
                url: resolvedURLString(stringValue(entryDict, ["url", "link"]), base: baseURL)))
        }
        // 有日期的按新到旧；无日期保持源顺序垫底。
        return news.enumerated().sorted { lhs, rhs in
            switch (lhs.element.date, rhs.element.date) {
            case let (left?, right?): return left > right
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    static func parseAltApp(_ dict: [String: Any], baseURL: URL) -> SourceApp? {
        var versions: [SourceVersion] = []
        if let rawVersions = dict["versions"] as? [Any] {
            for rawVersion in rawVersions {
                guard let versionDict = rawVersion as? [String: Any],
                      let version = parseAltVersion(versionDict, baseURL: baseURL) else { continue }
                if !versions.contains(where: { $0.id == version.id }) {
                    versions.append(version)
                }
            }
        }
        // 老格式：版本信息直接挂在 app 级字段上。
        if versions.isEmpty,
           let download = resolvedURLString(stringValue(dict, ["downloadURL", "downloadUrl", "url"]), base: baseURL) {
            versions.append(SourceVersion(
                version: stringValue(dict, ["version"]) ?? "",
                buildVersion: stringValue(dict, ["buildVersion"]),
                date: dateValue(dict, ["versionDate", "date"]),
                notes: stringValue(dict, ["versionDescription", "localizedDescription", "notes", "description"]),
                downloadURL: download,
                size: sizeValue(dict, ["size"]),
                sha256: stringValue(dict, ["sha256"]),
                minOSVersion: stringValue(dict, ["minOSVersion", "minOS", "minimumOSVersion"])))
        }
        guard let first = versions.first else { return nil }

        // 保持源顺序（新在前为惯例）；仅当全部版本都有日期时才按日期降序纠正乱序。
        if versions.count > 1, versions.allSatisfy({ $0.date != nil }) {
            versions.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        }

        let bundleID = stringValue(dict, ["bundleIdentifier", "bundleID", "bundleId"])
        let name = stringValue(dict, ["name"])
            ?? inferredAppName(fromURLString: first.downloadURL)
        return SourceApp(key: bundleID ?? first.downloadURL,
                         name: name,
                         bundleIdentifier: bundleID,
                         developerName: stringValue(dict, ["developerName", "developer"]),
                         subtitle: stringValue(dict, ["subtitle"]),
                         descriptionText: stringValue(dict, ["localizedDescription", "description"]),
                         iconURL: resolvedURLString(stringValue(dict, ["iconURL", "icon"]), base: baseURL),
                         category: stringValue(dict, ["category"]),
                         tintColor: stringValue(dict, ["tintColor", "tint"]),
                         screenshotURLs: screenshotURLStrings(dict["screenshots"], baseURL: baseURL),
                         versions: versions)
    }

    /// screenshots 兼容字符串数组与对象数组（imageURL / url 字段）。
    static func screenshotURLStrings(_ raw: Any?, baseURL: URL) -> [String] {
        guard let rawShots = raw as? [Any] else { return [] }
        var urls: [String] = []
        for entry in rawShots {
            let candidate: String?
            if let string = entry as? String {
                candidate = string
            } else if let entryDict = entry as? [String: Any] {
                candidate = stringValue(entryDict, ["imageURL", "url", "image"])
            } else {
                candidate = nil
            }
            if let resolved = resolvedURLString(candidate, base: baseURL),
               !urls.contains(resolved) {
                urls.append(resolved)
            }
        }
        return urls
    }

    static func parseAltVersion(_ dict: [String: Any], baseURL: URL) -> SourceVersion? {
        guard let download = resolvedURLString(
            stringValue(dict, ["downloadURL", "downloadUrl", "url"]), base: baseURL) else {
            return nil
        }
        return SourceVersion(
            version: stringValue(dict, ["version"]) ?? "",
            buildVersion: stringValue(dict, ["buildVersion"]),
            date: dateValue(dict, ["date", "versionDate"]),
            notes: stringValue(dict, ["localizedDescription", "notes", "versionDescription", "description"]),
            downloadURL: download,
            size: sizeValue(dict, ["size"]),
            sha256: stringValue(dict, ["sha256"]),
            minOSVersion: stringValue(dict, ["minOSVersion", "minOS", "minimumOSVersion"]))
    }

    // MARK: 字段容错取值

    static func stringValue(_ dict: [String: Any], _ keys: [String]) -> String? {
        for key in keys {
            guard let raw = dict[key] else { continue }
            if let string = raw as? String {
                let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            } else if let number = raw as? NSNumber {
                // 版本号 / build 号偶尔被写成数字。
                let double = number.doubleValue
                if double == double.rounded() {
                    return String(number.int64Value)
                }
                return String(double)
            }
        }
        return nil
    }

    static func sizeValue(_ dict: [String: Any], _ keys: [String]) -> Int64? {
        for key in keys {
            guard let raw = dict[key] else { continue }
            if let number = raw as? NSNumber, number.int64Value > 0 {
                return number.int64Value
            }
            if let string = raw as? String {
                let digits = string.filter { $0.isNumber }
                if let value = Int64(digits), value > 0 { return value }
            }
        }
        return nil
    }

    static func dateValue(_ dict: [String: Any], _ keys: [String]) -> Date? {
        for key in keys {
            guard let raw = dict[key] else { continue }
            if let string = raw as? String, let date = parseDate(string) {
                return date
            }
            if let number = raw as? NSNumber, number.doubleValue > 0 {
                // 秒级时间戳；毫秒级自动折算。
                let value = number.doubleValue
                return Date(timeIntervalSince1970: value > 10_000_000_000 ? value / 1000 : value)
            }
        }
        return nil
    }

    static func parseDate(_ raw: String) -> Date? {
        let string = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !string.isEmpty else { return nil }

        let isoFractional = ISO8601DateFormatter()
        isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = isoFractional.date(from: string) { return date }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: string) { return date }

        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss",
                       "yyyy-MM-dd", "yyyy/MM/dd", "yyyy.MM.dd"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: string) { return date }
        }
        return nil
    }

    static func firstLine(of string: String) -> String {
        let line = string.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? string
        return line.trimmingCharacters(in: .whitespaces)
    }

    /// 相对 URL 按源地址补全；只接受 http(s)。
    static func resolvedURLString(_ raw: String?, base: URL) -> String? {
        guard var string = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty else {
            return nil
        }
        if string.hasPrefix("//") {
            string = (base.scheme ?? "https") + ":" + string
        }
        var url = URL(string: string, relativeTo: base)?.absoluteURL
        if url == nil, let encoded = string.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            url = URL(string: encoded, relativeTo: base)?.absoluteURL
        }
        guard let url, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else {
            return nil
        }
        return url.absoluteString
    }
}

// MARK: - 网页嗅探

private extension SourceService {
    struct WebCandidate {
        var downloadURL: String
        /// 链接在 HTML 中的位置（NSString 偏移），用于邻近版本号查找。
        var location: Int
        var length: Int
    }

    static func webPreview(html: String, pageURL: URL, normalized: String) async throws -> SoftwareSource {
        let candidates = extractIPACandidates(html: html, baseURL: pageURL)
        guard !candidates.isEmpty else { throw SourceError.noIPAFound }

        var apps: [SourceApp] = candidates.map { candidate in
            let version = versionFromURL(candidate.downloadURL)
                ?? nearbyVersion(in: html, around: candidate)
                ?? ""
            return SourceApp(key: candidate.downloadURL,
                             name: inferredAppName(fromURLString: candidate.downloadURL),
                             versions: [SourceVersion(version: version,
                                                      downloadURL: candidate.downloadURL)])
        }

        // HEAD 补指纹 / 大小（限并发，失败留空）。
        let headResults = await headInfoBatch(urlStrings: apps.map { $0.key })
        for index in apps.indices {
            guard let info = headResults[index], !apps[index].versions.isEmpty else { continue }
            apps[index].versions[0].fingerprint = info.fingerprint
            apps[index].versions[0].size = info.size
        }

        let host = pageURL.host ?? "网页源"
        return SoftwareSource(url: normalized,
                              name: pageTitle(in: html) ?? host,
                              kind: .web,
                              iconURL: pageIconURL(in: html, baseURL: pageURL),
                              subtitle: "网页嗅探 · \(host)",
                              apps: apps,
                              lastRefreshedAt: Date())
    }

    /// 从 HTML 提取 .ipa 链接：href/src 属性、裸 URL、引号内字符串；
    /// 解 loadcontroller://import?url= 内嵌、HTML entity、相对地址；按规范化地址去重。
    static func extractIPACandidates(html: String, baseURL: URL) -> [WebCandidate] {
        let nsHTML = html as NSString
        let fullRange = NSRange(location: 0, length: nsHTML.length)
        var rawCandidates: [(value: String, location: Int, length: Int)] = []

        func collect(pattern: String, options: NSRegularExpression.Options = [.caseInsensitive]) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return }
            for match in regex.matches(in: html, range: fullRange) {
                for group in 1..<match.numberOfRanges {
                    let range = match.range(at: group)
                    guard range.location != NSNotFound, range.length > 0 else { continue }
                    rawCandidates.append((nsHTML.substring(with: range), range.location, range.length))
                    break
                }
            }
        }

        // href / src 属性（双引号、单引号、无引号）。
        collect(pattern: #"(?:href|src)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#)
        // 裸 URL 与 loadcontroller 链接。
        collect(pattern: #"((?:https?:)?//[^\s"'<>\\)\]]+|loadcontroller://[^\s"'<>\\)\]]+)"#)
        // 引号内含 .ipa 的字符串（JS 里拼的下载地址等）。
        collect(pattern: #"["']([^"']*\.ipa(?:\?[^"']*)?)["']"#)

        // 按出现位置排序，保证条目顺序与页面一致、去重保留首次出现。
        rawCandidates.sort { $0.location < $1.location }

        var seen = Set<String>()
        var candidates: [WebCandidate] = []
        for raw in rawCandidates {
            guard candidates.count < maxWebApps else { break }
            guard let downloadURL = normalizedIPAURL(from: raw.value, baseURL: baseURL) else { continue }
            let dedupeKey = dedupeKey(for: downloadURL)
            guard !seen.contains(dedupeKey) else { continue }
            seen.insert(dedupeKey)
            candidates.append(WebCandidate(downloadURL: downloadURL,
                                           location: raw.location,
                                           length: raw.length))
        }
        return candidates
    }

    /// 把一个候选字符串规范化成 .ipa 的 http(s) 地址，不是则返回 nil。
    static func normalizedIPAURL(from rawValue: String, baseURL: URL) -> String? {
        var value = decodeHTMLEntities(rawValue)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // 裸 URL 尾部常粘着标点。
        while let last = value.last, ".,;:!?)".contains(last), !value.lowercased().hasSuffix(".ipa") {
            value.removeLast()
        }
        guard !value.isEmpty else { return nil }

        let lower = value.lowercased()
        if lower.hasPrefix("loadcontroller://") {
            // loadcontroller://import?url=<内嵌>&name=…：解出内嵌地址。
            guard let components = URLComponents(string: value),
                  let inner = components.queryItems?.first(where: { $0.name == "url" })?.value,
                  !inner.isEmpty else { return nil }
            value = inner
        } else if lower.contains("://"), !lower.hasPrefix("http://"), !lower.hasPrefix("https://") {
            // 其它商店包装链接（如 altstore://…?url=….ipa）尝试解包。
            guard let unwrapped = SourceLink.unwrap(value) else { return nil }
            value = unwrapped
        } else if lower.hasPrefix("https://altdirect.app/") || lower.hasPrefix("http://altdirect.app/") {
            guard let unwrapped = SourceLink.unwrap(value) else { return nil }
            value = unwrapped
        }

        guard let resolved = resolvedURLString(value, base: baseURL),
              let url = URL(string: resolved) else { return nil }
        // percent 解码后判定后缀（如 file%2Eipa）。
        let decodedPath = url.path.removingPercentEncoding ?? url.path
        guard decodedPath.lowercased().hasSuffix(".ipa") else { return nil }
        // 文件名主体不能为空（过滤 JS 里 ".ipa" 这类拼接碎片）。
        let fileStem = String((decodedPath as NSString).lastPathComponent.dropLast(4))
        guard fileStem.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        return resolved
    }

    static func dedupeKey(for urlString: String) -> String {
        guard let components = URLComponents(string: urlString) else {
            return urlString.lowercased()
        }
        var key = (components.scheme?.lowercased() ?? "") + "://"
            + (components.host?.lowercased() ?? "")
        if let port = components.port { key += ":\(port)" }
        key += components.percentEncodedPath
        if let query = components.percentEncodedQuery { key += "?" + query }
        return key
    }

    static func decodeHTMLEntities(_ string: String) -> String {
        var result = string
        // 数字实体 &#123; / &#x1F600;
        if let regex = try? NSRegularExpression(pattern: #"&#(x[0-9a-fA-F]+|\d+);"#) {
            let nsResult = result as NSString
            var rebuilt = ""
            var cursor = 0
            for match in regex.matches(in: result, range: NSRange(location: 0, length: nsResult.length)) {
                rebuilt += nsResult.substring(with: NSRange(location: cursor,
                                                            length: match.range.location - cursor))
                let body = nsResult.substring(with: match.range(at: 1))
                let code: UInt32?
                if body.hasPrefix("x") || body.hasPrefix("X") {
                    code = UInt32(body.dropFirst(), radix: 16)
                } else {
                    code = UInt32(body)
                }
                if let code, let scalar = Unicode.Scalar(code) {
                    rebuilt += String(Character(scalar))
                }
                cursor = match.range.location + match.range.length
            }
            rebuilt += nsResult.substring(from: cursor)
            result = rebuilt
        }
        let named: [(String, String)] = [
            ("&quot;", "\""), ("&apos;", "'"), ("&#39;", "'"),
            ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "),
            ("&amp;", "&"), // &amp; 最后解，避免二次展开
        ]
        for (entity, replacement) in named {
            result = result.replacingOccurrences(of: entity, with: replacement)
        }
        return result
    }

    /// 在链接出现位置前后 500 字符内找版本号，取最接近链接的一个。
    static func nearbyVersion(in html: String, around candidate: WebCandidate) -> String? {
        let nsHTML = html as NSString
        let start = max(0, candidate.location - 500)
        let end = min(nsHTML.length, candidate.location + candidate.length + 500)
        guard end > start else { return nil }
        let window = nsHTML.substring(with: NSRange(location: start, length: end - start))
        guard let regex = try? NSRegularExpression(
            pattern: #"(?<![\d.])v?(\d{1,4}\.\d{1,4}(?:\.\d{1,4})?)(?!\d)(?!\.\d)"#,
            options: [.caseInsensitive]) else { return nil }

        let candidateStart = candidate.location - start
        let candidateEnd = candidateStart + candidate.length
        var best: (version: String, distance: Int)?
        let nsWindow = window as NSString
        for match in regex.matches(in: window, range: NSRange(location: 0, length: nsWindow.length)) {
            let version = nsWindow.substring(with: match.range(at: 1))
            guard !isDateLikeVersion(version) else { continue }
            let matchStart = match.range.location
            let matchEnd = match.range.location + match.range.length
            let distance: Int
            if matchEnd <= candidateStart {
                distance = candidateStart - matchEnd
            } else if matchStart >= candidateEnd {
                distance = matchStart - candidateEnd
            } else {
                distance = 0
            }
            if best == nil || distance < best!.distance {
                best = (version, distance)
            }
        }
        return best?.version
    }

    static func pageTitle(in html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"<title[^>]*>(.*?)</title>"#,
                                                   options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: (html as NSString).length)),
              match.range(at: 1).location != NSNotFound else { return nil }
        var title = (html as NSString).substring(with: match.range(at: 1))
        title = title.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        title = decodeHTMLEntities(title)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return title.isEmpty ? nil : title
    }

    static func pageIconURL(in html: String, baseURL: URL) -> String? {
        let patterns = [
            #"<meta[^>]+property\s*=\s*["']og:image["'][^>]+content\s*=\s*["']([^"']+)["']"#,
            #"<meta[^>]+content\s*=\s*["']([^"']+)["'][^>]+property\s*=\s*["']og:image["']"#,
            #"<link[^>]+rel\s*=\s*["'][^"']*icon[^"']*["'][^>]+href\s*=\s*["']([^"']+)["']"#,
            #"<link[^>]+href\s*=\s*["']([^"']+)["'][^>]+rel\s*=\s*["'][^"']*icon[^"']*["']"#,
        ]
        let nsHTML = html as NSString
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: nsHTML.length)),
                  match.range(at: 1).location != NSNotFound else { continue }
            let raw = decodeHTMLEntities(nsHTML.substring(with: match.range(at: 1)))
            if let resolved = resolvedURLString(raw, base: baseURL) {
                return resolved
            }
        }
        return nil
    }

    /// 并发 HEAD（上限 headConcurrency），结果与入参同序，失败为 nil。
    private static func headInfoBatch(urlStrings: [String]) async -> [HeadInfo?] {
        var results = [HeadInfo?](repeating: nil, count: urlStrings.count)
        var start = 0
        while start < urlStrings.count {
            let batch = Array(urlStrings[start..<min(start + headConcurrency, urlStrings.count)])
            let batchStart = start
            await withTaskGroup(of: (Int, HeadInfo?).self) { group in
                for (offset, urlString) in batch.enumerated() {
                    group.addTask {
                        guard let url = URL(string: urlString) else { return (offset, nil) }
                        return (offset, try? await headInfo(url: url))
                    }
                }
                for await (offset, info) in group {
                    results[batchStart + offset] = info
                }
            }
            start += batch.count
        }
        return results
    }
}

// MARK: - 名称 / 版本推断

private extension SourceService {
    /// 从文件名推断应用名：去 .ipa、-unsigned、版本号等后缀，-/_ 转空格。
    /// 如 One-unsigned.ipa → One，My-App-1.2.3.ipa → My App。
    static func inferredAppName(fromURLString urlString: String) -> String {
        let path = URL(string: urlString)?.path ?? urlString
        var name = (path as NSString).lastPathComponent
        name = name.removingPercentEncoding ?? name
        if name.lowercased().hasSuffix(".ipa") {
            name = String(name.dropLast(4))
        }
        // 迭代剥掉尾部修饰：-unsigned / _signed / -v1.2.3 / -1.2.3-30 / (1) 等。
        let suffixPatterns = [
            #"[-_ ]?(?:unsigned|signed|release|final|ipa)$"#,
            #"[-_ ]?v?\d{1,4}\.\d{1,4}(?:\.\d{1,4})?(?:[-_+]\d+)?$"#,
            #"[-_ ]?\(\d+\)$"#,
            #"[-_ ]?build[-_ ]?\d+$"#,
        ]
        for _ in 0..<4 {
            var changed = false
            for pattern in suffixPatterns {
                let stripped = name.replacingOccurrences(
                    of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
                if stripped != name, !stripped.trimmingCharacters(in: CharacterSet(charactersIn: "-_ ")).isEmpty {
                    name = stripped
                    changed = true
                }
            }
            if !changed { break }
        }
        name = name.replacingOccurrences(of: "[-_]+", with: " ", options: .regularExpression)
        name = name.components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return name.isEmpty ? "未命名应用" : name
    }

    /// 段内第一个版本号；跳过日期型（2026.12.15 / 2026.12）。
    static func firstVersion(in segment: String) -> String? {
        guard segment.contains("."),
              let regex = try? NSRegularExpression(
                pattern: #"(?<!\d)(?<!\d\.)v?(\d{1,4}\.\d{1,4}(?:\.\d{1,4})?)(?!\d)(?!\.\d)"#,
                options: [.caseInsensitive]) else { return nil }
        let nsSegment = segment as NSString
        for match in regex.matches(in: segment, range: NSRange(location: 0, length: nsSegment.length)) {
            let version = nsSegment.substring(with: match.range(at: 1))
            if !isDateLikeVersion(version) {
                return version
            }
        }
        return nil
    }

    static func isDateLikeVersion(_ version: String) -> Bool {
        let parts = version.split(separator: ".").compactMap { Int($0) }
        guard let first = parts.first else { return false }
        // 四位年份开头（2026.12.15、2026.12）视为日期而非版本。
        return first >= 1900 && first <= 2099 && version.split(separator: ".").first?.count == 4
    }
}

// MARK: - 源存储（持久化 Documents/sources.json）

@MainActor
final class SourceStore: ObservableObject {
    static let shared = SourceStore()

    /// 自动刷新节流：上次成功刷新（或上次尝试）在此间隔内，
    /// 进列表 / 进详情都不重复拉取；手动下拉 / 点刷新不受此限。
    /// 与 GitHub release 缓存 TTL（15 分钟）保持一致。
    nonisolated static let autoRefreshInterval: TimeInterval = 15 * 60

    @Published private(set) var sources: [SoftwareSource] = []
    /// 正在刷新的源 id（自动 / 手动统一登记，列表与详情共用转圈状态，
    /// 也用于同一源并发刷新去重）。
    @Published private(set) var refreshingIDs: Set<String> = []
    /// 最近一次刷新尝试时间（内存态）：失败时 lastRefreshedAt 不更新，
    /// 靠它节流，避免进一次页面就重试一次坏源；重启后允许再试一次。
    private var lastAttemptAt: [String: Date] = [:]
    /// 列表自动刷新整批进行中标记，防 onAppear / 切段重复触发并发整批。
    private var isAutoRefreshingBatch = false

    /// 是否已过期到需要自动刷新（纯函数，便于单测）。
    /// 从未刷新且从未尝试视为过期；未来时间（时钟偏差）不触发。
    nonisolated static func isStaleForAutoRefresh(
        lastRefreshedAt: Date?,
        lastAttemptAt: Date?,
        now: Date = Date(),
        interval: TimeInterval = autoRefreshInterval
    ) -> Bool {
        let reference = [lastRefreshedAt, lastAttemptAt]
            .compactMap { $0 }
            .max()
        guard let reference else { return true }
        return now.timeIntervalSince(reference) >= interval
    }

    private init() {
        sources = Self.load()
    }

    func source(url: String) -> SoftwareSource? {
        let targetID = (SourceLink.unwrap(url) ?? url).lowercased()
        return sources.first { $0.id == targetID }
    }

    func app(sourceURL: String, key: String) -> SourceApp? {
        source(url: sourceURL)?.apps.first { $0.key == key }
    }

    func contains(url: String) -> Bool {
        source(url: url) != nil
    }

    /// 添加源；同 id（同地址）覆盖已有条目。
    /// 添加后触发推送源收藏/监控迁移跟随（v1.3.5）。
    func add(_ source: SoftwareSource) {
        if let index = sources.firstIndex(where: { $0.id == source.id }) {
            sources[index] = source
        } else {
            sources.append(source)
        }
        persist()
        LibraryStore.shared.migrateTrackedToCustomSource(source)
    }

    func remove(_ source: SoftwareSource) {
        sources.removeAll { $0.id == source.id }
        persist()
    }

    func setEnabled(_ source: SoftwareSource, _ enabled: Bool) {
        guard let index = sources.firstIndex(where: { $0.id == source.id }) else { return }
        sources[index].isEnabled = enabled
        persist()
    }

    /// 源级下载镜像开关（v1.2.0）。
    func setUseMirror(_ source: SoftwareSource, _ useMirror: Bool) {
        guard let index = sources.firstIndex(where: { $0.id == source.id }) else { return }
        sources[index].useMirror = useMirror
        persist()
    }

    /// 刷新单个源；失败保留缓存 apps，仅写 lastError 并落盘。
    /// 同一源已在刷新中时直接返回（自动 / 手动并发去重）。
    func refresh(_ source: SoftwareSource) async {
        guard !refreshingIDs.contains(source.id) else { return }
        refreshingIDs.insert(source.id)
        lastAttemptAt[source.id] = Date()
        defer { refreshingIDs.remove(source.id) }
        let current = sources.first { $0.id == source.id } ?? source
        do {
            var updated = try await SourceService.refreshed(current)
            // 刷新期间被删除则丢弃结果，不把已删源写回；
            // 期间改的启用 / 镜像开关以最新本地值为准，不被旧快照覆盖。
            guard let index = sources.firstIndex(where: { $0.id == updated.id })
            else { return }
            updated.isEnabled = sources[index].isEnabled
            updated.useMirror = sources[index].useMirror
            sources[index] = updated
        } catch {
            guard let index = sources.firstIndex(where: { $0.id == current.id })
            else { return }
            sources[index].lastError = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
        }
        persist()
    }

    /// 顺序刷新全部启用源（手动下拉专用，不受自动节流限制）。
    func refreshAllEnabled() async {
        let enabled = sources.filter { $0.isEnabled }
        for source in enabled {
            await refresh(source)
        }
    }

    /// 进自定义源列表时自动刷新：只刷已启用且已过期的源，
    /// 顺序执行避免并发打源站；未过期 / 停用源不发请求。
    func autoRefreshStaleEnabled() async {
        guard !isAutoRefreshingBatch else { return }
        isAutoRefreshingBatch = true
        defer { isAutoRefreshingBatch = false }
        let stale = sources.filter { source in
            source.isEnabled
                && !refreshingIDs.contains(source.id)
                && Self.isStaleForAutoRefresh(
                    lastRefreshedAt: source.lastRefreshedAt,
                    lastAttemptAt: lastAttemptAt[source.id])
        }
        for source in stale {
            await refresh(source)
        }
    }

    /// 进源详情时自动刷新单个源：用户已明确打开该源，
    /// 停用源也刷（停用只停监控，不挡浏览时更新）；
    /// 未添加的临时快照不在 store 里，调用方不要走这里。
    func autoRefreshIfStale(_ source: SoftwareSource) async {
        guard let current = sources.first(where: { $0.id == source.id }),
              !refreshingIDs.contains(current.id),
              Self.isStaleForAutoRefresh(
                lastRefreshedAt: current.lastRefreshedAt,
                lastAttemptAt: lastAttemptAt[current.id])
        else { return }
        await refresh(current)
    }

    func exportSources() -> [SoftwareSource] {
        sources
    }

    /// 按 id 合并导入，同 id 覆盖；导入后同样迁移收藏/监控跟随。
    func importSources(_ incoming: [SoftwareSource]) {
        for source in incoming {
            if let index = sources.firstIndex(where: { $0.id == source.id }) {
                sources[index] = source
            } else {
                sources.append(source)
            }
        }
        persist()
        for source in incoming {
            LibraryStore.shared.migrateTrackedToCustomSource(source)
        }
    }

    /// 挂载「我的在线源」（v1.5.9）：按地址去重加入自定义源列表，
    /// 链接变更时移除旧地址挂载。不做收藏/监控迁移，避免源内应用
    /// 反向改写监控条目形成反馈环；挂载后异步刷新填充应用列表，
    /// 刷新失败保留空列表与 lastError，列表页自动刷新会再试。
    func mountOnlineSource(urlString: String, previousURLString: String?) {
        if let previousURLString,
           previousURLString.lowercased() != urlString.lowercased() {
            sources.removeAll { $0.id == previousURLString.lowercased() }
        }
        let mounted = SoftwareSource(
            url: urlString,
            name: "Getipa 监控项目（我的在线源）",
            kind: .json,
            subtitle: "由 Getipa 在线订阅生成",
            tintColor: "#7C3AED",
            isEnabled: true)
        if let index = sources.firstIndex(where: { $0.id == mounted.id }) {
            // 保留已刷新的应用缓存，只更新名称/副标题标记。
            sources[index].name = mounted.name
            sources[index].subtitle = mounted.subtitle
            sources[index].isEnabled = true
        } else {
            sources.append(mounted)
        }
        persist()
        if let current = sources.first(where: { $0.id == mounted.id }) {
            Task { await refresh(current) }
        }
    }

    /// 停用在线源时移除挂载（只删本地源列表条目，不动远程托管）。
    func removeOnlineSource(urlString: String) {
        sources.removeAll { $0.id == urlString.lowercased() }
        persist()
    }

    /// 全覆盖导入（v1.5.8）：整体替换软件源列表，同 id 只留第一条，
    /// 空数组即清空。不做收藏/监控迁移——全覆盖的监控条目同出自
    /// 同一份备份、与源列表本就一致，迁移反而可能把内存旧状态写回。
    func replaceSources(_ incoming: [SoftwareSource]) {
        var seen = Set<String>()
        sources = incoming.filter { seen.insert($0.id).inserted }
        persist()
    }

    // MARK: 持久化

    private static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sources.json")
    }

    private static func load() -> [SoftwareSource] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([SoftwareSource].self, from: data) else {
            return []
        }
        var seen = Set<String>()
        return decoded.filter { seen.insert($0.id).inserted }
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(sources) else { return }
        try? data.write(to: Self.fileURL, options: [.atomic])
    }
}
