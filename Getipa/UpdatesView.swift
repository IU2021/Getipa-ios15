import SwiftUI

struct UpdatesView: View {
    @ObservedObject private var library = LibraryStore.shared
    /// 源条目行跳转/副标题需查源与应用，观察其变化以便刷新。
    @ObservedObject private var sourceStore = SourceStore.shared
    @ObservedObject private var downloads = DownloadManager.shared
    @ObservedObject private var router = ActionRouter.shared
    /// 待确认取消监控的项目（弹窗防误触）。
    @State private var cancelCandidate: TrackedItem?
    /// 待手动确认已装版本的项目（长按弹出版本列表）。
    @State private var versionCandidate: TrackedItem?
    /// 顶部分段：更新 / 收藏（不新增 tab）。
    @State private var segment: Segment = .updates
    /// 远程推送源清单（v1.3.6 动态跳转解析用，进页拉取，防缓存）。
    @State private var featuredSources: [FeaturedSource] = []
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// 宽高双 regular（Duo 内屏 / iPad）双列；窄屏单列原样。
    private var isWide: Bool {
        AdaptiveLayout.isWide(horizontal: horizontalSizeClass,
                              vertical: verticalSizeClass)
    }

    enum Segment: String, CaseIterable, Identifiable {
        case updates = "更新"
        case favorites = "收藏"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker(L10n.t("分段"), selection: $segment) {
                    ForEach(Segment.allCases) { option in
                        Text(option == .favorites && !library.favorites.isEmpty
                             ? L10n.f("收藏（%@）", String(describing: library.favorites.count))
                             : L10n.t(option.rawValue))
                            .tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 10)
                .task {
                    if let fetched = await FeaturedSourcesService.fetch() {
                        featuredSources = fetched
                    }
                }

                Group {
                if segment == .favorites {
                    favoritesContent
                } else if library.monitoredItems.isEmpty {
                    ScrollView {
                        EmptyStateView(
                            icon: "bell.badge",
                            title: L10n.t("暂无监控项目"),
                            message: library.favorites.isEmpty
                                ? L10n.t("下载到本地、收藏，或一键转入 LCSign 的项目会自动加入监控；有新版本时这里会列出并推送本地通知。")
                                : L10n.t("收藏的项目均已取消监控，不再检查更新；可在「收藏」段一键恢复监控。")
                        )
                        .padding(.top, 60)
                    }
                    .refreshable { await library.checkForUpdates(forceRefresh: true) }
                } else {
                    List {
                        if let message = library.lastCheckMessage {
                            Section {
                                Text(message)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if !library.updatesAvailable.isEmpty {
                            Section(L10n.f("有更新（%@）", String(describing: library.updatesAvailable.count))) {
                                if isWide {
                                    ForEach(Array(library.updatesAvailable.pairs().enumerated()),
                                            id: \.offset) { _, pair in
                                        HStack(alignment: .top, spacing: 14) {
                                            ForEach(pair) { item in
                                                updateRow(item)
                                                    .frame(maxWidth: .infinity,
                                                           alignment: .top)
                                            }
                                            if pair.count == 1 {
                                                Color.clear
                                                    .frame(maxWidth: .infinity)
                                            }
                                        }
                                    }
                                } else {
                                    ForEach(library.updatesAvailable) { item in
                                        updateRow(item)
                                    }
                                }
                            }
                        }
                        Section(L10n.f("全部监控（%@）", String(describing: library.monitoredItems.count))) {
                            if isWide {
                                ForEach(Array(library.monitoredItems.pairs().enumerated()),
                                        id: \.offset) { _, pair in
                                    HStack(alignment: .top, spacing: 14) {
                                        ForEach(pair) { item in
                                            trackedRow(item)
                                                .frame(maxWidth: .infinity,
                                                       alignment: .top)
                                        }
                                        if pair.count == 1 {
                                            Color.clear
                                                .frame(maxWidth: .infinity)
                                        }
                                    }
                                }
                            } else {
                            ForEach(library.monitoredItems) { item in
                                trackedRow(item)
                                    .swipeActions(edge: .trailing) {
                                        // 暂停/恢复与取消监控并列；
                                        // Getipa 自身为默认监控，两者都不提供。
                                        if !item.isSelf {
                                            Button(role: .destructive) {
                                                cancelCandidate = item
                                            } label: {
                                                Label(L10n.t("取消监控"), systemImage: "bell.slash.fill")
                                            }
                                            Button {
                                                library.togglePause(item)
                                                if item.isPaused {
                                                    Task { await library.checkForUpdates(forceRefresh: true) }
                                                }
                                            } label: {
                                                Label(item.isPaused ? L10n.t("恢复监控") : L10n.t("暂停监控"),
                                                      systemImage: item.isPaused ? "bell" : "bell.slash")
                                            }
                                            .tint(item.isPaused ? .green : .orange)
                                        }
                                    }
                            }
                            }
                        }
                    }
                    .refreshable { await library.checkForUpdates(forceRefresh: true) }
                }
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(segment == .favorites ? L10n.t("收藏") : L10n.t("更新"))
            .toolbarBackground(.regularMaterial, for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
            // 打开更新页时角标与待更新数对齐（冷启动已在 LibraryStore 同步）。
            .onAppear {
                library.refreshBadge()
                consumePendingFavorites()
            }
            .onChange(of: router.pendingUpdatesFavorites) { _ in
                consumePendingFavorites()
            }
            .confirmationDialog(
                L10n.f("取消监控 %@？", String(describing: cancelCandidate?.repoFullName ?? "")),
                isPresented: Binding(
                    get: { cancelCandidate != nil },
                    set: { if !$0 { cancelCandidate = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button(L10n.t("取消监控"), role: .destructive) {
                    if let item = cancelCandidate {
                        library.cancelMonitoring(item)
                    }
                    cancelCandidate = nil
                }
                Button(L10n.t("保留监控"), role: .cancel) { cancelCandidate = nil }
            } message: {
                Text(cancelCandidate?.isFavorite == true
                     ? L10n.t("取消后不再检查更新、不再提醒，并从「更新」列表移除；收藏会保留，可在「收藏」段一键恢复监控。已下载文件不受影响。只想暂时不提醒可用「暂停监控」。")
                     : L10n.t("取消后该项目从监控列表移除，不再检查更新、不再提醒；已下载文件不受影响。只想暂时不提醒可用「暂停监控」。"))
            }
            .sheet(item: $versionCandidate) { item in
                ManualVersionPickerView(item: item)
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await library.checkForUpdates(forceRefresh: true) }
                    } label: {
                        if library.isCheckingUpdates {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(library.isCheckingUpdates)
                    .accessibilityLabel(Text(L10n.t("立即检查更新")))
                }
            }
        }
    }

    private func consumePendingFavorites() {
        if router.pendingUpdatesFavorites {
            segment = .favorites
            router.pendingUpdatesFavorites = false
        }
    }

    /// 收藏段：isFavorite 项目列表，行与更新段一致（点击跳详情、长按确认版本），
    /// 额外提供取消收藏（行内按钮 + 左划）。
    @ViewBuilder
    private var favoritesContent: some View {
        if library.favorites.isEmpty {
            ScrollView {
                EmptyStateView(
                    icon: "heart",
                    title: L10n.t("还没有收藏"),
                    message: L10n.t("在项目详情页点收藏（爱心）后，项目会出现在这里并自动监控更新。")
                )
                .padding(.top, 60)
            }
            .refreshable { await library.checkForUpdates(forceRefresh: true) }
        } else {
            List {
                Section(L10n.f("我的收藏（%@）", String(describing: library.favorites.count))) {
                    if isWide {
                        ForEach(Array(library.favorites.pairs().enumerated()),
                                id: \.offset) { _, pair in
                            HStack(alignment: .top, spacing: 14) {
                                ForEach(pair) { item in
                                    trackedRow(item)
                                        .frame(maxWidth: .infinity,
                                               alignment: .top)
                                }
                                if pair.count == 1 {
                                    Color.clear.frame(maxWidth: .infinity)
                                }
                            }
                        }
                    } else {
                    ForEach(library.favorites) { item in
                        trackedRow(item)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    library.setFavorite(item, false)
                                } label: {
                                    Label(L10n.t("取消收藏"), systemImage: "heart.slash")
                                }
                                if !item.isSelf && !item.isMonitoring {
                                    Button {
                                        resumeMonitoring(item)
                                    } label: {
                                        Label(L10n.t("恢复监控"), systemImage: "bell")
                                    }
                                    .tint(.green)
                                } else if !item.isSelf {
                                    Button {
                                        library.togglePause(item)
                                        if item.isPaused {
                                            Task { await library.checkForUpdates(forceRefresh: true) }
                                        }
                                    } label: {
                                        Label(item.isPaused ? L10n.t("恢复监控") : L10n.t("暂停监控"),
                                              systemImage: item.isPaused ? "bell" : "bell.slash")
                                    }
                                    .tint(item.isPaused ? .green : .orange)
                                }
                            }
                    }
                    }
                }
            }
            .refreshable { await library.checkForUpdates(forceRefresh: true) }
        }
    }

    private func updateRow(_ item: TrackedItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                RepoAvatar(urlString: item.avatarURL, fallbackKey: item.repoFullName, size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.repoFullName)
                        .font(.subheadline.weight(.semibold))
                    Text("\(knownVersionText(item)) → \(latestVersionText(item))")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    if item.isSourceItem {
                        Text(sourceSubtitle(item))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let name = item.latestAssetName {
                        Text("\(name)\(item.latestAssetSize.map { " · \(Format.fileSize($0))" } ?? "")\(item.latestPublishedAt.map { " · \(Format.date($0))" } ?? "")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer()
                if item.isFavorite {
                    Image(systemName: "heart.fill").foregroundStyle(.pink)
                }
                if !item.isSourceItem && item.channel != .stable {
                    Badge(text: item.channel.shortName,
                          color: item.channel == .nightly ? .purple : .blue)
                }
                if canOpenDetail(item) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            VStack(spacing: 8) {
                Button {
                    LCSign.importTrackedUpdate(item)
                    library.markUpdateHandled(item)
                } label: {
                    Label(L10n.t("一键转入 LCSign 更新"), systemImage: "paperplane.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                // latestAssetIsStale：限流 Atom 兜底只有新 tag，
                // 旧直链指向旧包，禁用转入/下载防冒充新版。
                .disabled(!LCSign.isInstalled || item.latestAssetURL == nil
                          || item.latestAssetIsStale)
                HStack(spacing: 10) {
                    downloadLocalButton(item)
                    Button(L10n.t("忽略")) {
                        library.markUpdateHandled(item)
                    }
                    .buttonStyle(.bordered)
                }
            }
            if item.latestAssetIsStale {
                Text(L10n.t("GitHub API 限流中，已通过 Atom 订阅发现新版，下载直链待限流恢复后自动补全；也可先到 GitHub 查看。"))
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if item.latestAssetURL == nil {
                Text(item.isSourceItem
                     ? L10n.t("软件源里暂无可用下载链接，请到源里查看。")
                     : L10n.t("该项目没有带 IPA 的 Release（仅检测到新 tag），请到 GitHub 查看。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !LCSign.isInstalled {
                Text(L10n.t("未检测到 LCSign，无法一键转入。"))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .background(detailLink(item))
        .contextMenu { manualVersionMenu(item) }
    }

    // MARK: - 待更新下载到本地（v1.5.5）

    /// 下载到本地按钮：与转入 LCSign 并列。点击不消除待更新——
    /// 下载成功且校验通过才推进已知版本；失败/取消/校验不符保留提醒。
    @ViewBuilder
    private func downloadLocalButton(_ item: TrackedItem) -> some View {
        if let url = item.latestAssetURL,
           let progress = downloads.progressByURL[url] {
            Button {
            } label: {
                Label(L10n.f("下载中 %@%", String(describing: Int(progress.fraction * 100))),
                      systemImage: "arrow.down.circle")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(true)
        } else if alreadyDownloadedUpdate(item) {
            Button {
                router.openDownloads()
            } label: {
                Label(L10n.t("已下载到本地，去查看"), systemImage: "checkmark.circle")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        } else {
            Button {
                startUpdateDownload(item)
            } label: {
                Label(L10n.t("下载到本地"), systemImage: "arrow.down.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(item.latestAssetURL == nil || item.latestAssetIsStale)
        }
    }

    private func alreadyDownloadedUpdate(_ item: TrackedItem) -> Bool {
        guard let url = item.latestAssetURL else { return false }
        return library.downloads.contains { record in
            guard record.downloadURL == url, record.checksumOK != false
            else { return false }
            // 同链接指纹更新（源条目）：哈希不同说明本地是旧文件，
            // 不能误判已下载最新版。
            if let digest = item.latestDigest, let sha = record.sha256 {
                return sha.lowercased() == digest.lowercased()
            }
            return true
        }
    }

    private func startUpdateDownload(_ item: TrackedItem) {
        guard let url = item.latestAssetURL, !item.latestAssetIsStale else { return }
        if downloads.isDownloading(url: url) { return }
        if item.isSourceItem {
            startSourceUpdateDownload(item, url: url)
        } else {
            startGitHubUpdateDownload(item, url: url)
        }
    }

    private func startGitHubUpdateDownload(_ item: TrackedItem, url: String) {
        let previousKnown = (item.knownTag, item.knownAssetName, item.knownDigest)
        let assetName = item.latestAssetName ?? LibraryStore.fileName(of: url)
        let storeItem = StoreItem(
            repo: GHRepository(id: 0, name: item.repo, fullName: item.repoFullName,
                               owner: GHOwner(login: item.owner,
                                              avatarURL: item.avatarURL),
                               description: nil, stargazersCount: 0,
                               language: nil,
                               htmlURL: "https://github.com/\(item.repoFullName)",
                               updatedAt: nil, topics: nil),
            release: GHRelease(id: 0, tagName: item.latestTag ?? "",
                               name: nil, body: nil, draft: false,
                               prerelease: false,
                               publishedAt: item.latestPublishedAt,
                               htmlURL: "https://github.com/\(item.repoFullName)",
                               assets: []))
        let asset = GHAsset(id: 0, name: assetName,
                            size: item.latestAssetSize ?? 0,
                            browserDownloadURL: url,
                            digest: item.latestDigest.map { "sha256:" + $0 },
                            downloadCount: nil,
                            updatedAt: item.latestPublishedAt)
        downloads.startDownload(item: storeItem, asset: asset) { record in
            Task { @MainActor in
                if record.checksumOK == false {
                    // 校验不符不消除待更新（下载登记已推进 known，回滚）。
                    library.restoreKnownVersion(
                        itemID: item.id, knownTag: previousKnown.0,
                        knownAssetName: previousKnown.1,
                        knownDigest: previousKnown.2)
                    router.message = L10n.f("%@ 已下载，但 SHA256 校验不符，待更新提醒已保留。请到「已下载」删除该文件，不要签名安装。", String(describing: record.fileName))
                } else if item.isSelf {
                    // 自身新版只是下载到本地、尚未安装：提醒保留，
                    // 升级安装后 known 随 App 版本自动前进。
                    library.restoreKnownVersion(
                        itemID: item.id, knownTag: previousKnown.0,
                        knownAssetName: previousKnown.1,
                        knownDigest: previousKnown.2)
                    router.message = L10n.t("Getipa 新版已下载到本地，可在「已下载」转入签名工具安装；安装完成前更新提醒会保留。")
                } else {
                    library.markUpdateHandled(item)
                    router.message = L10n.f("%@ 已下载到本地，可在「已下载」分享或转入 LCSign 签名安装。", String(describing: record.fileName))
                }
            }
        } onFailed: { message in
            Task { @MainActor in
                if message != "下载已取消。" {
                    router.message = L10n.f("下载到本地失败：%@待更新提醒已保留，可重试。", String(describing: message))
                }
            }
        }
    }

    /// 源条目专用下载：保留源身份/镜像/指纹，成功才推进 known 与指纹；
    /// 源不在自定义源（推送源/已删除）时按条目字段构造，成功后
    /// markUpdateHandled 同步指纹，不套普通直链生成 external 记录。
    private func startSourceUpdateDownload(_ item: TrackedItem, url: String) {
        let source = item.sourceURL.flatMap { sourceStore.source(url: $0) }
        let app = source.flatMap { src in
            src.apps.first { $0.key == item.sourceAppKey }
                ?? src.apps.first {
                    item.bundleIdentifier != nil
                        && $0.bundleIdentifier?.lowercased()
                            == item.bundleIdentifier?.lowercased()
                }
        }
        let version: SourceVersion
        if let latest = app?.latestVersion, latest.downloadURL == url {
            version = latest
        } else {
            version = SourceVersion(
                version: (item.latestTag == TrackedItem.sourceFileUpdatedTag
                          ? "" : item.latestTag) ?? "",
                date: item.latestPublishedAt, downloadURL: url,
                size: item.latestAssetSize, sha256: item.latestDigest,
                fingerprint: item.latestFingerprint)
        }
        var assetName = item.latestAssetName ?? LibraryStore.fileName(of: url)
        let lower = assetName.lowercased()
        if !lower.hasSuffix(".ipa") && !lower.hasSuffix(".tipa") {
            assetName += ".ipa"
        }
        let storeItem = StoreItem(
            repo: GHRepository(id: 0, name: item.repo,
                               fullName: item.repoFullName,
                               owner: GHOwner(login: SourceTrackedID.owner,
                                              avatarURL: item.avatarURL),
                               description: nil, stargazersCount: 0,
                               language: nil, htmlURL: item.sourceURL ?? url,
                               updatedAt: nil, topics: nil),
            release: GHRelease(id: 0,
                               tagName: version.version.isEmpty
                                   ? "latest" : version.version,
                               name: nil, body: nil, draft: false,
                               prerelease: false, publishedAt: version.date,
                               htmlURL: item.sourceURL ?? url, assets: []))
        let asset = GHAsset(id: 0, name: assetName, size: version.size ?? 0,
                            browserDownloadURL: url,
                            digest: version.sha256.map { "sha256:" + $0 },
                            downloadCount: nil, updatedAt: version.date)
        downloads.startDownload(item: storeItem, asset: asset,
                                forceMirror: source?.useMirror ?? false) { record in
            Task { @MainActor in
                if record.checksumOK == false {
                    router.message = L10n.f("%@ 已下载，但 SHA256 与软件源记录不符，待更新提醒已保留。请到「已下载」删除该文件，不要签名安装。", String(describing: record.fileName))
                } else if let source, let app {
                    library.trackSourceDownloaded(source: source, app: app,
                                                  version: version)
                    router.message = L10n.f("%@ 已下载到本地，可在「已下载」分享或转入 LCSign 签名安装。", String(describing: record.fileName))
                } else {
                    library.markUpdateHandled(item)
                    router.message = L10n.f("%@ 已下载到本地，可在「已下载」分享或转入 LCSign 签名安装。", String(describing: record.fileName))
                }
            }
        } onFailed: { message in
            Task { @MainActor in
                if message != "下载已取消。" {
                    router.message = L10n.f("下载到本地失败：%@待更新提醒已保留，可重试。", String(describing: message))
                }
            }
        }
    }

    /// 一键恢复监控并立即检查一次（收藏段未监控条目）。
    private func resumeMonitoring(_ item: TrackedItem) {
        library.resumeMonitoring(item)
        Task { await library.checkForUpdates(forceRefresh: true) }
    }

    private func trackedRow(_ item: TrackedItem) -> some View {
        HStack(spacing: 12) {
            RepoAvatar(urlString: item.avatarURL, fallbackKey: item.repoFullName, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.repoFullName)
                    .font(.subheadline.weight(.medium))
                Text(trackedSubtitle(item))
                    .font(.caption)
                    .foregroundStyle(item.hasUpdate && item.isActivelyMonitored ? .orange : .secondary)
                if let checked = item.lastCheckedAt {
                    Text(L10n.f("上次检查 %@", String(describing: Format.date(checked))))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if item.isFavorite {
                Image(systemName: "heart.fill").foregroundStyle(.pink)
            }
            if !item.isSourceItem && item.channel != .stable {
                Badge(text: item.channel.shortName,
                      color: item.channel == .nightly ? .purple : .blue)
            }
            if item.isSelf {
                Badge(text: L10n.t("默认监控"), color: .indigo)
            } else if !item.isMonitoring {
                Badge(text: L10n.t("未监控"), color: .gray)
            } else if item.isPaused {
                Badge(text: L10n.t("已暂停"), color: .gray)
            } else if item.hasUpdate {
                Badge(text: L10n.t("有更新"), color: .orange)
            }
            if !item.isSelf && !item.isMonitoring {
                // 仅收藏未监控：一键恢复监控（行内按钮，左划/长按也有入口）。
                Button {
                    resumeMonitoring(item)
                } label: {
                    Label(L10n.t("恢复监控"), systemImage: "bell")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(.green)
                .accessibilityLabel(Text(L10n.t("恢复监控")))
            } else if !item.isSelf {
                Button {
                    library.togglePause(item)
                    if item.isPaused {
                        Task { await library.checkForUpdates(forceRefresh: true) }
                    }
                } label: {
                    Image(systemName: item.isPaused ? "bell" : "bell.slash")
                        .foregroundStyle(item.isPaused ? .green : .secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(item.isPaused ? L10n.t("恢复监控") : L10n.t("暂停监控"))
                Button {
                    cancelCandidate = item
                } label: {
                    Image(systemName: "xmark.circle")
                        .foregroundStyle(.red)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text(L10n.t("取消监控")))
            }
        }
        .padding(.vertical, 4)
        .opacity(item.isPaused || !item.isMonitoring ? 0.55 : 1)
        .contentShape(Rectangle())
        .background(detailLink(item))
        .contextMenu { manualVersionMenu(item) }
    }

    /// 整行点击进详情（背景链接，行内按钮与左滑不受影响）：
    /// GitHub 条目进仓库版本下载详情；源条目进源应用详情，
    /// 源已删除/应用已不在源里时行不可点（副标题会提示源已删除）。
    /// 动态跳转解析（v1.3.6）：自定义源优先（添加为我的源后自动
    /// 跟随）→ 推送源卡（未添加时解析临时源进详情）→ 皆无不可点。
    private func featuredMatch(_ item: TrackedItem) -> FeaturedSource? {
        guard let sourceURL = item.sourceURL else { return nil }
        let target = (SourceLink.unwrap(sourceURL) ?? sourceURL).lowercased()
        return featuredSources.first { $0.id == target }
    }

    @ViewBuilder
    private func detailLink(_ item: TrackedItem) -> some View {
        if item.isSourceItem {
            if let sourceURL = item.sourceURL, let appKey = item.sourceAppKey,
               let source = sourceStore.source(url: sourceURL),
               let app = sourceStore.app(sourceURL: sourceURL, key: appKey) {
                NavigationLink {
                    SourceAppDetailView(sourceURL: sourceURL,
                                        appKey: appKey,
                                        snapshotSource: source,
                                        snapshotApp: app)
                } label: {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .opacity(0)
            } else if let featured = featuredMatch(item),
                      let appKey = item.sourceAppKey {
                NavigationLink {
                    FeaturedJumpView(featured: featured, appKey: appKey)
                } label: {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .opacity(0)
            }
        } else {
            NavigationLink {
                ProjectDetailLoaderView(owner: item.owner, repo: item.repo,
                                        fullName: item.repoFullName)
            } label: {
                EmptyView()
            }
            .opacity(0)
        }
    }

    private func canOpenDetail(_ item: TrackedItem) -> Bool {
        guard item.isSourceItem else { return true }
        guard let sourceURL = item.sourceURL, let appKey = item.sourceAppKey else {
            return false
        }
        return sourceStore.app(sourceURL: sourceURL, key: appKey) != nil
            || featuredMatch(item) != nil
    }

    private func knownVersionText(_ item: TrackedItem) -> String {
        item.knownTag.isEmpty ? L10n.t("版本未知") : item.knownTag
    }

    private func latestVersionText(_ item: TrackedItem) -> String {
        guard let latestTag = item.latestTag, !latestTag.isEmpty else { return L10n.t("版本未知") }
        return latestTag
    }

    /// 源条目副标题：源名（源已删除时提示）+ 已知/最新版本。
    private func sourceSubtitle(_ item: TrackedItem) -> String {
        let sourceName: String
        if let sourceURL = item.sourceURL,
           let source = sourceStore.source(url: sourceURL) {
            sourceName = source.name
        } else if let featured = featuredMatch(item) {
            sourceName = L10n.f("推送源 · %@", String(describing: featured.name))
        } else {
            sourceName = L10n.t("源未安装到本地")
        }
        return L10n.f("%@ · 已知 %@，最新 %@", String(describing: sourceName), String(describing: knownVersionText(item)), String(describing: latestVersionText(item)))
    }

    private func trackedSubtitle(_ item: TrackedItem) -> String {
        if item.isSourceItem {
            let base = sourceSubtitle(item)
            if !item.isMonitoring { return L10n.f("未监控 · %@", String(describing: base)) }
            if item.isPaused { return L10n.f("已暂停监控 · %@", String(describing: base)) }
            return base
        }
        if !item.isMonitoring { return L10n.f("未监控，已知版本 %@", String(describing: item.knownTag)) }
        if item.isPaused { return L10n.f("已暂停监控，已知版本 %@", String(describing: item.knownTag)) }
        if item.hasUpdate { return L10n.f("已知 %@，最新 %@", String(describing: item.knownTag), String(describing: item.latestTag ?? "")) }
        return L10n.f("已知版本 %@%@", String(describing: item.knownTag), String(describing: item.latestTag.map { L10n.f("，最新 %@", String(describing: $0)) } ?? ""))
    }

    /// 发布通道子菜单（长按菜单内）：切换后立即按新通道复查一次
    /// （原始列表有缓存时只重新过滤，不重复打 API）。
    @ViewBuilder
    private func channelMenu(_ item: TrackedItem) -> some View {
        Menu {
            ForEach(ReleaseChannel.allCases) { channel in
                Button {
                    library.setChannel(item, channel: channel)
                    if item.isActivelyMonitored {
                        Task { await library.checkForUpdates(forceRefresh: true) }
                    }
                } label: {
                    Label(channel.displayName,
                          systemImage: item.channel == channel
                              ? "checkmark" : channel.systemImage)
                }
            }
        } label: {
            Label(L10n.f("发布通道：%@", String(describing: item.channel.displayName)),
                  systemImage: "antenna.radiowaves.left.and.right")
        }
    }

    /// 长按菜单：手动确认已装版本（未监控的收藏同样可用，只是不发通知）
    /// 与发布通道切换。Getipa 自身版本跟随 App，禁用手动改，
    /// 通道跟随默认通道，不单独切换。
    @ViewBuilder
    private func manualVersionMenu(_ item: TrackedItem) -> some View {
        if item.isSelf {
            Text(L10n.f("Getipa 已知版本跟随当前 App 版本，通道为%@（跟随默认通道）", String(describing: item.channel.displayName)))
        } else if item.isSourceItem {
            // 源条目无手动确认版本（靠版本/指纹自动判定），
            // 长按只保留恢复监控 / 取消收藏，并注明不支持手动选版本，
            // 免得用户长按找「手动确认已装版本」却以为功能丢了。
            Text(sourceSubtitle(item))
            Text(L10n.t("自定义源 App 暂不支持手动选择版本，更新由软件源的版本/文件指纹自动判定。"))
            if !item.isMonitoring {
                Button {
                    resumeMonitoring(item)
                } label: {
                    Label(L10n.t("恢复监控"), systemImage: "bell")
                }
            }
            if item.isFavorite {
                Button(role: .destructive) {
                    library.setFavorite(item, false)
                } label: {
                    Label(L10n.t("取消收藏"), systemImage: "heart.slash")
                }
            }
        } else {
            if !item.isMonitoring {
                Button {
                    resumeMonitoring(item)
                } label: {
                    Label(L10n.t("恢复监控"), systemImage: "bell")
                }
            }
            Button {
                versionCandidate = item
            } label: {
                Label(L10n.t("手动确认已装版本"), systemImage: "checkmark.seal")
            }
            channelMenu(item)
            if item.isFavorite {
                Button(role: .destructive) {
                    library.setFavorite(item, false)
                } label: {
                    Label(L10n.t("取消收藏"), systemImage: "heart.slash")
                }
            }
        }
    }
}

/// 手动确认已装版本：列出该仓库全部 Release 版本号，点选实际已装的那个。
/// 用于纠正「安装失败却被标记为最新、不再提醒」。
struct ManualVersionPickerView: View {
    let item: TrackedItem

    @ObservedObject private var library = LibraryStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var releases: [GHRelease] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    private var currentKnownTag: String {
        library.tracked.first { $0.id == item.id }?.knownTag ?? item.knownTag
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading && releases.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(L10n.t("正在加载版本号…"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage, releases.isEmpty {
                    VStack(spacing: 14) {
                        EmptyStateView(
                            icon: "exclamationmark.triangle",
                            title: L10n.t("版本号加载失败"),
                            message: errorMessage
                        )
                        Button(L10n.t("重试")) {
                            Task { await load() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if releases.isEmpty {
                    EmptyStateView(
                        icon: "tag",
                        title: L10n.t("没有可选择的版本"),
                        message: L10n.t("该仓库没有公开 Release，无法手动确认已装版本。")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            ForEach(releases) { release in
                                Button {
                                    library.setKnownVersion(item, release: release)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 8) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(release.tagName)
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            Text(L10n.f("%@%@", String(describing: Format.date(release.publishedAt)), String(describing: release.ipaAssets.isEmpty ? L10n.t(" · 无 IPA 资产") : "")))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if release.prerelease {
                                            Badge(text: L10n.t("预发布"), color: .orange)
                                        }
                                        if release.tagName == item.latestTag {
                                            Badge(text: L10n.t("最新"), color: .green)
                                        }
                                        if release.tagName == currentKnownTag {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(.green)
                                                .accessibilityLabel(Text(L10n.t("当前已知版本")))
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        } header: {
                            Text(L10n.t("点选你实际已安装的版本"))
                        } footer: {
                            Text(L10n.f("当前已知版本 %@。选低于最新版的版本号后，将重新显示有更新并提醒；选最新版则不再提醒。", String(describing: currentKnownTag)))
                        }
                    }
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(L10n.t("确认已装版本"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(L10n.t("取消")) { dismiss() }
                }
            }
            .task {
                if releases.isEmpty, !isLoading {
                    await load()
                }
            }
        }
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            // 列全部版本号（含预发布并标注），草稿不展示。
            let list = try await GitHubAPI.shared.releaseList(
                owner: item.owner, repo: item.repo, perPage: 100)
            releases = list.filter { !$0.draft }
        } catch is CancellationError {
            // 页面已关闭，静默。
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
        }
    }
}


/// 推送源动态跳转落点（v1.3.6）：未添加为自定义源的监控条目，
/// 点击先解析推送源为临时源，再进对应应用详情（找不到应用则
/// 进源应用列表）；详情里可一键添加为我的源，之后跳转自动跟随。
struct FeaturedJumpView: View {
    let featured: FeaturedSource
    let appKey: String
    @State private var resolved: SoftwareSource?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let source = resolved {
                if let app = source.apps.first(where: { $0.key == appKey }) {
                    SourceAppDetailView(sourceURL: source.url,
                                        appKey: appKey,
                                        snapshotSource: source,
                                        snapshotApp: app)
                } else {
                    SourceAppsView(sourceURL: source.url,
                                   snapshotSource: source,
                                   featuredNote: featured.note,
                                   featuredCategory: featured.category)
                }
            } else if let errorMessage {
                EmptyStateView(icon: "exclamationmark.triangle",
                               title: L10n.t("推送源打开失败"),
                               message: errorMessage)
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(L10n.t("正在打开推送源…"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            guard resolved == nil, errorMessage == nil else { return }
            do {
                resolved = try await SourceService.preview(
                    urlString: featured.url).source
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
        }
    }
}
