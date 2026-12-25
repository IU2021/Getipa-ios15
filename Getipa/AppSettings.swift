import Foundation
import CryptoKit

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
            request.setValue("Getipa/1.5.9 (iOS)", forHTTPHeaderField: "User-Agent")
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

/// 备份文件格式（JSON，version=3；导入兼容 version=1/2）：
/// 收藏/监控条目（TrackedItem，含 isFavorite/isPaused 与软件源字段）、
/// 软件源列表（SoftwareSource，v2 新增，v1 备份缺失按空处理）、屏蔽列表
/// （id -> 仓库全名）、搜索历史（StoreItem 快照）、主要设置
/// （v3 补齐展示加速、通知分类开关与界面语言）。
/// 明确不导出 GitHub Token（钥匙串内容永不进备份），也不导出已下载的
/// IPA 文件本身与下载记录（换机后重新下载即可，监控条目会带过去）。
struct GetipaBackup: Codable {
    static let currentVersion = 3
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

    /// 主要设置。合并导入时字段缺失（nil）表示不覆盖该项，方便手工裁剪备份；
    /// 全覆盖导入时字段缺失表示重置为 App 默认值。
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
        /// v3 新增：展示加速开关（旧备份缺失为 nil）。
        var displayMirrorEnabled: Bool?
        /// v3 新增：通知分类开关（旧备份缺失为 nil）。
        var notifyUpdateEnabled: Bool?
        var notifyShortcutCardEnabled: Bool?
        var notifyNoUpdateEnabled: Bool?
        /// v3 新增：界面语言（system/zh-Hans/zh-Hant/en，旧备份缺失为 nil；
        /// 导入时只接受这四个值，其余忽略/重置，见 BackupManager）。
        var appLanguage: String?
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

/// 备份导入方式（v1.5.8）：合并保留本地独有条目；
/// 全覆盖以备份整体替换（Getipa 自身监控条目始终保留）。
enum BackupImportMode {
    case merge
    case overwrite
}

/// 备份的组装 / 解析 / 合并与全覆盖恢复。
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
/// 软件源合并走 SourceStore.importSources、全覆盖走 replaceSources，
/// 均为内存操作，即时生效；导入前先把当前配置快照到 Documents，
/// 快照失败中止导入，保证任何导入都可回滚；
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
                downloadCompleteAlertEnabled: settings.downloadCompleteAlertEnabled,
                displayMirrorEnabled: settings.displayMirrorEnabled,
                notifyUpdateEnabled: settings.notifyUpdateEnabled,
                notifyShortcutCardEnabled: settings.notifyShortcutCardEnabled,
                notifyNoUpdateEnabled: settings.notifyNoUpdateEnabled,
                appLanguage: settings.appLanguage))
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
        // 接受 v1（无软件源字段）、v2 与 v3；更高版本拒绝，提示升级 App。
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

    // MARK: 导入纯逻辑（便于单测，不碰持久化）

    /// 导入条目规范化：Getipa 自身条目永不暂停/取消监控；
    /// 旧备份（无 defaultChannel 且全局预发布开）GitHub 条目迁 beta，
    /// 还原旧版「全部项目含预发布」行为。新备份必带 defaultChannel，
    /// 条目的显式通道原样保留。
    nonisolated static func normalizedImportedTracked(
        _ raw: TrackedItem, legacyBetaMigration: Bool) -> TrackedItem {
        var item = raw
        if item.isSelf {
            item.isPaused = false
            item.isMonitoring = true
        }
        if legacyBetaMigration, !item.isSourceItem {
            item.channel = .beta
        }
        return item
    }

    /// 合并监控：本地为基底，同 id 以导入为准，本地独有保留；
    /// 本地已有 Getipa 自身条目时导入的自身条目不覆盖它
    /// （避免旧备份把自身版本打回去或暂停掉）。
    nonisolated static func mergedTrackedItems(
        local: [TrackedItem], imported: [TrackedItem],
        legacyBetaMigration: Bool
    ) -> (items: [TrackedItem], importedCount: Int) {
        var result = local
        var indexByID: [String: Int] = [:]
        for (index, item) in result.enumerated() {
            indexByID[item.id] = index
        }
        var importedCount = 0
        for raw in imported where !raw.owner.isEmpty && !raw.repo.isEmpty {
            if raw.isSelf, indexByID[raw.id] != nil { continue }
            let item = normalizedImportedTracked(
                raw, legacyBetaMigration: legacyBetaMigration)
            if let index = indexByID[item.id] {
                result[index] = item
            } else {
                indexByID[item.id] = result.count
                result.append(item)
            }
            importedCount += 1
        }
        return (result, importedCount)
    }

    /// 全覆盖监控：结果只含备份条目（同 id 后者覆盖前者），
    /// 唯一例外是 Getipa 自身条目：本地有则以本地为准保留
    /// （备份缺失也不丢、备份里是旧版本也不打回去），
    /// 本地没有而备份有时用备份的（强制恢复监控）。
    nonisolated static func overwrittenTrackedItems(
        local: [TrackedItem], imported: [TrackedItem],
        legacyBetaMigration: Bool
    ) -> (items: [TrackedItem], importedCount: Int) {
        var result: [TrackedItem] = []
        var indexByID: [String: Int] = [:]
        var importedCount = 0
        for raw in imported where !raw.owner.isEmpty && !raw.repo.isEmpty {
            let item = normalizedImportedTracked(
                raw, legacyBetaMigration: legacyBetaMigration)
            if let index = indexByID[item.id] {
                result[index] = item
            } else {
                indexByID[item.id] = result.count
                result.append(item)
            }
            importedCount += 1
        }
        if var localSelf = local.first(where: { $0.isSelf }) {
            localSelf.isPaused = false
            localSelf.isMonitoring = true
            if let index = indexByID[localSelf.id] {
                result[index] = localSelf
            } else {
                result.append(localSelf)
            }
        }
        return (result, importedCount)
    }

    /// 搜索历史去重（保持新旧顺序、滤空全名），截到上限 100。
    nonisolated private static func dedupedHistory(
        _ items: [StoreItem], seen: inout Set<String>) -> [StoreItem] {
        var result: [StoreItem] = []
        for item in items
        where !item.repo.fullName.isEmpty && !seen.contains(item.id) {
            seen.insert(item.id)
            result.append(item)
        }
        return result
    }

    /// 合并搜索历史：导入的排前面，本地独有的接在后面，截上限。
    nonisolated static func mergedSearchHistory(
        local: [StoreItem], imported: [StoreItem]
    ) -> (items: [StoreItem], importedCount: Int) {
        var seen = Set<String>()
        let importedPart = dedupedHistory(imported, seen: &seen)
        let localPart = dedupedHistory(local, seen: &seen)
        let merged = Array((importedPart + localPart)
            .prefix(GetipaBackup.maxSearchHistory))
        return (merged, importedPart.count)
    }

    /// 全覆盖搜索历史：只留备份的（去重、截上限）。
    nonisolated static func overwrittenSearchHistory(
        imported: [StoreItem]
    ) -> (items: [StoreItem], importedCount: Int) {
        var seen = Set<String>()
        let deduped = dedupedHistory(imported, seen: &seen)
        return (Array(deduped.prefix(GetipaBackup.maxSearchHistory)),
                deduped.count)
    }

    /// 合并屏蔽：同 id 以导入全名为准，本地独有保留，滤空键值。
    nonisolated static func mergedBlockedRepos(
        local: [String: String], imported: [String: String]
    ) -> [String: String] {
        var result = local
        for (id, fullName) in imported where !id.isEmpty && !fullName.isEmpty {
            result[id] = fullName
        }
        return result
    }

    /// 全覆盖屏蔽：只留备份的（滤空键值）。
    nonisolated static func overwrittenBlockedRepos(
        imported: [String: String]
    ) -> [String: String] {
        imported.filter { !$0.key.isEmpty && !$0.value.isEmpty }
    }

    /// 界面语言只接受已知四个值，其余视为缺失（防手工改坏备份）。
    nonisolated static func validatedAppLanguage(_ raw: String?) -> String? {
        guard let raw,
              ["system", "zh-Hans", "zh-Hant", "en"].contains(raw) else {
            return nil
        }
        return raw
    }

    // MARK: 导入执行

    /// 导入前把当前配置快照写入 Documents，返回文件名。
    /// 快照组装/写入任一失败都抛错，调用方据此中止导入、不改任何数据。
    private static func writePreImportSnapshot(
        settings: AppSettings, library: LibraryStore) throws -> String {
        let snapshot: GetipaBackup
        do {
            snapshot = try makeBackup(settings: settings, library: library)
        } catch BackupError.corruptLocalData(let name) {
            throw BackupError.writeFailed(
                "本地\(name)数据已损坏，无法生成导入前快照，已取消导入。")
        }
        let data: Data
        do {
            data = try makeEncoder(pretty: true).encode(snapshot)
        } catch {
            throw BackupError.writeFailed(
                "导入前快照生成失败，已取消导入：\(error.localizedDescription)")
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let baseName = "Getipa-backup-before-import-\(formatter.string(from: Date()))"
        var url = LibraryStore.documentsDirectory
            .appendingPathComponent("\(baseName).json")
        var suffix = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = LibraryStore.documentsDirectory
                .appendingPathComponent("\(baseName)-\(suffix).json")
            suffix += 1
        }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw BackupError.writeFailed(
                "导入前快照写入失败，已取消导入：\(error.localizedDescription)")
        }
        return url.lastPathComponent
    }

    /// 设置落盘：合并时字段缺失不覆盖；全覆盖时字段缺失重置为
    /// App 默认值（与 AppSettings.init 的默认值保持一致，改那边同步这里）。
    private static func applySettings(
        _ imported: GetipaBackup.Settings,
        mode: BackupImportMode, to settings: AppSettings) {
        switch mode {
        case .merge:
            if let value = imported.mirrorEnabled { settings.mirrorEnabled = value }
            if let value = imported.mirrorPrefix { settings.mirrorPrefix = value }
            if let value = imported.displayMirrorEnabled {
                settings.displayMirrorEnabled = value
            }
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
            if let value = imported.notifyUpdateEnabled {
                settings.notifyUpdateEnabled = value
            }
            if let value = imported.notifyShortcutCardEnabled {
                settings.notifyShortcutCardEnabled = value
            }
            if let value = imported.notifyNoUpdateEnabled {
                settings.notifyNoUpdateEnabled = value
            }
            if let value = validatedAppLanguage(imported.appLanguage) {
                settings.appLanguage = value
            }
        case .overwrite:
            settings.mirrorEnabled = imported.mirrorEnabled ?? false
            settings.mirrorPrefix = imported.mirrorPrefix ?? ""
            settings.displayMirrorEnabled = imported.displayMirrorEnabled ?? true
            settings.hotPageSize = imported.hotPageSize ?? 3
            if let raw = imported.defaultChannel,
               let channel = ReleaseChannel(rawValue: raw) {
                settings.defaultChannel = channel
            } else if let include = imported.includePrerelease {
                settings.defaultChannel = include ? .beta : .stable
            } else {
                settings.defaultChannel = .stable
            }
            settings.downloadCompleteAlertEnabled =
                imported.downloadCompleteAlertEnabled ?? true
            settings.notifyUpdateEnabled = imported.notifyUpdateEnabled ?? true
            settings.notifyShortcutCardEnabled =
                imported.notifyShortcutCardEnabled ?? true
            settings.notifyNoUpdateEnabled = imported.notifyNoUpdateEnabled ?? true
            settings.appLanguage =
                validatedAppLanguage(imported.appLanguage) ?? "system"
        }
    }

    /// 恢复备份，返回给用户看的结果摘要（不含重启提醒，界面负责拼接）。
    /// 两种方式导入前都先快照当前配置到 Documents，快照失败中止；
    /// 摘要告知快照文件名，可用它再次导入回滚。
    static func apply(_ backup: GetipaBackup,
                      mode: BackupImportMode = .merge,
                      settings: AppSettings,
                      library: LibraryStore) throws -> String {
        guard !library.isCheckingUpdates else {
            throw BackupError.updateCheckRunning
        }
        let snapshotName = try writePreImportSnapshot(
            settings: settings, library: library)
        let legacyBetaMigration = backup.settings.defaultChannel == nil
            && backup.settings.includePrerelease == true

        // 1) 监控条目：以持久化文件为本地基底（重复导入可累积），
        //    文件缺失/损坏时退回内存快照；全覆盖时基底只用于保留自身条目。
        let localTracked: [TrackedItem]
        switch loadLocal([TrackedItem].self, from: trackedFileURL) {
        case .loaded(let items): localTracked = items
        case .missing, .corrupt: localTracked = library.tracked
        }
        let trackedResult = mode == .merge
            ? mergedTrackedItems(local: localTracked,
                                 imported: backup.trackedItems,
                                 legacyBetaMigration: legacyBetaMigration)
            : overwrittenTrackedItems(local: localTracked,
                                      imported: backup.trackedItems,
                                      legacyBetaMigration: legacyBetaMigration)

        // 2) 搜索历史：合并时导入在前、本地独有在后；全覆盖只留备份的。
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
        let historyResult = mode == .merge
            ? mergedSearchHistory(local: existingHistory,
                                  imported: backup.searchHistory)
            : overwrittenSearchHistory(imported: backup.searchHistory)

        // 3) 先把两份文件都编码好，编码失败不改任何数据。
        let trackedData: Data
        let historyData: Data
        do {
            trackedData = try makeEncoder(pretty: true)
                .encode(trackedResult.items)
            historyData = try makeEncoder(pretty: false)
                .encode(historyResult.items)
        } catch {
            throw BackupError.writeFailed(error.localizedDescription)
        }

        // 4) 屏蔽列表：合并逐条并入；全覆盖整体替换（含清空）。
        let importedBlockedCount: Int
        switch mode {
        case .merge:
            let merged = mergedBlockedRepos(
                local: HotBlockStore.loadAll(), imported: backup.blockedRepos)
            HotBlockStore.replaceAll(merged)
            importedBlockedCount = overwrittenBlockedRepos(
                imported: backup.blockedRepos).count
        case .overwrite:
            let replaced = overwrittenBlockedRepos(imported: backup.blockedRepos)
            HotBlockStore.replaceAll(replaced)
            importedBlockedCount = replaced.count
        }

        // 5) 设置：赋值即持久化并即时生效；
        //    hotPageSize 的 3~10 钳制由 AppSettings.didSet 负责。
        applySettings(backup.settings, mode: mode, to: settings)

        // 6) 软件源：内存操作并落盘，即时生效。合并按 id 覆盖；
        //    全覆盖整体替换（备份无软件源时清空，v1 备份全覆盖同理）。
        let validSources = backup.softwareSources.filter {
            !$0.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        switch mode {
        case .merge:
            if !validSources.isEmpty {
                SourceStore.shared.importSources(validSources)
            }
        case .overwrite:
            SourceStore.shared.replaceSources(validSources)
        }

        // 7) 监控/历史文件最后落盘：软件源合并触发的收藏迁移可能
        //    把内存旧状态写回 tracked.json，这里写在后面保证导入结果为准。
        do {
            try trackedData.write(to: trackedFileURL, options: .atomic)
            try historyData.write(to: searchHistoryFileURL, options: .atomic)
        } catch {
            throw BackupError.writeFailed(
                "\(error.localizedDescription)；导入前快照为 \(snapshotName)，可用它恢复。")
        }

        let modeText = mode == .merge ? "已合并恢复" : "已全覆盖恢复"
        var summary = "\(modeText)：监控/收藏 \(trackedResult.importedCount) 条、"
            + "软件源 \(validSources.count) 个（已即时生效）、"
            + "屏蔽 \(importedBlockedCount) 条、"
            + "搜索历史 \(historyResult.importedCount) 条，"
            + "设置已\(mode == .merge ? "覆盖" : "按备份重置")"
            + "（GitHub Token 不在备份内，未受影响）。"
            + "导入前快照已保存为 \(snapshotName)（Documents），"
            + "如需回滚可用它再次导入。"
        if historyWasCorrupt {
            summary += "本地搜索历史原已损坏，已用导入内容修复。"
        }
        return summary
    }
}

