import SwiftUI

// MARK: - 动作层（v1.4.2）：快捷指令与 URL Scheme 共用

/// 外部入口（快捷指令 / getipa://）的统一动作层。
/// 前台动作改 selectedTab / 待办状态由各页消费；添加源与下载
/// 只登记待确认项，ContentView 弹窗经用户确认后才执行，
/// 外部链接不能静默添加源或下载。
@MainActor
final class ActionRouter: ObservableObject {
    static let shared = ActionRouter()

    @Published var pendingStoreTrack: StoreViewModel.Track?
    @Published var pendingSearchQuery: String?
    @Published var repoDetailItem: StoreItem?
    @Published var confirmAddSourceURL: String?
    @Published var confirmDownload: (url: String, name: String)?
    @Published var message: String?
    /// 待消费的准确分段导航意图（v1.5.5 分享结果页去向按钮）：
    /// 更新页收藏段 / 软件源页自定义源段，只切 tab 会停在上次分段。
    @Published var pendingUpdatesFavorites = false
    @Published var pendingCustomSources = false

    private init() {}

    // MARK: 前台导航

    func openTab(_ tab: Int) { AppSettings.shared.selectedTab = tab }

    func openStore(track: StoreViewModel.Track) {
        pendingStoreTrack = track
        openTab(0)
    }

    func openFavorites() {
        pendingUpdatesFavorites = true
        openTab(3)
    }

    func openDownloads() { openTab(2) }

    func openCustomSources() {
        pendingCustomSources = true
        openStore(track: .sources)
    }

    func search(_ query: String) {
        pendingSearchQuery = query
        openTab(1)
    }

    func openRepo(owner: String, repo: String) async {
        do {
            let repository = try await GitHubAPI.shared.repository(owner: owner, repo: repo)
            if let item = try await GitHubAPI.shared.verifiedStoreItem(
                repo: repository, includePrerelease: AppSettings.shared.includePrerelease) {
                repoDetailItem = item
            } else {
                message = "\(repository.fullName) 的最新 Release 没有 IPA 资产。"
            }
        } catch {
            message = "打开项目失败：\(error.localizedDescription)"
        }
    }

    func confirmAddSource() async {
        guard let url = confirmAddSourceURL else { return }
        confirmAddSourceURL = nil
        do {
            let preview = try await SourceService.preview(urlString: url)
            SourceStore.shared.add(preview.source)
            openStore(track: .sources)
            message = "已添加软件源「\(preview.source.name)」。"
            NotificationManager.notifyInfo(title: "软件源已添加",
                body: "已添加软件源「\(preview.source.name)」。",
                tab: 0)
        } catch {
            message = "添加软件源失败：\(error.localizedDescription)"
            NotificationManager.notifyInfo(title: "添加软件源失败",
                body: message ?? "", tab: 0)
        }
    }

    func confirmStartDownload() {
        guard let pending = confirmDownload else { return }
        confirmDownload = nil
        let name = pending.name.isEmpty
            ? (URL(string: pending.url)?.lastPathComponent ?? "download.ipa")
            : pending.name
        let item = StoreItem(
            repo: GHRepository(id: 0, name: name, fullName: name,
                               owner: GHOwner(login: "external", avatarURL: nil),
                               description: nil, stargazersCount: 0, language: nil,
                               htmlURL: pending.url, updatedAt: nil, topics: nil),
            release: GHRelease(id: 0, tagName: "", name: nil, body: nil,
                               draft: false, prerelease: false, publishedAt: nil,
                               htmlURL: pending.url, assets: []))
        let asset = GHAsset(id: 0, name: name, size: 0,
                            browserDownloadURL: pending.url,
                            digest: nil, downloadCount: nil, updatedAt: nil)
        DownloadManager.shared.startDownload(item: item, asset: asset)
        openTab(2)
    }

    // MARK: URL Scheme

