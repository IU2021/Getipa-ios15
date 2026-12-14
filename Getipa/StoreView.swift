import SwiftUI

struct StoreView: View {
    @StateObject private var viewModel = StoreViewModel()
    @ObservedObject private var settings = AppSettings.shared
    /// 推荐页分页：默认显示前 10 个，上滑到底部自动再显示 10 个。
    @State private var recommendedVisibleCount = 10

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
                Button("知道了", role: .cancel) { viewModel.errorMessage = nil }
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
        }
    }

    /// 当前实际渲染的条目：热门精选全量（每批条数由设置控制），
    /// 推荐页只渲染前 recommendedVisibleCount 个，避免一次性渲染全部卡片。
    private var displayedItems: [StoreItem] {
        viewModel.track == .hot
            ? viewModel.hotItems
            : Array(viewModel.recommendedItems.prefix(recommendedVisibleCount))
    }

    @ViewBuilder
    private var content: some View {
        let items = viewModel.track == .hot ? viewModel.hotItems : viewModel.recommendedItems
        let loading = viewModel.track == .hot ? viewModel.isLoadingHot : viewModel.isLoadingRecommended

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
                            message: "根据 GitHub 仓库热度及星标数量随机推荐，每批 \(settings.hotPageSize) 个（可在「设置」调整为 3~10 个），点「换一批」换一组没看过的。",
                            colors: [.indigo, .purple]
                        )
                        if let notice = viewModel.hotNotice {
                            Label(notice, systemImage: "checkmark.circle")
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
                    } else {
                        TrackBanner(
                            icon: "seal.fill",
                            title: "少年歌行pro推荐",
                            message: "本页面是公众号少年歌行pro 甄选推荐的项目，每条都附推荐语，放心食用。",
                            colors: [.orange, .pink]
                        )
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