// MARK: - 监控项目导出 AltStore 标准源（v1.5.8）

/// AltStore / SideStore 标准源文件结构。apps 同时写 versions 数组
/// （新格式）与 app 级 version/downloadURL/size（老 AltStore 兼容），
/// 字段命名与自有解析器 SourceService.parseAltSource 读取的键一致，
/// 导出的文件可被 Getipa 自己重新添加为软件源。
struct AltSourceExportFile: Codable {
    var name: String
    var identifier: String
    var subtitle: String
    var tintColor: String
    var featuredApps: [String]
    var apps: [App]

    struct App: Codable {
        var name: String
        var bundleIdentifier: String
        var developerName: String
        var subtitle: String?
        var localizedDescription: String?
        var iconURL: String?
        var tintColor: String?
        var category: String?
        var screenshots: [String]?
        var versions: [Version]
        // 老格式兼容字段，与 versions.first 同值。
        var version: String
        var versionDate: String?
        var versionDescription: String?
        var downloadURL: String
        var size: Int64?
    }

    struct Version: Codable {
        var version: String
        var date: String?
        var localizedDescription: String?
        var downloadURL: String
        var size: Int64?
        var sha256: String?
    }
}

struct AltSourceExportResult {
    let url: URL
    let exportedCount: Int
    /// 实际监控中但无可用直链 / 直链已过期 / Bundle ID 重复而跳过的数量。
    let skippedCount: Int
    /// 无真实 Bundle ID、改用派生标识导出的数量。
    let derivedBundleIDCount: Int
}