    /// getipa://open?tab=store|search|downloads|updates|settings
    /// getipa://repo?url=<github地址> / search?q= / addsource?url=
    /// getipa://download?url=&name= / updates
    func handle(url: URL) {
        guard url.scheme?.lowercased() == "getipa" else { return }
        let host = (url.host ?? "").lowercased()
        var query: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            if let value = item.value { query[item.name] = value }
        }
        switch host {
        case "open":
            switch query["tab"]?.lowercased() {
            case "search": openTab(1)
            case "downloads": openTab(2)
            case "updates": openTab(3)
            case "settings": openTab(4)
            case "recommended": openStore(track: .recommended)
            case "hot": openStore(track: .hot)
            case "sources": openStore(track: .sources)
            case "store", nil: openTab(0)
            default:
                message = "页面参数无法识别，可选 store / recommended / hot / sources / search / downloads / updates / settings。"
                openTab(0)
            }
        case "updates":
            openTab(3)
        case "share-import":
            // 分享扩展批次交接（App Group 清单），批量确认页处理。
            if let batch = query["batch"], !batch.isEmpty {
                ShareImportManager.shared.loadBatch(id: batch)
            } else {
                message = "分享批次参数缺失，请重新分享。"
            }
        case "share-batch":
            // 无 App Group 时的 inline 降级批次（仅 URL/文本）。
            if let data = query["data"],
               let manifest = ShareBatchManifest.decodeInline(data) {
                ShareImportManager.shared.presentInline(manifest: manifest)
            } else {
                message = "分享内容读取失败，请重新分享。"
            }
        case "search":
            if let q = query["q"], !q.isEmpty { search(q) }
            else { message = "搜索链接缺少关键词参数 q。"; openTab(1) }
        case "repo":
            if let ref = RepoRefParser.parse(query["url"] ?? "") {
                Task { await openRepo(owner: ref.owner, repo: ref.repo) }
            } else {
                message = "项目地址无法识别，请传 GitHub 仓库地址。"
            }
        case "addsource":
            if let sourceURL = query["url"], !sourceURL.isEmpty {
                confirmAddSourceURL = sourceURL
            } else {
                message = "添加软件源链接缺少源地址参数 url。"
            }
        case "download":
            if let downloadURL = query["url"], !downloadURL.isEmpty {
                confirmDownload = (downloadURL, query["name"] ?? "")
            } else {
                message = "下载链接缺少 IPA 地址参数 url。"
            }
        default:
            message = "无法识别的 getipa:// 链接：\(host)。"
            openTab(0)
        }
    }
}

// MARK: - 说明页（设置 → 快捷指令与链接）

struct ActionsGuideView: View {
    @State private var copied: String?

