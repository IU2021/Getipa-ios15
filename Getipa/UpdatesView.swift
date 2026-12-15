import SwiftUI

struct UpdatesView: View {
    @ObservedObject private var library = LibraryStore.shared
    /// 源条目行跳转/副标题需查源与应用，观察其变化以便刷新。
    @ObservedObject private var sourceStore = SourceStore.shared
    /// 待确认取消监控的项目（弹窗防误触）。
    @State private var cancelCandidate: TrackedItem?
    /// 待手动确认已装版本的项目（长按弹出版本列表）。
    @State private var versionCandidate: TrackedItem?
    /// 顶部分段：更新 / 收藏（不新增 tab）。
    @State private var segment: Segment = .updates

    enum Segment: String, CaseIterable, Identifiable {
        case updates = "更新"
        case favorites = "收藏"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                Picker("分段", selection: $segment) {
                    ForEach(Segment.allCases) { option in
                        Text(option == .favorites && !library.favorites.isEmpty
                             ? "收藏（\(library.favorites.count)）"
                             : option.rawValue)
                            .tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 10)

                Group {
                if segment == .favorites {
                    favoritesContent
                } else if library.monitoredItems.isEmpty {
                    ScrollView {
                        EmptyStateView(
                            icon: "bell.badge",
                            title: "暂无监控项目",
                            message: library.favorites.isEmpty
                                ? "下载到本地、收藏，或一键转入 LCSign 的项目会自动加入监控；有新版本时这里会列出并推送本地通知。"
                                : "收藏的项目均已取消监控，不再检查更新；可在「收藏」段一键恢复监控。"
                        )
                        .padding(.top, 60)
                    }
                    .refreshable { await library.checkForUpdates() }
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
                            Section("有更新（\(library.updatesAvailable.count)）") {
                                ForEach(library.updatesAvailable) { item in
                                    updateRow(item)
                                }
                            }
                        }
                        Section("全部监控（\(library.monitoredItems.count)）") {
                            ForEach(library.monitoredItems) { item in
                                trackedRow(item)
                                    .swipeActions(edge: .trailing) {
                                        // 暂停/恢复与取消监控并列；
                                        // Getipa 自身为默认监控，两者都不提供。
                                        if !item.isSelf {
                                            Button(role: .destructive) {
                                                cancelCandidate = item
                                            } label: {
                                                Label("取消监控", systemImage: "bell.slash.fill")
                                            }
                                            Button {
                                                library.togglePause(item)
                                                if item.isPaused {
                                                    Task { await library.checkForUpdates() }
                                                }
                                            } label: {
                                                Label(item.isPaused ? "恢复监控" : "暂停监控",
                                                      systemImage: item.isPaused ? "bell" : "bell.slash")
                                            }
                                            .tint(item.isPaused ? .green : .orange)
                                        }
                                    }
                            }
                        }
                    }
                    .refreshable { await library.checkForUpdates() }
                }
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(segment == .favorites ? "收藏" : "更新")
            .confirmationDialog(
                "取消监控 \(cancelCandidate?.repoFullName ?? "")？",
                isPresented: Binding(
                    get: { cancelCandidate != nil },
                    set: { if !$0 { cancelCandidate = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("取消监控", role: .destructive) {
                    if let item = cancelCandidate {
                        library.cancelMonitoring(item)
                    }
                    cancelCandidate = nil
                }
                Button("保留监控", role: .cancel) { cancelCandidate = nil }
            } message: {
                Text(cancelCandidate?.isFavorite == true
                     ? "取消后不再检查更新、不再提醒，并从「更新」列表移除；收藏会保留，可在「收藏」段一键恢复监控。已下载文件不受影响。只想暂时不提醒可用「暂停监控」。"
                     : "取消后该项目从监控列表移除，不再检查更新、不再提醒；已下载文件不受影响。只想暂时不提醒可用「暂停监控」。")
            }
            .sheet(item: $versionCandidate) { item in
                ManualVersionPickerView(item: item)
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await library.checkForUpdates() }
                    } label: {
                        if library.isCheckingUpdates {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(library.isCheckingUpdates)
                    .accessibilityLabel("立即检查更新")
                }
            }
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
                    title: "还没有收藏",
                    message: "在项目详情页点收藏（爱心）后，项目会出现在这里并自动监控更新。"
                )
                .padding(.top, 60)
            }
            .refreshable { await library.checkForUpdates() }
        } else {
            List {
                Section("我的收藏（\(library.favorites.count)）") {
                    ForEach(library.favorites) { item in
                        trackedRow(item)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    library.setFavorite(item, false)
                                } label: {
                                    Label("取消收藏", systemImage: "heart.slash")
                                }
                                if !item.isSelf && !item.isMonitoring {
                                    Button {
                                        resumeMonitoring(item)
                                    } label: {
                                        Label("恢复监控", systemImage: "bell")
                                    }
                                    .tint(.green)
                                } else if !item.isSelf {
                                    Button {
                                        library.togglePause(item)
                                        if item.isPaused {
                                            Task { await library.checkForUpdates() }
                                        }
                                    } label: {
                                        Label(item.isPaused ? "恢复监控" : "暂停监控",
                                              systemImage: item.isPaused ? "bell" : "bell.slash")
                                    }
                                    .tint(item.isPaused ? .green : .orange)
                                }
                            }
                    }
                }
            }
            .refreshable { await library.checkForUpdates() }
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
                if canOpenDetail(item) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            HStack(spacing: 10) {
                Button {
                    LCSign.importTrackedUpdate(item)
                    library.markUpdateHandled(item)
                } label: {
                    Label("一键转入 LCSign 更新", systemImage: "paperplane.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!LCSign.isInstalled || item.latestAssetURL == nil)
                Button("忽略") {
                    library.markUpdateHandled(item)
                }
                .buttonStyle(.bordered)
            }
            if item.latestAssetURL == nil {
                Text(item.isSourceItem
                     ? "软件源里暂无可用下载链接，请到源里查看。"
                     : "该项目没有带 IPA 的 Release（仅检测到新 tag），请到 GitHub 查看。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !LCSign.isInstalled {
                Text("未检测到 LCSign，无法一键转入。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .background(detailLink(item))
        .contextMenu { manualVersionMenu(item) }
    }

    /// 一键恢复监控并立即检查一次（收藏段未监控条目）。
    private func resumeMonitoring(_ item: TrackedItem) {
        library.resumeMonitoring(item)
        Task { await library.checkForUpdates() }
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
                    Text("上次检查 \(Format.date(checked))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if item.isFavorite {
                Image(systemName: "heart.fill").foregroundStyle(.pink)
            }
            if item.isSelf {
                Badge(text: "默认监控", color: .indigo)
            } else if !item.isMonitoring {
                Badge(text: "未监控", color: .gray)
            } else if item.isPaused {
                Badge(text: "已暂停", color: .gray)
            } else if item.hasUpdate {
                Badge(text: "有更新", color: .orange)
            }
            if !item.isSelf && !item.isMonitoring {
                // 仅收藏未监控：一键恢复监控（行内按钮，左划/长按也有入口）。
                Button {
                    resumeMonitoring(item)
                } label: {
                    Label("恢复监控", systemImage: "bell")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(.green)
                .accessibilityLabel("恢复监控")
            } else if !item.isSelf {
                Button {
                    library.togglePause(item)
                    if item.isPaused {
                        Task { await library.checkForUpdates() }
                    }
                } label: {
                    Image(systemName: item.isPaused ? "bell" : "bell.slash")
                        .foregroundStyle(item.isPaused ? .green : .secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(item.isPaused ? "恢复监控" : "暂停监控")
                Button {
                    cancelCandidate = item
                } label: {
                    Image(systemName: "xmark.circle")
                        .foregroundStyle(.red)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("取消监控")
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
                    EmptyView()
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
    }

    private func knownVersionText(_ item: TrackedItem) -> String {
        item.knownTag.isEmpty ? "版本未知" : item.knownTag
    }

    private func latestVersionText(_ item: TrackedItem) -> String {
        guard let latestTag = item.latestTag, !latestTag.isEmpty else { return "版本未知" }
        return latestTag
    }

    /// 源条目副标题：源名（源已删除时提示）+ 已知/最新版本。
    private func sourceSubtitle(_ item: TrackedItem) -> String {
        let sourceName: String
        if let sourceURL = item.sourceURL,
           let source = sourceStore.source(url: sourceURL) {
            sourceName = source.name
        } else {
            sourceName = "软件源已删除"
        }
        return "\(sourceName) · 已知 \(knownVersionText(item))，最新 \(latestVersionText(item))"
    }

    private func trackedSubtitle(_ item: TrackedItem) -> String {
        if item.isSourceItem {
            let base = sourceSubtitle(item)
            if !item.isMonitoring { return "未监控 · \(base)" }
            if item.isPaused { return "已暂停监控 · \(base)" }
            return base
        }
        if !item.isMonitoring { return "未监控，已知版本 \(item.knownTag)" }
        if item.isPaused { return "已暂停监控，已知版本 \(item.knownTag)" }
        if item.hasUpdate { return "已知 \(item.knownTag)，最新 \(item.latestTag ?? "")" }
        return "已知版本 \(item.knownTag)\(item.latestTag.map { "，最新 \($0)" } ?? "")"
    }

    /// 长按菜单：手动确认已装版本（未监控的收藏同样可用，只是不发通知）。
    /// Getipa 自身版本跟随 App，禁用手动改。
    @ViewBuilder
    private func manualVersionMenu(_ item: TrackedItem) -> some View {
        if item.isSelf {
            Text("Getipa 已知版本跟随当前 App 版本")
        } else if item.isSourceItem {
            // 源条目无手动确认版本（靠版本/指纹自动判定），
            // 长按只保留恢复监控 / 取消收藏。
            Text(sourceSubtitle(item))
            if !item.isMonitoring {
                Button {
                    resumeMonitoring(item)
                } label: {
                    Label("恢复监控", systemImage: "bell")
                }
            }
            if item.isFavorite {
                Button(role: .destructive) {
                    library.setFavorite(item, false)
                } label: {
                    Label("取消收藏", systemImage: "heart.slash")
                }
            }
        } else {
            if !item.isMonitoring {
                Button {
                    resumeMonitoring(item)
                } label: {
                    Label("恢复监控", systemImage: "bell")
                }
            }
            Button {
                versionCandidate = item
            } label: {
                Label("手动确认已装版本", systemImage: "checkmark.seal")
            }
            if item.isFavorite {
                Button(role: .destructive) {
                    library.setFavorite(item, false)
                } label: {
                    Label("取消收藏", systemImage: "heart.slash")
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
        NavigationView {
            Group {
                if isLoading && releases.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在加载版本号…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage, releases.isEmpty {
                    VStack(spacing: 14) {
                        EmptyStateView(
                            icon: "exclamationmark.triangle",
                            title: "版本号加载失败",
                            message: errorMessage
                        )
                        Button("重试") {
                            Task { await load() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if releases.isEmpty {
                    EmptyStateView(
                        icon: "tag",
                        title: "没有可选择的版本",
                        message: "该仓库没有公开 Release，无法手动确认已装版本。"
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
                                            Text("\(Format.date(release.publishedAt))\(release.ipaAssets.isEmpty ? " · 无 IPA 资产" : "")")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if release.prerelease {
                                            Badge(text: "预发布", color: .orange)
                                        }
                                        if release.tagName == item.latestTag {
                                            Badge(text: "最新", color: .green)
                                        }
                                        if release.tagName == currentKnownTag {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(.green)
                                                .accessibilityLabel("当前已知版本")
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        } header: {
                            Text("点选你实际已安装的版本")
                        } footer: {
                            Text("当前已知版本 \(currentKnownTag)。选低于最新版的版本号后，将重新显示有更新并提醒；选最新版则不再提醒。")
                        }
                    }
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("确认已装版本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("取消") { dismiss() }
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
