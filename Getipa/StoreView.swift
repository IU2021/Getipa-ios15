import SwiftUI

struct StoreView: View {
    @StateObject private var viewModel = StoreViewModel()
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var router = ActionRouter.shared
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// 宽高双 regular（Duo 内屏 / iPad）卡片双列；窄屏单列原样。
    private var isWide: Bool {
        AdaptiveLayout.isWide(horizontal: horizontalSizeClass,
                              vertical: verticalSizeClass)
    }
    private func consumePendingTrack() {
        if let track = router.pendingStoreTrack {
            viewModel.track = track
            router.pendingStoreTrack = nil
        }
    }
    /// 推荐页分页：默认显示前 10 个，上滑到底部自动再显示 10 个。
    @State private var recommendedVisibleCount = 10
    /// 热门精选粗分类选择在 viewModel 里（viewModel.hotCategory）：
    /// 选类只过滤当前批展示，选中单类时点「换一批」只刷该类并凑满一页；
    /// 轮次洗牌的已展示集跨分类共享，一轮内看过的不重复。

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker(L10n.t("链路"), selection: $viewModel.track) {
                    ForEach(StoreViewModel.Track.allCases) { track in
                        Text(L10n.t(track.rawValue)).tag(track)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 10)

                content
            }
            .background(Color(.systemGroupedBackground))
            // iOS 26 液态玻璃下 tab 栏默认全透明悬浮；本页是 VStack+ScrollView，
            // 系统无法像 List/Form 那样自动给 tab 栏加材质背景，卡片会透过 tab 栏
            // 显示（漏底）。强制 tab 栏背景可见并用 regularMaterial 垫底修复。
            .toolbarBackground(.regularMaterial, for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
            .navigationTitle(L10n.t("Getipa 商店"))
            .onAppear { consumePendingTrack() }
            .onChange(of: router.pendingStoreTrack) { _ in consumePendingTrack() }
            .task {
                await viewModel.loadIfNeeded()
            }
            .onAppear {
                // 从设置页改完条数回来时，按新条数校准展示（不足自动扩池）。
                viewModel.storeAppeared()
            }
            .onChange(of: viewModel.track) { _ in
                recommendedVisibleCount = 10
                viewModel.storeAppeared()
            }
            .onChange(of: settings.hotPageSize) { _ in
                viewModel.applyHotPageSize()
            }
            .alert(L10n.t("提示"), isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.errorMessage = nil } }
            )) {
                if (viewModel.errorMessage ?? "").contains("额度") {
                    Button(L10n.t("去设置填 Token")) {
                        viewModel.errorMessage = nil
                        settings.selectedTab = 4
                    }
                }
                Button(L10n.t("知道了"), role: .cancel) { viewModel.errorMessage = nil }
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
        }
    }

    /// 当前实际渲染的条目：热门精选按选中分类过滤当前批（「全部」全量；
    /// 单类换一批后整批都是该类，过滤结果即整批，凑不满时少于每页条数），
    /// 推荐页只渲染前 recommendedVisibleCount 个，避免一次性渲染全部卡片。
    private var displayedItems: [StoreItem] {
        switch viewModel.track {
        case .hot:
            guard viewModel.hotCategory != .all else { return viewModel.hotItems }
            return viewModel.hotItems.filter {
                HotCategoryClassifier.classify(item: $0) == viewModel.hotCategory
            }
        case .recommended:
            return Array(viewModel.recommendedItems.prefix(recommendedVisibleCount))
        case .sources:
            return [] // 软件源页不走 StoreItem 列表，见 SourcesView
        }
    }

    /// 热门卡片：自定义源条目在卡片右上角标注来源源名小徽章，
    /// 与 GitHub/AltGallery 条目区分（推荐页条目无来源标记，不显示）。
    /// 徽章用 overlay 不占布局，卡片高度与普通条目一致、列表不跳动。
    private func hotCard(_ item: StoreItem) -> some View {
        StoreCard(item: item)
            .overlay(alignment: .topTrailing) {
                if let sourceName = item.originSourceName {
                    Label(sourceName, systemImage: "tray.full.fill")
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.teal.opacity(0.16), in: Capsule())
                        .foregroundStyle(.teal)
                        .padding(.top, 10)
                        .padding(.trailing, 12)
                        .accessibilityLabel(Text(L10n.f("来自软件源 %@", String(describing: sourceName))))
                }
            }
    }

    /// 详情路由：GitHub 型条目（含下载链接是 GitHub Release 直链的
    /// 源应用）走 GitHub 详情页；合成源条目（非 GitHub 直链）走源
    /// 应用详情页，下载/转 LCSign/收藏监控按源走，不打假仓库。
    /// 点开瞬间源已被删/应用已下架时回退兜底页（只展示已缓存的
    /// 版本信息与下载直链），不崩、不进假详情。
    @MainActor
    @ViewBuilder
    private func destination(for item: StoreItem) -> some View {
        if item.needsSourceDetail,
           let sourceURL = item.originSourceURL,
           let appKey = item.originAppKey,
           let source = SourceStore.shared.source(url: sourceURL),
           let app = source.apps.first(where: { $0.key == appKey }) {
            SourceAppDetailView(sourceURL: source.url,
                                appKey: appKey,
                                snapshotSource: source,
                                snapshotApp: app)
        } else if item.needsSourceDetail {
            SourceOriginFallbackView(item: item)
        } else {
            DetailView(item: item)
        }
    }

    /// 商店列表行：抽成独立函数，避免 storeContent 这个大 ViewBuilder
    /// 内再嵌 NavigationLink + contextMenu 条件分支把类型检查拖超时
    /// （「unable to type-check this expression in reasonable time」）。
    @ViewBuilder
    private func storeRow(_ item: StoreItem) -> some View {
        NavigationLink {
            destination(for: item)
        } label: {
            hotCard(item)
        }
        .buttonStyle(.plain)
        // 长按屏蔽/解除屏蔽：合成源条目详情走源应用页、
        // 无 GitHub 详情页的屏蔽按钮，入口统一放这里，
        // 保证屏蔽名单对源条目同样生效（推荐页不提供）。
        .contextMenu {
            hotContextMenu(for: item)
        }
    }

    @ViewBuilder
    private func hotContextMenu(for item: StoreItem) -> some View {
        if viewModel.track == .hot {
            if viewModel.blockedIDs.contains(item.id) {
                Button {
                    viewModel.unblockHotItem(item)
                } label: {
                    Label(L10n.t("解除屏蔽"), systemImage: "eye")
                }
            } else {
                Button(role: .destructive) {
                    viewModel.blockHotItem(item)
                } label: {
                    Label(L10n.t("屏蔽，不再推荐"), systemImage: "eye.slash")
                }
            }
        }
    }

    /// 热门分类筛选 chips：全部/工具/影音/游戏/系统/其他，下方一行分类 tips。
    /// 换一批进行中禁用切换，保证抽出的整批与选中类一致。
    private var hotCategoryChips: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(HotCategory.allCases) { category in
                        Button {
                            viewModel.selectHotCategory(category)
                        } label: {
                            Text(L10n.t(category.rawValue))
                                .font(.subheadline.weight(viewModel.hotCategory == category ? .bold : .regular))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(
                                    viewModel.hotCategory == category
                                        ? Color.indigo
                                        : Color(.secondarySystemGroupedBackground),
                                    in: Capsule()
                                )
                                .foregroundStyle(viewModel.hotCategory == category ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
            .disabled(viewModel.isShufflingHot)
            .opacity(viewModel.isShufflingHot ? 0.5 : 1)
            Text(L10n.t("分类由 App 自动判断，可能不准确，仅供参考"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.track {
        case .sources:
            SourcesView()
        case .hot, .recommended:
            storeContent
        }
    }

    @ViewBuilder
    private var storeContent: some View {
        let items: [StoreItem] = viewModel.track == .hot
            ? viewModel.hotItems
            : (viewModel.track == .recommended ? viewModel.recommendedItems : [])
        let loading: Bool = viewModel.track == .hot
            ? viewModel.isLoadingHot
            : (viewModel.track == .recommended ? viewModel.isLoadingRecommended : false)

        if items.isEmpty && loading {
            VStack(spacing: 12) {
                ProgressView()
                Text(viewModel.track == .hot
                     ? L10n.t("正在按热度筛选带 IPA 的项目…")
                     : L10n.t("正在加载少年歌行pro推荐…"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if items.isEmpty {
            ScrollView {
                EmptyStateView(
                    icon: "tray",
                    title: L10n.t("暂无可展示的项目"),
                    message: L10n.t("可能是网络问题或 GitHub API 额度用完。下拉刷新重试，或到「设置」填 GitHub Token 提高额度。")
                )
                .padding(.top, 60)
            }
            .refreshable {
                recommendedVisibleCount = 10
                await viewModel.refreshCurrent()
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 14) {
                    if viewModel.track == .hot {
                        TrackBanner(
                            icon: "flame.fill",
                            title: L10n.t("热门精选"),
                            message: viewModel.hotCategory == .all
                                ? L10n.f("根据 GitHub 仓库热度、AltGallery 精选与你已启用的软件源随机推荐（源应用带来源标注），每批 %@ 个（可在「设置」调整为 3~10 个），点「换一批」换一组没看过的；一轮内不重复，整池看完自动开始新一轮。", String(describing: settings.hotPageSize))
                                : L10n.f("当前只看「%@」类：点「换一批」只换该类并凑满 %@ 个，本轮看过的不会重复，该类看完一轮自动开始新一轮。", String(describing: viewModel.hotCategory.rawValue), String(describing: settings.hotPageSize)),
                            colors: [.indigo, .purple]
                        )
                        if let notice = viewModel.hotNotice {
                            Label(notice, systemImage: "info.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        HStack {
                            if viewModel.hotFromCache {
                                Label(L10n.t("本地缓存"), systemImage: "clock.arrow.circlepath")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                Task { await viewModel.shuffleHot() }
                            } label: {
                                if viewModel.isShufflingHot {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.small)
                                        Text(L10n.t("正在找新项目…"))
                                            .font(.subheadline.weight(.semibold))
                                    }
                                } else {
                                    Label(L10n.t("换一批"), systemImage: "arrow.triangle.2.circlepath")
                                        .font(.subheadline.weight(.semibold))
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(viewModel.isShufflingHot || viewModel.isLoadingHot)
                        }
                        hotCategoryChips
                    } else {
                        TrackBanner(
                            icon: "seal.fill",
                            title: L10n.t("少年歌行pro推荐"),
                            message: L10n.t("本页面是公众号少年歌行pro 甄选推荐的项目，每条都附推荐语，放心食用。"),
                            colors: [.orange, .pink]
                        )
                    }
                    if viewModel.track == .hot && viewModel.hotCategory != .all && displayedItems.isEmpty {
                        VStack(spacing: 12) {
                            EmptyStateView(
                                icon: "line.3.horizontal.decrease.circle",
                                title: L10n.f("本批没有「%@」类项目", String(describing: viewModel.hotCategory.rawValue)),
                                message: L10n.f("分类按项目标签与描述推断，本批 %@ 个项目里没有这一类。点上方「换一批」将只查找「%@」类并凑满一页，或查看全部。", String(describing: viewModel.hotItems.count), String(describing: viewModel.hotCategory.rawValue))
                            )
                            Button(L10n.t("查看全部")) { viewModel.selectHotCategory(.all) }
                                .buttonStyle(.borderedProminent)
                        }
                        .padding(.top, 24)
                    }
                    if isWide {
                        ForEach(Array(displayedItems.pairs().enumerated()),
                                id: \.offset) { _, pair in
                            HStack(alignment: .top, spacing: 14) {
                                ForEach(pair) { item in
                                    storeRow(item)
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
                        ForEach(displayedItems) { item in
                            storeRow(item)
                        }
                    }
                    if viewModel.track == .recommended && items.count > 10 {
                        if displayedItems.count < items.count {
                            Button {
                                recommendedVisibleCount += 10
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "chevron.down")
                                    Text(L10n.f("上滑加载更多（已显示 %@/%@）", String(describing: displayedItems.count), String(describing: items.count)))
                                }
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                            }
                            .buttonStyle(.plain)
                            .onAppear {
                                // 滑到底部自动再显示 10 个（LazyVStack 临近底部才创建此行）。
                                recommendedVisibleCount += 10
                            }
                        } else {
                            Text(L10n.f("已显示全部 %@ 个项目", String(describing: items.count)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 20)
            }
            .refreshable {
                recommendedVisibleCount = 10
                await viewModel.refreshCurrent()
            }
        }
    }
}

/// 合成源条目兜底详情：点开时来源源已被删除/停用或应用已从源中
/// 下架，SourceStore 里查不到最新数据。只展示热门池里缓存的版本
/// 信息与下载直链，不提供收藏监控（无源可监控），避免进假仓库详情。
private struct SourceOriginFallbackView: View {
    let item: StoreItem

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    RepoAvatar(urlString: item.repo.owner.avatarURL,
                               fallbackKey: item.id, size: 64)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.repo.name)
                            .font(.title2.weight(.bold))
                        if let sourceName = item.originSourceName {
                            Label(L10n.f("来自软件源 %@", String(describing: sourceName)),
                                  systemImage: "tray.full.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.teal)
                        }
                        Text("\(item.release.tagName) · \(Format.date(item.release.publishedAt))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                if let description = item.repo.description, !description.isEmpty {
                    Text(description)
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                Label(L10n.t("该应用的来源源已被删除、停用或应用已下架，以下为热门池中缓存的下载直链；重新添加该源后可恢复完整详情与更新监控。"),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                ForEach(item.ipaAssets) { asset in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(asset.name)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(2)
                        Text(Format.fileSize(asset.size))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let url = URL(string: asset.browserDownloadURL) {
                            Link(destination: url) {
                                Label(L10n.t("打开下载直链"), systemImage: "arrow.down.circle")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .toolbarBackground(.regularMaterial, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .navigationTitle(item.repo.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