    private struct Entry: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
        let example: String?
    }

    private let shortcutEntries: [Entry] = [
        Entry(title: "读取待更新名单", detail: "只读本地已知结果不联网：播报待更新数量与名单，返回值是仓库地址列表（可遍历逐个自动下载）；静默开则不播报只返回列表。", example: nil),
        Entry(title: "检查监控中所有项目更新情况", detail: "一步触发无感完成：默认静默不弹结果，有更新由 Getipa 自己发带图标通知点名+版本号（去重不重复），检查失败/限流也会如实通知；可开「自动下载更新」逐个下载最新 IPA，软件源项目会点名跳过。拼法：快捷指令里只放这一个动作，定时自动化触发即可，无需再拼如果/通知。快捷指令中心第 3 条添加后，喊「嘿 Siri，更新状态」会语音播报结果。", example: nil),
        Entry(title: "查单个项目新版", detail: "传 GitHub 仓库地址，返回有无新版、最新版本与日期。", example: "sngxpro3/Getipa"),
        Entry(title: "打开 Getipa 指定页面", detail: "页面参数：recommended 推荐 / hot 热门 / sources 软件源 / updates 更新 / search 搜索 / downloads 已下载 / settings 设置。", example: "recommended"),
        Entry(title: "搜索 GitHub 项目", detail: "传关键词打开外部搜索结果。", example: "文件管理"),
        Entry(title: "打开项目详情页", detail: "传 GitHub 仓库地址直达详情。", example: "https://github.com/sngxpro3/Getipa"),
        Entry(title: "添加软件源", detail: "传源地址，打开 Getipa 经确认后添加。", example: "https://kb01111.github.io/Sideload-Sources/source.json"),
        Entry(title: "下载项目最新 IPA", detail: "传仓库地址，后台下载最新版 IPA。", example: "sngxpro3/Getipa"),
        Entry(title: "下载项目历史版本 IPA", detail: "传仓库地址，先返回全部历史版本清单，选定版本后下载对应 IPA。", example: "sngxpro3/Getipa"),
        Entry(title: "收藏或取消收藏项目", detail: "传仓库地址切换收藏。", example: "sngxpro3/Getipa"),
        Entry(title: "桌宠开关", detail: "开启或关闭桌宠。", example: nil),
    ]

    private let schemeEntries: [Entry] = [
        Entry(title: "打开页面", detail: "tab 可选 store / recommended / hot / sources / search / downloads / updates / settings。", example: "getipa://open?tab=recommended"),
        Entry(title: "直达更新页", detail: "打开更新监控页。", example: "getipa://updates"),
        Entry(title: "搜索", detail: "q 为关键词。", example: "getipa://search?q=Getipa"),
        Entry(title: "打开项目详情页", detail: "url 为 GitHub 仓库地址（需 URL 编码）。", example: "getipa://repo?url=https%3A%2F%2Fgithub.com%2Fsngxpro3%2FGetipa"),
        Entry(title: "添加软件源", detail: "url 为源地址，弹出信任确认后才添加。", example: "getipa://addsource?url=https%3A%2F%2Fkb01111.github.io%2FSideload-Sources%2Fsource.json"),
        Entry(title: "下载 IPA", detail: "url 为 IPA 直链、name 为文件名，弹出确认后才下载。", example: "getipa://download?url=https%3A%2F%2Fgithub.com%2Fsngxpro3%2FGetipa%2Freleases%2Flatest%2Fdownload%2FGetipa-unsigned.ipa&name=Getipa-unsigned.ipa"),
    ]

    var body: some View {
        List {
            Section("快捷指令") {
                Text("在「快捷指令」App 中搜索 Getipa 即可添加以下动作；查更新类可后台运行并接自动化。")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(shortcutEntries) { entry in row(entry) }
            }
            Section("URL Scheme（getipa://）") {
                Text("可在其他 App、网页或快捷指令「打开 URL」中调用；添加源与下载都会先弹窗确认。点示例可复制。")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(schemeEntries) { entry in row(entry) }
            }
        }
        .navigationTitle("快捷指令与链接")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func row(_ entry: Entry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.title).font(.subheadline.weight(.semibold))
            Text(entry.detail).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let example = entry.example {
                HStack(spacing: 4) {
                    Text("示例：").font(.caption).foregroundStyle(.secondary)
                    Button {
                    UIPasteboard.general.string = example
                    copied = example
                } label: {
                    HStack(spacing: 4) {
                        Text(example).font(.system(.caption, design: .monospaced))
                            .lineLimit(1).truncationMode(.middle)
                        Image(systemName: copied == example ? "checkmark" : "doc.on.doc")
                            .font(.caption2)
                    }
                }
                    .buttonStyle(.plain)
                    .foregroundStyle(.blue)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 快捷指令中心（v1.4.4）

/// 远程清单 shortcuts.json（仓库根，独立文件不与推荐/推送源/桌宠清单冲突）。
/// 卡片点按跳 iCloud 分享链接一键添加（官方导入通道，不受未签名文件限制）。
struct ShortcutCard: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let detail: String?
    let category: String?
    let icon: String?
    let url: String
    let order: Int?
    /// 卡片底色样式（v1.4.7）：blue/purple/green/orange/pink/teal/red/indigo，
    /// 清单未指定时按 order 轮换，仿快捷指令彩色底增加视觉差异。
    let style: String?

    enum CodingKeys: String, CodingKey { case id, name, detail, category, icon, url, order, style }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        url = try c.decode(String.self, forKey: .url)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? url
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        order = try c.decodeIfPresent(Int.self, forKey: .order)
        style = try c.decodeIfPresent(String.self, forKey: .style)
    }

    var cardColor: Color {
        let palette: [Color] = [.blue, .purple, .green, .orange,
                                .pink, .teal, .red, .indigo]
        switch style?.lowercased() {
        case "blue": return .blue
        case "purple": return .purple
        case "green": return .green
        case "orange": return .orange
        case "pink": return .pink
        case "teal": return .teal
        case "red": return .red
        case "indigo": return .indigo
        default:
            let index = max(0, (order ?? 1) - 1) % palette.count
            return palette[index]
        }
    }
}

private struct ShortcutsFile: Codable {
    let version: Int?
    let shortcuts: [ShortcutCard]
    enum CodingKeys: String, CodingKey { case version, shortcuts }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version)
        shortcuts = try c.decodeIfPresent([ShortcutCard].self, forKey: .shortcuts) ?? []
    }
}

