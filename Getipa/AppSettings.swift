import Foundation

/// 全局设置。Token 存 Keychain，其余存 UserDefaults。
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    /// 旧全局开关（v1.3.1 起语义收窄为「新监控项目的默认通道」）：
    /// 商店筛选/搜索/详情/自更新下载仍按它决定是否含预发布，
    /// 更新检查改按每个 TrackedItem.channel 过滤。
    /// 与 defaultChannel 双向同步：开 = 默认 Beta，关 = 默认稳定；
    /// 已单独设为 Nightly 的默认通道不会被「开」降回 Beta。
    /// 设置页文案仍是「包含预发布版本」（SettingsView 不在本子任务范围，
    /// 后续改名为「默认发布通道」时只需换 UI 绑定到 defaultChannel）。
    @Published var includePrerelease: Bool {
        didSet {
            UserDefaults.standard.set(includePrerelease, forKey: "includePrerelease")
            if includePrerelease {
                if defaultChannel == .stable { defaultChannel = .beta }
            } else if defaultChannel != .stable {
                defaultChannel = .stable
            }
        }
    }
    /// 新建监控项目（下载/收藏/转入 LCSign）的默认发布通道（v1.3.1）。
    /// 旧设置 includePrerelease 开启的用户首次升级时迁移为 beta，
    /// 与存量条目的一次性迁移（LibraryStore）保持一致。
    @Published var defaultChannel: ReleaseChannel {
        didSet {
            UserDefaults.standard.set(defaultChannel.rawValue,
                                      forKey: "defaultReleaseChannel")
            let include = defaultChannel != .stable
            if includePrerelease != include { includePrerelease = include }
        }
    }
    @Published var mirrorEnabled: Bool {
        didSet { UserDefaults.standard.set(mirrorEnabled, forKey: "mirrorEnabled") }
    }
    @Published var mirrorPrefix: String {
        didSet { UserDefaults.standard.set(mirrorPrefix, forKey: "mirrorPrefix") }
    }
    /// 展示加速（v1.3.5）：首页展示类 GitHub 链接（推荐/推送源列表、
    /// 热门池、图标）默认套镜像加载、失败回退直连，解决首装直连
    /// 加载慢/空白。默认开，可在设置关闭；IPA 下载不受此开关影响。
    @Published var displayMirrorEnabled: Bool {
        didSet { UserDefaults.standard.set(displayMirrorEnabled,
                                           forKey: "displayMirrorEnabled") }
    }
    /// 热门精选每页显示条数（3~10，默认 3）。
    @Published var hotPageSize: Int {
        didSet {
            let clamped = min(10, max(3, hotPageSize))
            if clamped != hotPageSize { hotPageSize = clamped; return }
            UserDefaults.standard.set(hotPageSize, forKey: "hotPageSize")
        }
    }
    /// 下载完成提醒（本地通知 + 前台弹窗），默认开，用户可在设置关闭。
    @Published var downloadCompleteAlertEnabled: Bool {
        didSet { UserDefaults.standard.set(downloadCompleteAlertEnabled,
                                           forKey: "downloadCompleteAlertEnabled") }
    }
    /// 通知分类开关（v1.4.7，默认全开保持原行为）。
    @Published var notifyUpdateEnabled: Bool {
        didSet { UserDefaults.standard.set(notifyUpdateEnabled, forKey: "notifyUpdateEnabled") }
    }
    @Published var notifyShortcutCardEnabled: Bool {
        didSet { UserDefaults.standard.set(notifyShortcutCardEnabled, forKey: "notifyShortcutCardEnabled") }
    }
    @Published var notifyNoUpdateEnabled: Bool {
        didSet { UserDefaults.standard.set(notifyNoUpdateEnabled, forKey: "notifyNoUpdateEnabled") }
    }
    /// 界面语言（v1.5.7）：system 跟随系统 / zh-Hans / zh-Hant / en。
    /// L10n 直接读同一 UserDefaults key；此处 @Published 供界面切换时重建。
    @Published var appLanguage: String {
        didSet { UserDefaults.standard.set(appLanguage, forKey: "appLanguage") }
    }
    /// 当前 tab（0 商店 1 搜索 2 已下载 3 更新 4 设置），供限额提示等直达设置页。
    @Published var selectedTab = 0
    /// 仅用于界面显示「已设置/未设置」，不回显完整 Token。
    @Published private(set) var hasToken: Bool

    private init() {
        let savedIncludePrerelease =
            UserDefaults.standard.bool(forKey: "includePrerelease")
        if let savedChannel = UserDefaults.standard.string(forKey: "defaultReleaseChannel")
            .flatMap(ReleaseChannel.init(rawValue:)) {
            defaultChannel = savedChannel
            // 两处存储不一致时以 defaultChannel 为准并回写同步。
            let include = savedChannel != .stable
            includePrerelease = include
            if include != savedIncludePrerelease {
                UserDefaults.standard.set(include, forKey: "includePrerelease")
            }
        } else {
            // 首次升级到 v1.3.1：旧开关开 → 新项目默认 Beta，关 → 稳定。
            includePrerelease = savedIncludePrerelease
            let channel: ReleaseChannel = savedIncludePrerelease ? .beta : .stable
            defaultChannel = channel
            UserDefaults.standard.set(channel.rawValue,
                                      forKey: "defaultReleaseChannel")
        }
        mirrorEnabled = UserDefaults.standard.bool(forKey: "mirrorEnabled")
        mirrorPrefix = UserDefaults.standard.string(forKey: "mirrorPrefix") ?? ""
        displayMirrorEnabled =
            UserDefaults.standard.object(forKey: "displayMirrorEnabled") as? Bool ?? true
        let savedPageSize = UserDefaults.standard.integer(forKey: "hotPageSize")
        hotPageSize = savedPageSize == 0 ? 3 : min(10, max(3, savedPageSize))
        // 默认开：未保存过时 object(forKey:) 为 nil，按 true 处理。
        downloadCompleteAlertEnabled =
            UserDefaults.standard.object(forKey: "downloadCompleteAlertEnabled") as? Bool ?? true
        notifyUpdateEnabled = UserDefaults.standard.object(forKey: "notifyUpdateEnabled") as? Bool ?? true
        notifyShortcutCardEnabled = UserDefaults.standard.object(forKey: "notifyShortcutCardEnabled") as? Bool ?? true
        notifyNoUpdateEnabled = UserDefaults.standard.object(forKey: "notifyNoUpdateEnabled") as? Bool ?? true
        appLanguage = UserDefaults.standard.string(forKey: "appLanguage") ?? "system"
        hasToken = KeychainStore.loadToken() != nil
    }

    var token: String? { KeychainStore.loadToken() }

    func saveToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            KeychainStore.deleteToken()
            hasToken = false
        } else {
            KeychainStore.saveToken(trimmed)
            hasToken = true
        }
    }

    func deleteToken() {
        KeychainStore.deleteToken()
        hasToken = false
    }

    /// 镜像是否真正生效（开关开且前缀非空）。下载模块据此决定：
    /// 镜像模式强制单连接，避免镜像站单 IP 并发限流（见 DownloadManager）。
    var isMirrorActive: Bool {
        mirrorEnabled && !mirrorPrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 给下载直链 / LCSign import 的 url 套镜像（如果开启）。
    func mirrored(_ urlString: String) -> String {
        MirrorApplier.apply(prefix: mirrorPrefix, enabled: mirrorEnabled, to: urlString)
    }

    /// 镜像前缀是否已填写（源级镜像开关据此判断能否生效）。
    var hasMirrorPrefix: Bool {
        !mirrorPrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 不看全局开关、只要填了前缀就套镜像（源级「下载走镜像」用，
    /// 域名过滤由 SourceMirror 负责）。
    func mirroredWithPrefix(_ urlString: String) -> String {
        MirrorApplier.apply(prefix: mirrorPrefix, enabled: true, to: urlString)
    }
}

/// 展示加速（v1.3.5）：只改写 GitHub 展示类链接（github.com /
/// *.github.com / raw.githubusercontent.com / *.githubusercontent.com），
/// 优先镜像、失败回退直连。非 GitHub 链接与已套前缀的链接原样。
/// 前缀取用户填写的镜像前缀，未填时用内置第一条。
/// 非主 actor 上下文（网络拉取）也可直接调用：开关与前缀读 UserDefaults。
enum DisplayMirror {
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "displayMirrorEnabled") as? Bool ?? true
    }

    static var prefix: String {
        let custom = (UserDefaults.standard.string(forKey: "mirrorPrefix") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? MirrorExamples.prefixes[0] : custom
    }

    static func isGitHubDisplayHost(_ urlString: String) -> Bool {
        let host = URL(string: urlString)?.host?.lowercased() ?? ""
        return host == "github.com" || host.hasSuffix(".github.com")
            || host == "raw.githubusercontent.com"
            || host.hasSuffix(".githubusercontent.com")
    }

    /// 候选地址：镜像在前、直连兜底；不适用时只有原地址。
    static func candidates(for urlString: String) -> [String] {
        guard isEnabled, isGitHubDisplayHost(urlString) else { return [urlString] }
        let mirrored = MirrorApplier.apply(prefix: prefix, enabled: true, to: urlString)
        return mirrored == urlString ? [urlString] : [mirrored, urlString]
    }

    /// 按候选顺序拉取，任一成功（HTTP 200）即返回；全失败抛最后一个错误。
    /// cacheBust（v1.3.6）：推荐/推送源/桌宠清单等远程列表加时间戳
    /// 查询 + no-cache 头，绕镜像/CDN 旧缓存，推送后刷新即见。
    static func data(from urlString: String,
                     timeout: TimeInterval = 12,
                     cacheBust: Bool = false) async throws -> Data {
        var lastError: Error = URLError(.badURL)
        for candidate in candidates(for: urlString) {
            let candidate = cacheBust ? Self.busted(candidate) : candidate
            guard let url = URL(string: candidate) else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = timeout
            request.cachePolicy = .reloadIgnoringLocalCacheData
            if cacheBust {
                request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                request.setValue("no-cache", forHTTPHeaderField: "Pragma")
            }
            request.setValue("Getipa/1.5.7 (iOS)", forHTTPHeaderField: "User-Agent")
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                    return data
                }
                lastError = URLError(.badServerResponse)
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private static func busted(_ urlString: String) -> String {
        let stamp = Int(Date().timeIntervalSince1970)
        return urlString + (urlString.contains("?") ? "&" : "?") + "_t=\(stamp)"
    }
}

/// 自带可选下载镜像前缀示例（设置页点选自动填入）。
/// 约定：每次发版前必须用真实 Release 资产逐条实测可用性，失效的更换为新的可用前缀。
/// 最近实测：2026-12-21，gh-proxy.net 返回错误页已替换为 gh.noki.icu（206、哈希一致）；2026-12-16，gh-proxy.com / gh-proxy.org 正常（206、内容与直连一致），
/// ghfast.top 连接失败已替换为 gh.noki.icu（206、内容一致）；
/// 2026-12-13 并行分块实测发现镜像站普遍限制单 IP 并发（gh-proxy.com 并行时
/// 有块卡死、gh-proxy.org 直接 429 限流），故镜像模式强制单连接下载。
enum MirrorExamples {
    static let prefixes: [String] = [
        "https://gh-proxy.com/",
        "https://gh.noki.icu/",
        "https://gh-proxy.org/",
    ]
}

// MARK: - 镜像测速

/// 单个镜像前缀的测速结果（设置页逐行展示）。
struct MirrorSpeedResult: Identifiable {
    enum Status {
        case pending
        case testing
        case success(milliseconds: Int)
        case failure(String)
    }

    let prefix: String
    /// 是否为用户当前自定义前缀（非内置示例）。
    let isCustom: Bool
    var status: Status = .pending

    var id: String { prefix }

    var successMilliseconds: Int? {
        if case .success(let ms) = status { return ms }
        return nil
    }
}

/// 镜像测速：对固定 Release 资产发小 Range 请求计时，只测速、不改下载逻辑。
/// 测速不自动改设置，用户在设置页点「使用」/「一键使用最快镜像」才填入并开启，
/// 避免测速顺手把下载路由切到用户没确认过的镜像。
enum MirrorSpeedTester {
    /// 固定测速目标：Getipa 自身最新 Release 的 IPA 资产（latest/download 跳转）。
    /// 资产名与发版约定一致（Getipa-unsigned.ipa）；若以后改名，这里必须同步，
    /// 否则所有镜像都会测出 HTTP 404（界面会如实显示状态码，便于分辨）。
    static let testAssetURLString =
        "https://github.com/sngxpro3/Getipa/releases/latest/download/Getipa-unsigned.ipa"
    /// 只取前 64KB：足够分辨镜像快慢，又不真下载整个 IPA。
    static let rangeByteCount = 65_536
    static let timeout: TimeInterval = 8

    /// 候选前缀：3 个内置示例 + 当前自定义前缀（非空且与内置不重复时追加）。
    static func candidates(currentPrefix: String) -> [MirrorSpeedResult] {
        var results = MirrorExamples.prefixes.map {
            MirrorSpeedResult(prefix: $0, isCustom: false)
        }
        let custom = currentPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty, !MirrorExamples.prefixes.contains(custom) {
            results.append(MirrorSpeedResult(prefix: custom, isCustom: true))
        }
        return results
    }

    /// 测单个前缀：前缀 + 固定资产 URL（与真实下载同一拼接规则 MirrorApplier），
    /// Range 请求前 64KB，8 秒超时。成功要求 HTTP 200/206 且内容以 ZIP 头
    /// （IPA 本质是 zip）开头，挡住镜像错误页/落地页冒充成功。
    /// 服务器忽略 Range 返回整包时也会读完（Getipa IPA 约 1MB，可接受），
    /// 耗时口径对各镜像一致。
    static func measure(prefix: String) async -> MirrorSpeedResult.Status {
        let urlString = MirrorApplier.apply(prefix: prefix, enabled: true,
                                            to: testAssetURLString)
        guard let url = URL(string: urlString),
              url.scheme == "http" || url.scheme == "https" else {
            return .failure("前缀格式无效")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("bytes=0-\(rangeByteCount - 1)", forHTTPHeaderField: "Range")
        request.setValue("Getipa mirror speed test", forHTTPHeaderField: "User-Agent")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let start = Date()
        do {
            let (data, response) = try await session.data(for: request)
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            guard let http = response as? HTTPURLResponse else {
                return .failure("无 HTTP 响应")
            }
            guard http.statusCode == 200 || http.statusCode == 206 else {
                return .failure("HTTP \(http.statusCode)")
            }
            guard data.count >= 4, data.prefix(2) == Data("PK".utf8) else {
                return .failure("返回内容不是 IPA（可能是镜像错误页）")
            }
            return .success(milliseconds: elapsed)
        } catch is CancellationError {
            return .failure("已取消")
        } catch let error as URLError {
            switch error.code {
            case .timedOut:
                return .failure("超时（>\(Int(timeout)) 秒）")
            case .cancelled:
                return .failure("已取消")
            default:
                return .failure(error.localizedDescription)
            }
        } catch {
            return .failure(error.localizedDescription)
        }
    }
}

// MARK: - 备份导出 / 导入

/// 备份文件格式（JSON，version=2；导入兼容 version=1）：
/// 收藏/监控条目（TrackedItem，含 isFavorite/isPaused 与软件源字段）、
/// 软件源列表（SoftwareSource，v2 新增，v1 备份缺失按空处理）、屏蔽列表
/// （id -> 仓库全名）、搜索历史（StoreItem 快照）、主要设置。
/// 明确不导出 GitHub Token（钥匙串内容永不进备份），也不导出已下载的
/// IPA 文件本身与下载记录（换机后重新下载即可，监控条目会带过去）。
struct GetipaBackup: Codable {
    static let currentVersion = 2
    /// 导入 sanity 上限：正常使用远达不到，挡住误选的超大/无关 JSON。
    static let maxTrackedItems = 5_000
    static let maxBlockedRepos = 10_000
    static let maxSearchHistory = 100
    static let maxSoftwareSources = 500
    static let maxFileBytes = 20_000_000

    var version: Int
    var exportedAt: Date?
    /// 导出时的 App 版本，仅供人看，不参与导入校验。
    var appVersion: String?
    var trackedItems: [TrackedItem]
    /// 软件源（v2 新增；解码缺失默认空，兼容 v1 备份导入）。
    var softwareSources: [SoftwareSource] = []
    var blockedRepos: [String: String]
    var searchHistory: [StoreItem]
    var settings: Settings

    /// 主要设置。导入时字段缺失（nil）表示不覆盖该项，方便手工裁剪备份。
    struct Settings: Codable {
        var mirrorEnabled: Bool?
        var mirrorPrefix: String?
        var hotPageSize: Int?
        var includePrerelease: Bool?
        /// 默认发布通道（v1.3.1 新增，ReleaseChannel 原始值；
        /// 旧备份缺失为 nil，导入时按 includePrerelease 推导，
        /// 且旧备份的存量条目按 beta 迁移，见 BackupManager.apply）。
        var defaultChannel: String?
        var downloadCompleteAlertEnabled: Bool?
    }
}

extension GetipaBackup {
    private enum CodingKeys: String, CodingKey {
        case version, exportedAt, appVersion
        case trackedItems, softwareSources, blockedRepos, searchHistory, settings
    }

    /// version 必填（校验是不是 Getipa 备份），其余缺失按空处理，
    /// 未知字段（含误塞的 token 等）一律忽略，永不导入。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        exportedAt = try container.decodeIfPresent(Date.self, forKey: .exportedAt)
        appVersion = try container.decodeIfPresent(String.self, forKey: .appVersion)
        trackedItems = try container.decodeIfPresent(
            [TrackedItem].self, forKey: .trackedItems) ?? []
        softwareSources = try container.decodeIfPresent(
            [SoftwareSource].self, forKey: .softwareSources) ?? []
        blockedRepos = try container.decodeIfPresent(
            [String: String].self, forKey: .blockedRepos) ?? [:]
        searchHistory = try container.decodeIfPresent(
            [StoreItem].self, forKey: .searchHistory) ?? []
        settings = try container.decodeIfPresent(
            Settings.self, forKey: .settings) ?? Settings()
    }
}

enum BackupError: LocalizedError {
    case fileTooLarge
    case notABackup
    case unsupportedVersion(Int)
    case tooManyItems
    case invalidMirrorPrefix
    case corruptLocalData(String)
    case updateCheckRunning
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .fileTooLarge:
            return "文件过大，不像 Getipa 备份，已取消导入。"
        case .notABackup:
            return "无法识别这个文件：不是 Getipa 导出的备份 JSON（或文件已损坏）。"
        case .unsupportedVersion(let version):
            return "备份格式版本为 \(version)，当前 Getipa 只支持版本 1~\(GetipaBackup.currentVersion)，请升级 App 后再导入。"
        case .tooManyItems:
            return "备份条目数量异常，已取消导入。"
        case .invalidMirrorPrefix:
            return "备份里的镜像前缀不是 http(s) 链接，已取消导入。"
        case .corruptLocalData(let name):
            return "本地\(name)数据已损坏，无法生成完整备份，已取消导出，避免导出一份缺数据的备份。"
        case .updateCheckRunning:
            return "正在检查更新，请等检查结束后再导入，避免导入结果被检查结果覆盖。"
        case .writeFailed(let detail):
            return "写入失败：\(detail)"
        }
    }
}

