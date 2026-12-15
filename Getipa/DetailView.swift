import SwiftUI
import UIKit
#if canImport(Translation)
import Translation
#endif

struct DetailView: View {
    let item: StoreItem

    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var downloads = DownloadManager.shared
    /// 历史版本 sheet 状态：打开时才拉取（perPage 100，与更新页手动确认版本一致），
    /// 不在进详情页时额外消耗 API 额度。
    @State private var showHistory = false
    @State private var historyReleases: [GHRelease] = []
    @State private var isLoadingHistory = false
    @State private var historyLoaded = false
    @State private var historyError: String?
    /// 复制直链的内联反馈（sheet 内弹 alert 会与 sheet 呈现冲突，改图标打勾）。
    @State private var copiedAssetID: Int?
    @State private var copiedMessage: String?
    @State private var notesExpanded = false
    @State private var showTranslation = false
    @State private var isBlocked = false
    @State private var showBlockConfirm = false

    private var isFavorite: Bool {
        library.isFavorite(owner: item.repo.ownerLogin, repo: item.repo.repoName)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if let note = item.recommendationNote {
                    recommendationBox(note: note)
                }
                if let description = item.repo.description, !description.isEmpty {
                    Text(description)
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                releaseSection
                if let body = item.release.body, !body.isEmpty {
                    notesSection(body)
                }
                linksSection
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(item.repo.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                // 项目分享：文本含项目名、GitHub 链接与推荐语/简介（ShareLink iOS 16 可用）。
                CompatShareLink(item: shareText) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("分享这个项目")
                // 屏蔽按钮在收藏按钮旁边：屏蔽后永不主动出现在热门精选，
                // 手动搜索仍可搜到；点选前弹窗确认防误触。
                Button {
                    if isBlocked {
                        HotBlockStore.unblock(id: item.id)
                        isBlocked = false
                        copiedMessage = "已解除屏蔽，该项目可再次出现在热门精选。"
                    } else {
                        showBlockConfirm = true
                    }
                } label: {
                    Image(systemName: isBlocked ? "eye.slash.fill" : "eye.slash")
                        .foregroundStyle(isBlocked ? .red : .primary)
                }
                .accessibilityLabel(isBlocked ? "解除屏蔽" : "屏蔽，不再推荐")
                Button {
                    library.toggleFavorite(item: item)
                } label: {
                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                        .foregroundStyle(isFavorite ? .pink : .primary)
                }
                .accessibilityLabel(isFavorite ? "取消收藏" : "收藏并关注更新")
            }
        }
        .confirmationDialog("屏蔽这个项目？", isPresented: $showBlockConfirm,
                            titleVisibility: .visible) {
            Button("屏蔽，不再推荐", role: .destructive) {
                HotBlockStore.block(id: item.id, fullName: item.repo.fullName)
                isBlocked = true
                copiedMessage = "已屏蔽，热门精选不再推荐该项目；手动搜索仍可找到，可在详情页或设置里解除屏蔽。"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("屏蔽后，\(item.repo.fullName) 将永不主动出现在热门精选；你仍可手动搜索到它。")
        }
        .sheet(isPresented: $showHistory) {
            historySheet
        }
        .task {
            isBlocked = HotBlockStore.isBlocked(id: item.id)
        }
        .alert("提示", isPresented: Binding(
            get: { copiedMessage != nil },
            set: { if !$0 { copiedMessage = nil } }
        )) {
            Button("知道了", role: .cancel) { copiedMessage = nil }
        } message: {
            Text(copiedMessage ?? "")
        }
    }

    // MARK: - 头部

    private var header: some View {
        HStack(spacing: 14) {
            RepoAvatar(urlString: item.repo.owner.avatarURL,
                       fallbackKey: item.repo.fullName, size: 68)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.repo.name)
                    .font(.title2.weight(.bold))
                Text(item.repo.fullName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Label(Format.stars(item.repo.stargazersCount), systemImage: "star.fill")
                        .foregroundStyle(.orange)
                    if let language = item.repo.language {
                        HStack(spacing: 4) {
                            Circle().fill(LanguageColor.color(for: language))
                                .frame(width: 8, height: 8)
                            Text(language)
                        }
                    }
                    Label(Format.date(item.repo.updatedAt), systemImage: "clock")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(CardPalette.gradient(for: item.repo.fullName).opacity(0.16))
        )
    }

    private func recommendationBox(note: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "seal.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text("少年歌行pro推荐")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.orange)
                Text(note).font(.body)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Release 与资产

    /// 最新版默认突出显示（绿框 +「最新版」徽标）；全部历史版本进 sheet 按需拉取。
    private var releaseSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("IPA 下载")
                .font(.headline)
            releaseCard(release: item.release, isLatest: true)
            Button {
                showHistory = true
            } label: {
                Label(historyLoaded
                      ? "查看全部版本（共 \(historyReleases.count) 个）"
                      : "查看全部版本 / 历史版本下载",
                      systemImage: "clock.arrow.circlepath")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            if !LCSign.isInstalled {
                Label("未检测到 LCSign：一键转入不可用，可先下载到本地，再用你自己的签名工具处理。",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    /// 单个版本的卡片：最新版区与历史版本 sheet 共用。
    /// 无 IPA 资产的版本明确标注不可下载（历史列表会列出这类版本）。
    private func releaseCard(release: GHRelease, isLatest: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Badge(text: release.tagName, color: .indigo)
                if isLatest { Badge(text: "最新版", color: .green) }
                if release.prerelease { Badge(text: "预发布", color: .orange) }
                Text(release.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text(Format.date(release.publishedAt))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if release.ipaAssets.isEmpty {
                Label("无 IPA 资产，不可下载", systemImage: "nosign")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(release.ipaAssets) { asset in
                    assetRow(release: release, asset: asset)
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            if isLatest {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.green.opacity(0.55), lineWidth: 1.5)
            }
        }
    }

    // MARK: - 历史版本

    /// 全部版本列表：含预发布（标注，不受设置里预发布开关影响，手动选择即知情），
    /// 草稿不展示（公开不可下载，与更新页手动确认版本一致）；
    /// 每个版本列其 IPA 资产，下载/转 LCSign/复制直链与最新版同一链路。
    private var historySheet: some View {
        NavigationView {
            Group {
                if !historyLoaded && historyError == nil {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在加载全部版本…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let historyError, historyReleases.isEmpty {
                    VStack(spacing: 14) {
                        EmptyStateView(
                            icon: "exclamationmark.triangle",
                            title: "版本列表加载失败",
                            message: historyError
                        )
                        Button("重试") {
                            Task { await loadHistory() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if historyReleases.isEmpty {
                    EmptyStateView(
                        icon: "tag",
                        title: "没有可显示的版本",
                        message: "该仓库没有公开 Release。"
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if let historyError {
                                // 已有列表时刷新失败：保留旧列表并提示，不整页报错。
                                Label("刷新失败，显示的是上次加载的列表：\(historyError)",
                                      systemImage: "exclamationmark.triangle")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                            ForEach(historyReleases) { release in
                                releaseCard(release: release,
                                            isLatest: release.id == item.release.id)
                            }
                            Text(historyFooterText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.top, 2)
                        }
                        .padding()
                    }
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("全部版本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        historyLoaded = false
                        Task { await loadHistory() }
                    } label: {
                        if isLoadingHistory {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(isLoadingHistory)
                    .accessibilityLabel("重新加载版本列表")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { showHistory = false }
                }
            }
            .task {
                await loadHistory()
            }
        }
    }

    private var historyFooterText: String {
        var text = "共 \(historyReleases.count) 个版本，含预发布（已标注）。下载历史版本会进「已下载」记录；下载或转入旧版本不会把更新监控的已知版本改低，新版提醒不受影响。"
        if historyReleases.count >= 100 {
            text += "仅显示最近 100 个版本。"
        }
        return text
    }

    private func assetRow(release: GHRelease, asset: GHAsset) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "shippingbox.fill").foregroundStyle(.indigo)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(asset.name)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(2)
                        if isDownloaded(release: release, asset: asset) {
                            Badge(text: "已下载", color: .green)
                        }
                    }
                    Text("\(Format.fileSize(asset.size)) · \(Format.date(asset.updatedAt))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if let progress = downloads.progressByURL[asset.browserDownloadURL] {
                ProgressView(value: progress.fraction)
                HStack {
                    Text("下载中 \(Int(progress.fraction * 100))%（\(Format.fileSize(progress.receivedBytes)) / \(Format.fileSize(progress.totalBytes))）\(progress.speedBytesPerSecond > 0 ? " · \(Format.speed(progress.speedBytesPerSecond))" : "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("取消") {
                        downloads.cancelDownload(url: asset.browserDownloadURL)
                    }
                    .font(.caption)
                }
            } else {
                HStack(spacing: 10) {
                    Button {
                        LCSign.importAsset(asset)
                        // 转入最新版（或比最新版还新的预发布）即视为已处理该版本，
                        // 同步更新监控的已知版本；转入历史旧版不登记，
                        // 避免把 knownTag 改低或误标「已处理」而漏掉新版提醒。
                        if shouldTrackImport(release: release) {
                            library.trackImported(item: item, release: release)
                        }
                    } label: {
                        Label("一键转入 LCSign", systemImage: "paperplane.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!LCSign.isInstalled)

                    Button {
                        downloads.startDownload(item: itemWith(release: release), asset: asset)
                    } label: {
                        Label("下载到本地", systemImage: "arrow.down.circle")
                            .font(.subheadline)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        UIPasteboard.general.string = asset.browserDownloadURL
                        copiedAssetID = asset.id
                        Task {
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            if copiedAssetID == asset.id { copiedAssetID = nil }
                        }
                    } label: {
                        Image(systemName: copiedAssetID == asset.id
                              ? "checkmark" : "link")
                            .foregroundStyle(copiedAssetID == asset.id
                                             ? .green : .primary)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("复制直链")
                }
            }
        }
        .padding(12)
        .background(Color(.tertiarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// 下载登记需要对应版本的 release 信息。
    /// 历史版本下载走同一入口：DownloadManager 完成后按该 tag 登记已下载记录，
    /// LibraryStore 的已知版本只前进不后退，旧 tag 不会把 knownTag 改低。
    private func itemWith(release: GHRelease) -> StoreItem {
        StoreItem(repo: item.repo, release: release,
                  recommendationNote: item.recommendationNote,
                  recommendationCategory: item.recommendationCategory)
    }

    /// 转入 LCSign 后是否登记监控已知版本：
    /// 最新版与比最新版还新的预发布登记；历史旧版不登记（见 assetRow 注释）。
    /// 非数字 tag 无法可靠比较时 TagCompare 恒判「有更新」，保守地不登记旧版转入。
    private func shouldTrackImport(release: GHRelease) -> Bool {
        if release.id == item.release.id { return true }
        return !TagCompare.isUpdate(latest: item.release.tagName, known: release.tagName)
    }

    /// 该版本资产是否已有本地下载记录（DownloadedItem.id 规则与 Models 一致）。
    private func isDownloaded(release: GHRelease, asset: GHAsset) -> Bool {
        let id = "\(item.repo.ownerLogin)/\(item.repo.repoName)/\(release.tagName)/\(asset.name)"
            .lowercased()
        return library.downloads.contains { $0.id == id }
    }

    // MARK: - 项目分享

    /// 分享文本：项目名、推荐语（无则简介）、最新版本与 GitHub 链接。
    private var shareText: String {
        var lines = ["\(item.repo.name)（\(item.repo.fullName)）"]
        if let note = item.recommendationNote, !note.isEmpty {
            lines.append("少年歌行pro推荐：\(Self.truncated(note))")
        } else if let description = item.repo.description, !description.isEmpty {
            lines.append(Self.truncated(description))
        }
        lines.append("最新版本：\(item.release.tagName)")
        lines.append("GitHub：\(item.repo.htmlURL)")
        lines.append("用 Getipa 可下载 IPA 并一键转入 LCSign 签名安装。")
        return lines.joined(separator: "\n")
    }

    private static func truncated(_ text: String, limit: Int = 200) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > limit ? String(trimmed.prefix(limit)) + "…" : trimmed
    }

    /// 说明粗略行数（按换行统计），决定是否需要折叠按钮。
    private func notesLineCount(_ body: String) -> Int {
        body.components(separatedBy: "\n").count
    }

    private func notesSection(_ body: String) -> some View {
        let needsCollapse = notesLineCount(body) > 30
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Release 说明（\(item.release.tagName)）")
                    .font(.headline)
                Spacer()
                translationButton(body)
            }
            Text(body)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(needsCollapse && !notesExpanded ? 30 : nil)
            if needsCollapse {
                Button {
                    withAnimation { notesExpanded.toggle() }
                } label: {
                    Label(notesExpanded ? "收起说明" : "展开全部",
                          systemImage: notesExpanded ? "chevron.up" : "chevron.down")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .modifier(NotesTranslationModifier(isPresented: $showTranslation, text: body))
    }

    @ViewBuilder
    private func translationButton(_ body: String) -> some View {
        if #available(iOS 17.4, *) {
            Button {
                showTranslation = true
            } label: {
                Label("翻译说明", systemImage: "character.bubble")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        } else {
            Text("翻译需 iOS 17.4+")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var linksSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            CompatShareLink(item: shareText) {
                Label("分享这个项目", systemImage: "square.and.arrow.up")
            }
            if let url = URL(string: item.repo.htmlURL) {
                Link(destination: url) {
                    Label("在 GitHub 查看仓库", systemImage: "safari")
                }
            }
            if let url = URL(string: item.release.htmlURL) {
                Link(destination: url) {
                    Label("在 GitHub 查看此 Release", systemImage: "tag")
                }
            }
            Text("IPA 为未签名或第三方签名包，签名与安装在 LCSign 中用你自己的证书完成。下载内容风险自担，请只安装你信任的开源项目。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// 拉取全部版本（最近 100 个，GitHub 单页上限；与更新页手动确认版本同一方法）。
    /// 含预发布与无 IPA 的版本（界面分别标注），只排除草稿。
    /// 失败不影响最新版下载区，sheet 内可重试。
    private func loadHistory() async {
        guard !isLoadingHistory, !historyLoaded else { return }
        isLoadingHistory = true
        historyError = nil
        defer { isLoadingHistory = false }
        do {
            let list = try await GitHubAPI.shared.releaseList(
                owner: item.repo.ownerLogin, repo: item.repo.repoName, perPage: 100)
            historyReleases = list.filter { !$0.draft }
            historyLoaded = true
        } catch is CancellationError {
            // sheet 已关闭，静默；下次打开重新拉取。
        } catch {
            historyError = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
        }
    }
}



/// Release 说明翻译：iOS 17.4+ 用系统 Translation 框架弹出翻译界面，低版本不挂载。
private struct NotesTranslationModifier: ViewModifier {
    @Binding var isPresented: Bool
    let text: String

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 17.4, *) {
            content.translationPresentation(isPresented: $isPresented, text: text)
        } else {
            content
        }
    }
}
