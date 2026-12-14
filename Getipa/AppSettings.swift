import Foundation

/// 全局设置。Token 存 Keychain，其余存 UserDefaults。
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @Published var includePrerelease: Bool {
        didSet { UserDefaults.standard.set(includePrerelease, forKey: "includePrerelease") }
    }
    @Published var mirrorEnabled: Bool {
        didSet { UserDefaults.standard.set(mirrorEnabled, forKey: "mirrorEnabled") }
    }
    @Published var mirrorPrefix: String {
        didSet { UserDefaults.standard.set(mirrorPrefix, forKey: "mirrorPrefix") }
    }
    /// 热门精选每页显示条数（3~10，默认 3）。
    @Published var hotPageSize: Int {
        didSet {
            let clamped = min(10, max(3, hotPageSize))
            if clamped != hotPageSize { hotPageSize = clamped; return }
            UserDefaults.standard.set(hotPageSize, forKey: "hotPageSize")
        }
    }
    /// 仅用于界面显示「已设置/未设置」，不回显完整 Token。
    @Published private(set) var hasToken: Bool

    private init() {
        includePrerelease = UserDefaults.standard.bool(forKey: "includePrerelease")
        mirrorEnabled = UserDefaults.standard.bool(forKey: "mirrorEnabled")
        mirrorPrefix = UserDefaults.standard.string(forKey: "mirrorPrefix") ?? ""
        let savedPageSize = UserDefaults.standard.integer(forKey: "hotPageSize")
        hotPageSize = savedPageSize == 0 ? 3 : min(10, max(3, savedPageSize))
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
}

/// 自带可选下载镜像前缀示例（设置页点选自动填入）。
/// 约定：每次发版前必须用真实 Release 资产逐条实测可用性，失效的更换为新的可用前缀。
/// 最近实测：2026-12-13，三条单连接均可用且下载内容与原链接一致；
/// 同日并行分块实测发现镜像站普遍限制单 IP 并发（gh-proxy.com 并行时
/// 有块卡死、gh-proxy.org 直接 429 限流），故镜像模式强制单连接下载。
enum MirrorExamples {
    static let prefixes: [String] = [
        "https://gh-proxy.com/",
        "https://ghfast.top/",
        "https://gh-proxy.org/",
    ]
}