@MainActor
final class ShortcutCenterStore: ObservableObject {
    static let shared = ShortcutCenterStore()
    @Published private(set) var cards: [ShortcutCard] = []
    @Published private(set) var newCount = 0
    @Published private(set) var loadError: String?
    private var lastCheck: Date?
    private init() {}

    private var seenIDs: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "shortcutCenterSeenIDs") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "shortcutCenterSeenIDs") }
    }

    /// 启动/回前台调用：防缓存拉清单，有新卡片桌宠气泡提醒 + 设置红点。
    func check(force: Bool = false) async {
        if !force, let lastCheck, Date().timeIntervalSince(lastCheck) < 600 { return }
        lastCheck = Date()
        do {
            let data = try await DisplayMirror.data(
                from: "https://raw.githubusercontent.com/sngxpro3/Getipa/main/shortcuts.json",
                cacheBust: true)
            let file = try JSONDecoder().decode(ShortcutsFile.self, from: data)
            cards = file.shortcuts.sorted { ($0.order ?? 999) < ($1.order ?? 999) }
            loadError = nil
            let fresh = cards.filter { !seenIDs.contains($0.id) }
            newCount = fresh.count
            if let first = fresh.first,
               AppSettings.shared.notifyShortcutCardEnabled {
                NotificationManager.notifyInfo(
                    title: "快捷指令中心有新指令",
                    body: fresh.count > 1
                        ? "新增 \(fresh.count) 条指令，去设置 → 快捷指令中心一键添加。"
                        : "新增「\(first.name)」，去设置 → 快捷指令中心一键添加。",
                    tab: 4)
                PetManager.shared.showBubble(
                    fresh.count > 1
                        ? "快捷指令中心有 \(fresh.count) 条新指令，去设置里看看～"
                        : "快捷指令中心新增「\(first.name)」，去设置里一键添加～")
            }
        } catch {
            loadError = "清单拉取失败，下拉重试。"
        }
    }

    func markSeen() {
        seenIDs = Set(cards.map(\.id))
        newCount = 0
    }
}

struct ShortcutCenterView: View {
    @ObservedObject private var store = ShortcutCenterStore.shared

    var body: some View {
        List {
            Section {
                Text("点卡片跳 iCloud 分享链接，在快捷指令中一键添加。新增指令会在这里自动出现。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if store.cards.isEmpty {
                Section {
                    Text(store.loadError ?? "暂无指令卡片，敬请期待。")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("全部指令") {
                    ForEach(store.cards) { card in
                        Button {
                            if let url = URL(string: card.url) {
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: card.icon ?? "bolt.fill")
                                    .font(.title3)
                                    .foregroundStyle(.white)
                                    .frame(width: 36, height: 36)
                                    .background(LinearGradient(colors: [card.cardColor, card.cardColor.opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing),
                                                in: RoundedRectangle(cornerRadius: 9))
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(card.name).font(.subheadline.weight(.semibold))
                                        if let category = card.category, !category.isEmpty {
                                            Text(category).font(.caption2)
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(Color.secondary.opacity(0.15),
                                                            in: Capsule())
                                        }
                                    }
                                    if let detail = card.detail, !detail.isEmpty {
                                        Text(detail).font(.caption)
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer()
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(.blue)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(card.cardColor.opacity(0.12))
                    }
                }
            }
        }
        .navigationTitle("快捷指令中心")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.check(force: true) }
        .task {
            await store.check(force: true)
            store.markSeen()
        }
    }
}