enum AltSourceExportError: LocalizedError {
    case noExportableItems(skipped: Int)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .noExportableItems(let skipped):
            return "没有可导出的监控项目：实际监控中的项目要么没有可用 IPA 直链、"
                + "直链已过期，要么 Bundle ID 重复（共跳过 \(skipped) 个）。"
                + "先在「更新」页检查一次更新拿到最新直链再导出。"
        case .writeFailed(let detail):
            return "导出 AltStore 源失败：\(detail)"
        }
    }
}

/// 把实际监控中（isMonitoring && !isPaused）的项目导出为 AltStore 源。
/// GitHub 条目用未过期的 latestAssetURL；软件源条目回查 SourceStore
/// 拿真实 Bundle ID/图标/tint/截图与最新版本。无真实 Bundle ID 的
/// GitHub 条目用确定性派生标识 com.getipa.<owner>.<repo> 并计数告知，
/// 不编造下载链接；无可用直链的跳过计数，无可导出项不生成空文件。
@MainActor
enum AltSourceExporter {
    /// 组装源 JSON 数据（本地导出与在线订阅共用同一口径）：
    /// 规范化编码（sortedKeys）保证内容指纹稳定；
    /// 无可导出项目时抛错，调用方不得覆盖已有在线源。
    static func makeExportData(library: LibraryStore) throws
        -> (data: Data, exportedCount: Int, skippedCount: Int,
            derivedBundleIDCount: Int) {
        var appsByKey: [String: SourceApp] = [:]
        var appsByBundleID: [String: SourceApp] = [:]
        var sourceNamesByURL: [String: String] = [:]
        for source in SourceStore.shared.exportSources() {
            sourceNamesByURL[source.url.lowercased()] = source.name
            for app in source.apps {
                appsByKey[source.url.lowercased() + "|" + app.key] = app
                if let bundleID = app.bundleIdentifier, !bundleID.isEmpty {
                    appsByBundleID[bundleID.lowercased()] = app
                }
            }
        }
        let built = makeExport(
            tracked: library.tracked,
            sourceAppsByKey: appsByKey,
            sourceAppsByBundleID: appsByBundleID,
            sourceNamesByURL: sourceNamesByURL)
        guard !built.file.apps.isEmpty else {
            throw AltSourceExportError.noExportableItems(
                skipped: built.skippedCount)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(built.file)
        } catch {
            throw AltSourceExportError.writeFailed(error.localizedDescription)
        }
        return (data, built.file.apps.count, built.skippedCount,
                built.derivedBundleIDCount)
    }

