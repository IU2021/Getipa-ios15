import SwiftUI

struct StoreView: View {
    @StateObject private var viewModel = StoreViewModel()
    @ObservedObject private var settings = AppSettings.shared
    /// 推荐页分页：默认显示前 10 个，上滑到底部自动再显示 10 个。
    @State private var recommendedVisibleCount = 10
    /// 热门精选粗分类选择在 viewModel 里（viewModel.hotCategory）：
    /// 选类只过滤当前批展示，选中单类时点「换一批」只刷该类并凑满一页，
    /// 10 小时冷却跨分类共享（同一套展示时间戳）。

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                Picker("链路", selection: $viewModel.track) {
                    ForEach(StoreViewModel.Track.allCases) { track in
                        Text(track.rawValue).tag(track)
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
            .navigationTitle("Getipa 商店")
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
            .alert("提示", isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.errorMessage = nil } }
            )) {
                if (viewModel.errorMessage ?? "").contains("额度") {
                    Button("去设置填 Token") {
                        viewModel.errorMessage = nil
                        settings.selectedTab = 4
                    }
                }
                Button("知道了", role: .cancel) { viewModel.errorMessage = nil }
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
                            Text(category.rawValue)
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
            Text("分类由 App 自动判断，可能不准确，仅供参考")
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
                     ? "正在按热度筛选带 IPA 的项目…"
                     : "正在加载少年歌行pro推荐…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if items.isEmpty {
            ScrollView {
                EmptyStateView(
                    icon: "tray",
                    title: "暂无可展示的项目",
                    message: "可能是网络问题或 GitHub API 额度用完。下拉刷新重试，或到「设置」填 GitHub Token 提高额度。"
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
                            title: "热门精选",
                            message: viewModel.hotCategory == .all
                                ? "根据 GitHub 仓库热度及星标数量随机推荐，每批 \(settings.hotPageSize) 个（可在「设置」调整为 3~10 个），点「换一批」换一组没看过的。"
                                : "当前只看「\(viewModel.hotCategory.rawValue)」类：点「换一批」只换该类并凑满 \(settings.hotPageSize) 个，10 小时内看过的不会重复；实在凑不满会显示已有数量。",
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
                                Label("本地缓存", systemImage: "clock.arrow.circlepath")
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
                                        Text("正在找新项目…")
                                            .font(.subheadline.weight(.semibold))
                                    }
                                } else {
                                    Label("换一批", systemImage: "arrow.triangle.2.circlepath")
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
                            title: "少年歌行pro推荐",
                            message: "本页面是公众号少年歌行pro 甄选推荐的项目，每条都附推荐语，放心食用。",
                            colors: [.orange, .pink]
                        )
                    }
                    if viewModel.track == .hot && viewModel.hotCategory != .all && displayedItems.isEmpty {
                        VStack(spacing: 12) {
                            EmptyStateView(
                                icon: "line.3.horizontal.decrease.circle",
                                title: "本批没有「\(viewModel.hotCategory.rawValue)」类项目",
                                message: "分类按项目标签与描述推断，本批 \(viewModel.hotItems.count) 个项目里没有这一类。点上方「换一批」将只查找「\(viewModel.hotCategory.rawValue)」类并凑满一页，或查看全部。"
                            )
                            Button("查看全部") { viewModel.selectHotCategory(.all) }
                                .buttonStyle(.borderedProminent)
                        }
                        .padding(.top, 24)
                    }
                    ForEach(displayedItems) { item in
                        NavigationLink {
                            DetailView(item: item)
                        } label: {
                            StoreCard(item: item)
                        }
                        .buttonStyle(.plain)
                    }
                    if viewModel.track == .recommended && items.count > 10 {
                        if displayedItems.count < items.count {
                            Button {
                                recommendedVisibleCount += 10
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "chevron.down")
                                    Text("上滑加载更多（已显示 \(displayedItems.count)/\(items.count)）")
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
                            Text("已显示全部 \(items.count) 个项目")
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
