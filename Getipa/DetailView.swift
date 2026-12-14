import SwiftUI
import UIKit
#if canImport(Translation)
import Translation
#endif

struct DetailView: View {
    let item: StoreItem

    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var downloads = DownloadManager.shared
    @State private var releases: [GHRelease] = []
    @State private var isLoadingReleases = false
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
            ToolbarItemGroup(placement: .topBarTrailing) {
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
        .task {
            isBlocked = HotBlockStore.isBlocked(id: item.id)
            await loadReleases()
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

    private var releaseSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("IPA 下载")
                    .font(.headline)
                Spacer()
                if isLoadingReleases {
                    ProgressView().controlSize(.small)
                }
            }
            let shown = releases.isEmpty ? [item.release] : releases
            ForEach(shown) { release in
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Badge(text: release.tagName, color: .indigo)
                        if release.prerelease { Badge(text: "预发布", color: .orange) }
                        Text(release.displayName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Spacer()
                        Text(Format.date(release.publishedAt))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(release.ipaAssets) { asset in
                        assetRow(release: release, asset: asset)
                    }
                }
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            if !LCSign.isInstalled {
                Label("未检测到 LCSign：一键转入不可用，可先下载到本地，再用你自己的签名工具处理。",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func assetRow(release: GHRelease, asset: GHAsset) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "shippingbox.fill").foregroundStyle(.indigo)
                VStack(alignment: .leading, spacing: 2) {
                    Text(asset.name)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)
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
                        // 转入即视为已处理该版本，同步更新监控的已知版本
                        library.trackImported(item: item, release: release)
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
                        copiedMessage = "直链已复制。"
                    } label: {
                        Image(systemName: "link")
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
    private func itemWith(release: GHRelease) -> StoreItem {
        StoreItem(repo: item.repo, release: release,
                  recommendationNote: item.recommendationNote,
                  recommendationCategory: item.recommendationCategory)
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

    private func loadReleases() async {
        guard releases.isEmpty else { return }
        isLoadingReleases = true
        defer { isLoadingReleases = false }
        if let list = try? await GitHubAPI.shared.releaseList(
            owner: item.repo.ownerLogin, repo: item.repo.repoName, perPage: 10) {
            let includePrerelease = AppSettings.shared.includePrerelease
            releases = list.filter { release in
                !release.draft
                    && !release.ipaAssets.isEmpty
                    && (includePrerelease || !release.prerelease || release.id == item.release.id)
            }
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
