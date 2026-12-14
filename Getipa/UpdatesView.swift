import SwiftUI

struct UpdatesView: View {
    @ObservedObject private var library = LibraryStore.shared
    /// 待确认取消监控的项目（弹窗防误触）。
    @State private var cancelCandidate: TrackedItem?
    /// 待手动确认已装版本的项目（长按弹出版本列表）。
    @State private var versionCandidate: TrackedItem?

    var body: some View {
        NavigationView {
            Group {
                if library.tracked.isEmpty {
                    ScrollView {
                        EmptyStateView(
                            icon: "bell.badge",
                            title: "暂无监控项目",
                            message: "下载到本地、收藏，或一键转入 LCSign 的项目会自动加入监控；有新版本时这里会列出并推送本地通知。"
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
                        Section("全部监控（\(library.tracked.count)）") {
                            ForEach(library.tracked) { item in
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
            .background(Color(.systemGroupedBackground))
            .navigationTitle("更新")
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
                        library.removeTracked(item)
                    }
                    cancelCandidate = nil
                }
                Button("保留监控", role: .cancel) { cancelCandidate = nil }
            } message: {
                Text("取消后该项目从监控列表移除，不再检查更新；已下载文件和收藏不受影响。只想暂时不提醒可用「暂停监控」。")
            }
            .sheet(item: $versionCandidate) { item in
                ManualVersionPickerView(item: item)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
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

    private func updateRow(_ item: TrackedItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                RepoAvatar(urlString: item.avatarURL, fallbackKey: item.repoFullName, size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.repoFullName)
                        .font(.subheadline.weight(.semibold))
                    Text("\(item.knownTag) → \(item.latestTag ?? "")")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    if let name = item.latestAssetName {
                        Text("\(name)\(item.latestAssetSize.map { " · \(Format.fileSize($0))" } ?? "") · \(Format.date(item.latestPublishedAt))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer()
                if item.isFavorite {
                    Image(systemName: "heart.fill").foregroundStyle(.pink)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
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
                Text("该项目没有带 IPA 的 Release（仅检测到新 tag），请到 GitHub 查看。")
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

    private func trackedRow(_ item: TrackedItem) -> some View {
        HStack(spacing: 12) {
            RepoAvatar(urlString: item.avatarURL, fallbackKey: item.repoFullName, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.repoFullName)
                    .font(.subheadline.weight(.medium))
                Text(item.isPaused
                     ? "已暂停监控，已知版本 \(item.knownTag)"
                     : item.hasUpdate
                     ? "已知 \(item.knownTag)，最新 \(item.latestTag ?? "")"
                     : "已知版本 \(item.knownTag)\(item.latestTag.map { "，最新 \($0)" } ?? "")")
                    .font(.caption)
                    .foregroundStyle(item.hasUpdate && !item.isPaused ? .orange : .secondary)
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
            } else if item.isPaused {
                Badge(text: "已暂停", color: .gray)
            } else if item.hasUpdate {
                Badge(text: "有更新", color: .orange)
            }
            if !item.isSelf {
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
        .opacity(item.isPaused ? 0.55 : 1)
        .contentShape(Rectangle())
        .background(detailLink(item))
        .contextMenu { manualVersionMenu(item) }
    }

    /// 整行点击进项目版本下载详情（背景链接，行内按钮与左滑不受影响）。
    private func detailLink(_ item: TrackedItem) -> some View {
        NavigationLink {
            ProjectDetailLoaderView(owner: item.owner, repo: item.repo,
                                    fullName: item.repoFullName)
        } label: {
            EmptyView()
        }
        .opacity(0)
    }

    /// 长按菜单：手动确认已装版本。Getipa 自身版本跟随 App，禁用手动改。
    @ViewBuilder
    private func manualVersionMenu(_ item: TrackedItem) -> some View {
        if item.isSelf {
            Text("Getipa 已知版本跟随当前 App 版本")
        } else {
            Button {
                versionCandidate = item
            } label: {
                Label("手动确认已装版本", systemImage: "checkmark.seal")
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
                ToolbarItem(placement: .topBarTrailing) {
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