/// 备份的组装 / 解析 / 合并恢复。
///
/// 持久化格式（与各 Store 现有实现保持一致，改那边时这里要同步）：
/// - 监控条目：Documents/tracked.json，[TrackedItem]，ISO8601 日期
///   （LibraryStore 私有 persistTracked，无公开的批量合并/重载 API）；
/// - 搜索历史：Documents/search-history.json，[StoreItem]，ISO8601 日期，
///   新在前、上限 100（SearchViewModel 私有 persistHistory，无共享实例）；
/// - 屏蔽列表：UserDefaults "hotBlockedRepos" [id: 全名]，
///   走 HotBlockStore 现有公开 API（loadAll/block），商店页出现时会刷新；
/// - 设置：走 AppSettings 公开属性赋值，didSet 自动持久化并即时生效。
///
/// 软件源走 SourceStore.importSources 内存合并，即时生效；
/// 因 LibraryStore / SearchViewModel 没有重载入口，导入的监控与历史是
/// 直接合并写回上述文件，内存里的旧状态要重启 App 才刷新；重启前若先
/// 下载/收藏/搜索，旧内存状态落盘会覆盖导入结果，界面文案已明确提醒
/// 导入后立即重启。
@MainActor
enum BackupManager {
    private static var trackedFileURL: URL {
        LibraryStore.documentsDirectory.appendingPathComponent("tracked.json")
    }
    private static var searchHistoryFileURL: URL {
        LibraryStore.documentsDirectory.appendingPathComponent("search-history.json")
    }