    static func exportToTempFile(library: LibraryStore) throws -> AltSourceExportResult {
        let built = try makeExportData(library: library)
        let data = built.data
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "Getipa-altstore-source-\(formatter.string(from: Date())).json")
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw AltSourceExportError.writeFailed(error.localizedDescription)
        }
        return AltSourceExportResult(
            url: url,
            exportedCount: built.exportedCount,
            skippedCount: built.skippedCount,
            derivedBundleIDCount: built.derivedBundleIDCount)
    }

    /// 纯组装（便于单测）：只收实际监控中的条目；
    /// 同 Bundle ID 只留第一条，后来者计入跳过。
    nonisolated static func makeExport(
        tracked: [TrackedItem],
        sourceAppsByKey: [String: SourceApp] = [:],
        sourceAppsByBundleID: [String: SourceApp] = [:],
        sourceNamesByURL: [String: String] = [:]
    ) -> (file: AltSourceExportFile, skippedCount: Int,
          derivedBundleIDCount: Int) {
        var apps: [AltSourceExportFile.App] = []
        var seenBundleIDs = Set<String>()
        var skippedCount = 0
        var derivedBundleIDCount = 0
        for item in tracked where item.isActivelyMonitored {
            guard let built = makeApp(
                item, sourceAppsByKey: sourceAppsByKey,
                sourceAppsByBundleID: sourceAppsByBundleID,
                sourceNamesByURL: sourceNamesByURL) else {
                skippedCount += 1
                continue
            }
            guard seenBundleIDs.insert(
                built.app.bundleIdentifier.lowercased()).inserted else {
                skippedCount += 1
                continue
            }
            if built.isDerivedBundleID { derivedBundleIDCount += 1 }
            apps.append(built.app)
        }
        let file = AltSourceExportFile(
            name: "Getipa 监控项目",
            identifier: "com.getipa.monitored",
            subtitle: "由 Getipa 导出 · 监控中的项目",
            tintColor: "#7C3AED",
            featuredApps: apps.map(\.bundleIdentifier),
            apps: apps)
        return (file, skippedCount, derivedBundleIDCount)
    }

    nonisolated private static func makeApp(
        _ item: TrackedItem,
        sourceAppsByKey: [String: SourceApp],
        sourceAppsByBundleID: [String: SourceApp],
        sourceNamesByURL: [String: String]
    ) -> (app: AltSourceExportFile.App, isDerivedBundleID: Bool)? {
        var sourceApp: SourceApp?
        if item.isSourceItem, let sourceURL = item.sourceURL,
           let appKey = item.sourceAppKey {
            sourceApp = sourceAppsByKey[sourceURL.lowercased() + "|" + appKey]
        }
        if sourceApp == nil, let bundleID = item.bundleIdentifier,
           !bundleID.isEmpty {
            sourceApp = sourceAppsByBundleID[bundleID.lowercased()]
        }

        // 下载直链：源条目优先源内最新版本，其次已知直链；
        // GitHub 条目只用未过期的最新资产直链，过期宁可跳过不拿旧包冒充。
        let downloadCandidate: String?
        if item.isSourceItem {
            downloadCandidate = sourceApp?.latestVersion?.downloadURL
                ?? item.sourceDownloadURL
                ?? (item.latestAssetIsStale ? nil : item.latestAssetURL)
        } else {
            downloadCandidate = item.latestAssetIsStale
                ? nil : item.latestAssetURL
        }
        guard let downloadURL = downloadCandidate,
              isHTTPURL(downloadURL) else { return nil }

        let version = normalizedVersion(
            candidates: [sourceApp?.latestVersion?.version,
                         item.latestTag, item.knownTag])
        let date = sourceApp?.latestVersion?.date ?? item.latestPublishedAt
        let dateString = date.map { iso8601String($0) }
        let rawSize = sourceApp?.latestVersion?.size ?? item.latestAssetSize
        let size = (rawSize ?? 0) > 0 ? rawSize : nil
        let notes = nonEmpty(sourceApp?.latestVersion?.notes)
        let sha256 = normalizedSHA256(
            sourceApp?.latestVersion?.sha256 ?? item.latestDigest)

        let realBundleID = nonEmpty(item.bundleIdentifier)
            ?? nonEmpty(sourceApp?.bundleIdentifier)
            ?? (item.isSelf ? "com.sngx.getipa" : nil)
        let bundleIdentifier = realBundleID
            ?? derivedBundleIdentifier(owner: item.owner, repo: item.repo)

        let developerName = nonEmpty(sourceApp?.developerName)
            ?? (item.isSourceItem
                ? item.sourceURL.flatMap { sourceNamesByURL[$0.lowercased()] }
                : item.owner)
            ?? item.owner
        let screenshots = (sourceApp?.screenshotURLs ?? [])
            .filter { isHTTPURL($0) }
        let iconCandidate = nonEmpty(sourceApp?.iconURL)
            ?? nonEmpty(item.avatarURL)

        let app = AltSourceExportFile.App(
            name: nonEmpty(sourceApp?.name) ?? item.repo,
            bundleIdentifier: bundleIdentifier,
            developerName: developerName,
            subtitle: nonEmpty(sourceApp?.subtitle)
                ?? (item.isSourceItem ? nil : item.repoFullName),
            localizedDescription: nonEmpty(sourceApp?.descriptionText)
                ?? "由 Getipa 监控导出 · \(item.repoFullName)",
            iconURL: iconCandidate.flatMap { isHTTPURL($0) ? $0 : nil },
            tintColor: nonEmpty(sourceApp?.tintColor),
            category: nonEmpty(sourceApp?.category),
            screenshots: screenshots.isEmpty ? nil : screenshots,
            versions: [AltSourceExportFile.Version(
                version: version,
                date: dateString,
                localizedDescription: notes,
                downloadURL: downloadURL,
                size: size,
                sha256: sha256)],
            version: version,
            versionDate: dateString,
            versionDescription: notes,
            downloadURL: downloadURL,
            size: size)
        return (app, realBundleID == nil)
    }

    /// 确定性派生 Bundle ID：com.getipa.<owner>.<repo>，
    /// 段内只留小写字母/数字/连字符，其余折成连字符；
    /// 数字开头的段加 a 前缀，空段用 app 兜底。
    nonisolated static func derivedBundleIdentifier(
        owner: String, repo: String) -> String {
        "com.getipa.\(sanitizedSegment(owner)).\(sanitizedSegment(repo))"
    }

    nonisolated private static func sanitizedSegment(_ raw: String) -> String {
        let mapped = raw.lowercased().map { character -> Character in
            let isASCIILetter = character.isASCII && character.isLetter
            return isASCIILetter || character.isNumber || character == "-"
                ? character : "-"
        }
        var segment = String(mapped)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        while segment.contains("--") {
            segment = segment.replacingOccurrences(of: "--", with: "-")
        }
        if segment.isEmpty { segment = "app" }
        if segment.first?.isNumber == true { segment = "a" + segment }
        return segment
    }

    /// 版本号规范化：取第一个非空候选，去 v 前缀（v1.5.8 → 1.5.8），
    /// 占位文案与全空时用 1.0.0 兜底（AltStore 要求 version 非空）。
    nonisolated private static func normalizedVersion(
        candidates: [String?]) -> String {
        for candidate in candidates {
            guard var value = nonEmpty(candidate),
                  value != TrackedItem.sourceFileUpdatedTag else { continue }
            if (value.hasPrefix("v") || value.hasPrefix("V")),
               value.dropFirst().first?.isNumber == true {
                value = String(value.dropFirst())
            }
            if !value.isEmpty { return value }
        }
        return "1.0.0"
    }

    /// 只接受 64 位 hex（可带 sha256: 前缀），其余不写，避免假校验值。
    nonisolated private static func normalizedSHA256(
        _ raw: String?) -> String? {
        guard var value = nonEmpty(raw)?.lowercased() else { return nil }
        if value.hasPrefix("sha256:") {
            value = String(value.dropFirst("sha256:".count))
        }
        guard value.count == 64,
              value.allSatisfy({ $0.isHexDigit }) else { return nil }
        return value
    }

    nonisolated private static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    nonisolated private static func isHTTPURL(_ raw: String) -> Bool {
        guard let url = URL(string: raw),
              url.scheme == "http" || url.scheme == "https",
              let host = url.host, !host.isEmpty else { return false }
        return true
    }

    nonisolated private static func iso8601String(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

// MARK: - 在线订阅源（v1.5.9）

/// 在线订阅源托管方式：免登录（默认，一步生成）/ GitHub Gist
/// （设置里自行启用，复用钥匙串 Token，secret Gist 固定 raw 链接）。
enum OnlineSourceHosting: String, Codable {
    case anonymous
    case gist
}

/// 在线源状态（设备专属，存 UserDefaults，不进配置备份）：
/// 托管方式、订阅地址、托管 id、内容指纹、上次同步时间与失败原因。
struct OnlineSourceState: Codable {
    var hosting: OnlineSourceHosting
    var urlString: String
    var remoteID: String
    var owner: String?
    var fingerprint: String
    var lastSyncAt: Date?
    var lastError: String?
}

enum OnlineSourceError: LocalizedError {
    case busy
    case http(Int, String)
    case network(String)
    case invalidResponse(String)
    case missingToken
    case gistScopeMissing
    case tokenInvalid

    var errorDescription: String? {
        switch self {
        case .busy:
            return L10n.t("在线源正在同步，请稍候再试。")
        case .http(let status, let service):
            return L10n.f("%@ 返回 HTTP %@，在线源未更新，请稍后重试。",
                          service, String(status))
        case .network(let detail):
            return L10n.f("网络请求失败：%@。在线源未更新，请检查网络后重试。", detail)
        case .invalidResponse(let service):
            return L10n.f("%@ 返回内容无法识别，在线源未生成，请稍后重试。", service)
        case .missingToken:
            return L10n.t("使用 GitHub Gist 托管需要先在上方填入 GitHub Token，并确保它勾选了 gist 权限。Token 只存在本机钥匙串，不要发给任何人。")
        case .gistScopeMissing:
            return L10n.t("当前 GitHub Token 没有 gist 权限，无法创建 Gist。请到 GitHub 的 Token 设置里给它勾选 gist（或新建一个带 gist 权限的 Token），再回这里把新 Token 保存到钥匙串后重试。不要把 Token 发给任何人。")
        case .tokenInvalid:
            return L10n.t("GitHub Token 已失效或无权访问，请在上方重新保存一个带 gist 权限的 Token 后重试。")
        }
    }
}

/// 在线订阅源管理：把监控项目源 JSON 托管成固定链接，
/// 内容变化时自动同步（指纹判定 + 节流），生成后自动挂载进
/// 自己的自定义源列表。源内容复用 AltSourceExporter 口径，
/// 只含应用与下载直链，Token 永不进源 JSON / 备份 / 日志。
@MainActor
final class OnlineSourceManager: ObservableObject {
    static let shared = OnlineSourceManager()

    @Published private(set) var state: OnlineSourceState?
    @Published private(set) var isWorking = false
    /// 是否用 GitHub Gist 托管（设置开关，默认关 = 免登录）。
    @Published var useGist: Bool {
        didSet {
            UserDefaults.standard.set(useGist, forKey: "onlineSourceUseGist")
        }
    }
    private var lastAutoAttemptAt: Date?

    private static let stateKey = "onlineSourceStateV1"
    nonisolated private static let anonymousBase = "https://superjsonblob.com/api/jsonBlob"
    nonisolated private static let gistFileName = "getipa-source.json"

    private init() {
        useGist = UserDefaults.standard.bool(forKey: "onlineSourceUseGist")
        if let data = UserDefaults.standard.data(forKey: Self.stateKey) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            state = try? decoder.decode(OnlineSourceState.self, from: data)
        }
    }

    var desiredHosting: OnlineSourceHosting { useGist ? .gist : .anonymous }
    /// 已生成且托管方式与开关不一致：下一次生成会切换并产生新链接。
    var hostingMismatch: Bool {
        guard let state else { return false }
        return state.hosting != desiredHosting
    }

    private func persistState() {
        if let state {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(state) {
                UserDefaults.standard.set(data, forKey: Self.stateKey)
            }
        } else {
            UserDefaults.standard.removeObject(forKey: Self.stateKey)
        }
    }

    // MARK: 纯逻辑（便于单测）

    /// 内容指纹：规范化源 JSON 的 SHA256 十六进制。
    nonisolated static func fingerprint(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Gist 固定 raw 订阅地址（不带 commit，更新内容链接不变）。
    nonisolated static func gistRawURL(owner: String, gistID: String) -> String {
        "https://gist.githubusercontent.com/\(owner)/\(gistID)/raw/\(gistFileName)"
    }

    nonisolated static func anonymousURL(id: String) -> String {
        "\(anonymousBase)/\(id)"
    }

    /// 从创建响应解析免登录托管 id：优先 Location 头的末段，
    /// 其次响应 JSON 的 id / _id 字段；解析不到返回 nil。
    nonisolated static func anonymousID(
        locationHeader: String?, body: Data) -> String? {
        if let locationHeader,
           let url = URL(string: locationHeader),
           let last = url.pathComponents.last,
           !last.isEmpty, last != "jsonBlob" {
            return last
        }
        if let object = try? JSONSerialization.jsonObject(with: body)
            as? [String: Any] {
            for key in ["id", "_id"] {
                if let value = object[key] as? String, !value.isEmpty {
                    return value
                }
                if let value = object[key] as? NSNumber {
                    return value.stringValue
                }
            }
        }
        return nil
    }

    /// X-OAuth-Scopes 是否含 gist。细粒度 Token 可能不返回该头，
    /// 调用方对「无此头」放行、靠创建结果判定。
    nonisolated static func scopesContainGist(_ header: String?) -> Bool {
        guard let header else { return false }
        return header.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .contains("gist")
    }

    // MARK: 生成 / 同步

    /// 手动生成或立即同步，返回给用户看的摘要；失败抛错且不覆盖旧链接。
    func generateOrSync() async throws -> String {
        try await perform(manual: true)
    }

    /// 自动同步（App 回前台 / 设置页出现时调用）：无在线源、
    /// 托管方式已切换待手动确认、或距上次自动尝试太近时直接跳过；
    /// 内容指纹未变不上传；失败只记状态行，不弹窗打扰。
    func syncIfNeeded() async {
        guard state != nil, !hostingMismatch, !isWorking else { return }
        if let last = lastAutoAttemptAt,
           Date().timeIntervalSince(last) < 120 { return }
        lastAutoAttemptAt = Date()
        _ = try? await perform(manual: false)
    }

    private func perform(manual: Bool) async throws -> String {
        guard !isWorking else { throw OnlineSourceError.busy }
        // 先组装内容：无可导出项目时在这里抛错，不覆盖已有在线源。
        let built = try AltSourceExporter.makeExportData(
            library: LibraryStore.shared)
        let fingerprint = Self.fingerprint(of: built.data)
        let desired = desiredHosting
        if let current = state, current.hosting == desired,
           current.fingerprint == fingerprint {
            return L10n.f(
                "在线源内容无变化，无需同步：共 %@ 个应用。链接保持不变。",
                String(built.exportedCount))
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let previous = state
            let switched = previous != nil && previous?.hosting != desired
            var linkChanged = false
            let result: (urlString: String, remoteID: String, owner: String?)
            if let current = previous, current.hosting == desired {
                // 同托管更新；远程已失效（404）则重建，链接会变。
                if let updated = try await updateRemote(
                    current, data: built.data) {
                    result = updated
                } else {
                    result = try await createRemote(
                        hosting: desired, data: built.data)
                    linkChanged = true
                }
            } else {
                result = try await createRemote(
                    hosting: desired, data: built.data)
            }
            state = OnlineSourceState(
                hosting: desired,
                urlString: result.urlString,
                remoteID: result.remoteID,
                owner: result.owner,
                fingerprint: fingerprint,
                lastSyncAt: Date(),
                lastError: nil)
            persistState()
            SourceStore.shared.mountOnlineSource(
                urlString: result.urlString,
                previousURLString: previous?.urlString)
            var summary = L10n.f(
                "在线订阅源已%@：导出 %@ 个应用，跳过 %@ 个，其中 %@ 个用派生 Bundle ID。已自动挂载到你的软件源列表，把链接分享给别人即可在 AltStore/SideStore/Getipa 添加订阅。",
                previous == nil ? L10n.t("生成") : L10n.t("同步"),
                String(built.exportedCount),
                String(built.skippedCount),
                String(built.derivedBundleIDCount))
            if switched {
                summary += L10n.t("已切换托管方式，旧链接停止更新，请重新分享新链接（旧 Gist 未自动删除）。")
            } else if linkChanged {
                summary += L10n.t("原托管已失效，已重建新链接，请重新分享新链接。")
            }
            return summary
        } catch {
            if var current = state {
                current.lastError =
                    (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
                state = current
                persistState()
            }
            throw error
        }
    }

    /// 停用：移除挂载并停止同步。远程内容不保证删除
    /// （免登录托管无删除保证，Gist 不自动删），界面文案明说。
    func disable() {
        if let current = state {
            SourceStore.shared.removeOnlineSource(
                urlString: current.urlString)
        }
        state = nil
        persistState()
    }

    // MARK: 远程托管

    private func createRemote(
        hosting: OnlineSourceHosting, data: Data
    ) async throws -> (urlString: String, remoteID: String, owner: String?) {
        switch hosting {
        case .anonymous:
            let (body, response) = try await request(
                method: "POST", urlString: Self.anonymousBase, body: data,
                headers: ["Content-Type": "application/json"])
            guard response.statusCode == 200 || response.statusCode == 201
            else {
                throw OnlineSourceError.http(
                    response.statusCode, L10n.t("免登录托管"))
            }
            guard let id = Self.anonymousID(
                locationHeader: response.value(
                    forHTTPHeaderField: "Location"),
                body: body) else {
                throw OnlineSourceError.invalidResponse(L10n.t("免登录托管"))
            }
            return (Self.anonymousURL(id: id), id, nil)
        case .gist:
            return try await createGist(data: data)
        }
    }

    /// 更新已有托管；返回 nil 表示远程已失效（404），调用方重建。
    private func updateRemote(
        _ current: OnlineSourceState, data: Data
    ) async throws -> (urlString: String, remoteID: String, owner: String?)? {
        switch current.hosting {
        case .anonymous:
            let (_, response) = try await request(
                method: "PUT", urlString: current.urlString, body: data,
                headers: ["Content-Type": "application/json"])
            if response.statusCode == 404 { return nil }
            guard (200...299).contains(response.statusCode) else {
                throw OnlineSourceError.http(
                    response.statusCode, L10n.t("免登录托管"))
            }
            return (current.urlString, current.remoteID, nil)
        case .gist:
            let token = try requireToken()
            let (_, response) = try await request(
                method: "PATCH",
                urlString: "https://api.github.com/gists/\(current.remoteID)",
                body: gistPayload(data: data),
                headers: githubHeaders(token: token))
            if response.statusCode == 404 { return nil }
            if response.statusCode == 401 {
                throw OnlineSourceError.tokenInvalid
            }
            if response.statusCode == 403 {
                throw OnlineSourceError.gistScopeMissing
            }
            guard (200...299).contains(response.statusCode) else {
                throw OnlineSourceError.http(
                    response.statusCode, "GitHub Gist")
            }
            return (current.urlString, current.remoteID, current.owner)
        }
    }

    private func requireToken() throws -> String {
        guard let token = AppSettings.shared.token,
              !token.isEmpty else {
            throw OnlineSourceError.missingToken
        }
        return token
    }

    private func githubHeaders(token: String) -> [String: String] {
        ["Authorization": "Bearer \(token)",
         "Accept": "application/vnd.github+json",
         "Content-Type": "application/json",
         "X-GitHub-Api-Version": "2022-11-28"]
    }

    private func gistPayload(data: Data) -> Data {
        let content = String(data: data, encoding: .utf8) ?? "{}"
        let object: [String: Any] = [
            "description": "Getipa 监控项目在线订阅源",
            "public": false,
            "files": [Self.gistFileName: ["content": content]],
        ]
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    private func createGist(
        data: Data
    ) async throws -> (urlString: String, remoteID: String, owner: String?) {
        let token = try requireToken()
        // 先校验权限范围：经典 Token 会返回 X-OAuth-Scopes，
        // 明确不含 gist 时直接给引导，不白发创建请求；
        // 细粒度 Token 无此头则放行，靠创建结果判定。
        let (_, userResponse) = try await request(
            method: "GET", urlString: "https://api.github.com/user",
            body: nil, headers: githubHeaders(token: token))
        if userResponse.statusCode == 401 {
            throw OnlineSourceError.tokenInvalid
        }
        if let scopes = userResponse.value(
            forHTTPHeaderField: "X-OAuth-Scopes"),
           !scopes.isEmpty, !Self.scopesContainGist(scopes) {
            throw OnlineSourceError.gistScopeMissing
        }
        let (body, response) = try await request(
            method: "POST", urlString: "https://api.github.com/gists",
            body: gistPayload(data: data),
            headers: githubHeaders(token: token))
        if response.statusCode == 401 {
            throw OnlineSourceError.tokenInvalid
        }
        if response.statusCode == 403 || response.statusCode == 404 {
            throw OnlineSourceError.gistScopeMissing
        }
        guard response.statusCode == 201 else {
            throw OnlineSourceError.http(response.statusCode, "GitHub Gist")
        }
        guard let object = try? JSONSerialization.jsonObject(with: body)
                as? [String: Any],
              let id = object["id"] as? String, !id.isEmpty,
              let owner = (object["owner"] as? [String: Any])?["login"]
                as? String, !owner.isEmpty else {
            throw OnlineSourceError.invalidResponse("GitHub Gist")
        }
        return (Self.gistRawURL(owner: owner, gistID: id), id, owner)
    }

    private func request(
        method: String, urlString: String, body: Data?,
        headers: [String: String]
    ) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: urlString) else {
            throw OnlineSourceError.network(L10n.t("地址无效"))
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Getipa/1.5.9 (iOS)", forHTTPHeaderField: "User-Agent")
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        do {
            let (data, response) = try await URLSession.shared.data(
                for: request)
            guard let http = response as? HTTPURLResponse else {
                throw OnlineSourceError.network(L10n.t("无 HTTP 响应"))
            }
            return (data, http)
        } catch let error as OnlineSourceError {
            throw error
        } catch let error as URLError where error.code == .timedOut {
            throw OnlineSourceError.network(L10n.t("请求超时"))
        } catch {
            throw OnlineSourceError.network(error.localizedDescription)
        }
    }
}