    private static func makeEncoder(pretty: Bool) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// 读本地持久化数组：文件不存在返回 nil（按空处理）；
    /// 文件存在但解不出返回 .corrupt，调用方决定拒绝还是降级。
    private enum LocalLoad<T> {
        case missing
        case loaded(T)
        case corrupt
    }

    private static func loadLocal<T: Decodable>(_ type: T.Type, from url: URL) -> LocalLoad<T> {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url),
              let value = try? makeDecoder().decode(T.self, from: data) else {
            return .corrupt
        }
        return .loaded(value)
    }

    // MARK: 导出

    /// 组装当前备份。监控/历史优先读持久化文件（每次变更都会落盘，
    /// 且包含「已导入但未重启」的合并结果），文件缺失时监控退回内存快照；
    /// 文件损坏则拒绝导出，不静默丢数据。
    static func makeBackup(settings: AppSettings, library: LibraryStore) throws -> GetipaBackup {
        let tracked: [TrackedItem]
        switch loadLocal([TrackedItem].self, from: trackedFileURL) {
        case .loaded(let items): tracked = items
        case .missing: tracked = library.tracked
        case .corrupt: throw BackupError.corruptLocalData("监控")
        }
        let history: [StoreItem]
        switch loadLocal([StoreItem].self, from: searchHistoryFileURL) {
        case .loaded(let items): history = items
        case .missing: history = []
        case .corrupt: throw BackupError.corruptLocalData("搜索历史")
        }
        return GetipaBackup(
            version: GetipaBackup.currentVersion,
            exportedAt: Date(),
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
            trackedItems: tracked,
            softwareSources: SourceStore.shared.exportSources(),
            blockedRepos: HotBlockStore.loadAll(),
            searchHistory: history,
            settings: GetipaBackup.Settings(
                mirrorEnabled: settings.mirrorEnabled,
                mirrorPrefix: settings.mirrorPrefix,
                hotPageSize: settings.hotPageSize,
                includePrerelease: settings.includePrerelease,
                defaultChannel: settings.defaultChannel.rawValue,
                downloadCompleteAlertEnabled: settings.downloadCompleteAlertEnabled))
    }

    /// 写临时 JSON 文件供分享页保存，文件名带导出时间。
    static func exportToTempFile(settings: AppSettings, library: LibraryStore) throws -> URL {
        let backup = try makeBackup(settings: settings, library: library)
        let data: Data
        do {
            data = try makeEncoder(pretty: true).encode(backup)
        } catch {
            throw BackupError.writeFailed(error.localizedDescription)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Getipa-backup-\(formatter.string(from: Date())).json")
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw BackupError.writeFailed(error.localizedDescription)
        }
        return url
    }

    // MARK: 导入

    /// 解析并校验备份数据（不落盘）：格式、版本号、条目上限、镜像前缀。
    static func parse(data: Data) throws -> GetipaBackup {
        guard data.count <= GetipaBackup.maxFileBytes else {
            throw BackupError.fileTooLarge
        }
        let backup: GetipaBackup
        do {
            backup = try makeDecoder().decode(GetipaBackup.self, from: data)
        } catch {
            throw BackupError.notABackup
        }
        // 接受 v1（无软件源字段）与 v2；更高版本拒绝，提示升级 App。
        guard backup.version >= 1,
              backup.version <= GetipaBackup.currentVersion else {
            throw BackupError.unsupportedVersion(backup.version)
        }
        guard backup.trackedItems.count <= GetipaBackup.maxTrackedItems,
              backup.softwareSources.count <= GetipaBackup.maxSoftwareSources,
              backup.blockedRepos.count <= GetipaBackup.maxBlockedRepos,
              backup.searchHistory.count <= GetipaBackup.maxSearchHistory * 10 else {
            throw BackupError.tooManyItems
        }
        if let prefix = backup.settings.mirrorPrefix?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !prefix.isEmpty,
           !prefix.hasPrefix("http://"), !prefix.hasPrefix("https://") {
            throw BackupError.invalidMirrorPrefix
        }
        return backup
    }

    /// 合并恢复，返回给用户看的结果摘要（不含重启提醒，界面负责拼接）。
    /// 合并策略：条目按 id 合并、导入覆盖同 id；设置字段覆盖（缺失不覆盖）。
    /// Getipa 自身监控条目是锁定的（已知版本跟随当前 App、不可暂停），
    /// 导入不覆盖它，避免旧备份把自身版本打回去或暂停掉。
    static func apply(_ backup: GetipaBackup,
                      settings: AppSettings,
                      library: LibraryStore) throws -> String {
        guard !library.isCheckingUpdates else {
            throw BackupError.updateCheckRunning
        }

        // 1) 监控条目：以持久化文件为合并基底（重复导入可累积），
        //    文件缺失/损坏时退回内存快照。
        var mergedTracked: [TrackedItem]
        switch loadLocal([TrackedItem].self, from: trackedFileURL) {
        case .loaded(let items): mergedTracked = items
        case .missing, .corrupt: mergedTracked = library.tracked
        }
        var trackedIndexByID: [String: Int] = [:]
        for (index, item) in mergedTracked.enumerated() {
            trackedIndexByID[item.id] = index
        }
        var importedTrackedCount = 0
        for item in backup.trackedItems
        where !item.owner.isEmpty && !item.repo.isEmpty {
            if item.isSelf, trackedIndexByID[item.id] != nil {
                continue
            }
            var item = item
            if item.isSelf { item.isPaused = false }
            // 通道迁移：v1.3.1 之前的备份没有 defaultChannel 字段，
            // 条目 channel 解码默认 stable；若旧全局开关开着，旧行为是
            // 全部项目都含预发布，导入时把 GitHub 条目迁为 beta 还原。
            // 新备份必带 defaultChannel，条目的显式通道原样保留。
            if backup.settings.defaultChannel == nil,
               backup.settings.includePrerelease == true,
               !item.isSourceItem {
                item.channel = .beta
            }
            if let index = trackedIndexByID[item.id] {
                mergedTracked[index] = item
            } else {
                trackedIndexByID[item.id] = mergedTracked.count
                mergedTracked.append(item)
            }
            importedTrackedCount += 1
        }

        // 2) 搜索历史：导入的排前面（保持其新旧顺序、内部去重），
        //    本地独有的接在后面，整体截到上限 100，与搜索页规则一致。
        var existingHistory: [StoreItem] = []
        var historyWasCorrupt = false
        switch loadLocal([StoreItem].self, from: searchHistoryFileURL) {
        case .loaded(let items): existingHistory = items
        case .missing: existingHistory = []
        case .corrupt:
            // 本地历史本就读不出来，导入相当于修复它，摘要里说明。
            existingHistory = []
            historyWasCorrupt = true
        }
        var seenHistoryIDs = Set<String>()
        var mergedHistory: [StoreItem] = []
        for item in backup.searchHistory
        where !item.repo.fullName.isEmpty && !seenHistoryIDs.contains(item.id) {
            seenHistoryIDs.insert(item.id)
            mergedHistory.append(item)
        }
        let importedHistoryCount = mergedHistory.count
        for item in existingHistory where !seenHistoryIDs.contains(item.id) {
            seenHistoryIDs.insert(item.id)
            mergedHistory.append(item)
        }
        mergedHistory = Array(mergedHistory.prefix(GetipaBackup.maxSearchHistory))

        // 3) 先把两份文件都编码好再落盘，尽量避免写一半失败。
        let trackedData: Data
        let historyData: Data
        do {
            trackedData = try makeEncoder(pretty: true).encode(mergedTracked)
            historyData = try makeEncoder(pretty: false).encode(mergedHistory)
        } catch {
            throw BackupError.writeFailed(error.localizedDescription)
        }
        do {
            try trackedData.write(to: trackedFileURL, options: .atomic)
            try historyData.write(to: searchHistoryFileURL, options: .atomic)
        } catch {
            throw BackupError.writeFailed(error.localizedDescription)
        }

        // 4) 屏蔽列表：走现有公开 API 逐条合并（同 id 覆盖全名）。
        var importedBlockedCount = 0
        for (id, fullName) in backup.blockedRepos
        where !id.isEmpty && !fullName.isEmpty {
            HotBlockStore.block(id: id, fullName: fullName)
            importedBlockedCount += 1
        }

        // 5) 设置：字段覆盖，赋值即持久化并即时生效；
        //    hotPageSize 的 3~10 钳制由 AppSettings.didSet 负责。
        let imported = backup.settings
        if let value = imported.mirrorEnabled { settings.mirrorEnabled = value }
        if let value = imported.mirrorPrefix { settings.mirrorPrefix = value }
        if let value = imported.hotPageSize { settings.hotPageSize = value }
        // 默认通道优先：新备份带 defaultChannel 时以它为准
        // （赋值自动同步 includePrerelease）；旧备份只有开关时按开关推导。
        if let raw = imported.defaultChannel,
           let channel = ReleaseChannel(rawValue: raw) {
            settings.defaultChannel = channel
        } else if let value = imported.includePrerelease {
            settings.includePrerelease = value
        }
        if let value = imported.downloadCompleteAlertEnabled {
            settings.downloadCompleteAlertEnabled = value
        }

        // 6) 软件源：走 SourceStore 内存合并（按 id 覆盖）并落盘，即时生效，
        //    不需要等重启（与监控/搜索历史的写文件模式不同）。
        let validSources = backup.softwareSources.filter {
            !$0.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if !validSources.isEmpty {
            SourceStore.shared.importSources(validSources)
        }

        var summary = "已合并恢复：监控/收藏 \(importedTrackedCount) 条、"
            + "软件源 \(validSources.count) 个（已即时生效）、"
            + "屏蔽 \(importedBlockedCount) 条、搜索历史 \(importedHistoryCount) 条，"
            + "设置已覆盖（GitHub Token 不在备份内，未受影响）。"
        if historyWasCorrupt {
            summary += "本地搜索历史原已损坏，已用导入内容修复。"
        }
        return summary
    }
}
