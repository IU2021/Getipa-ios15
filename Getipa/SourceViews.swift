import SwiftUI
import UIKit

// MARK: - 软件源 UI（v1.1.0）
//
// 商店第三分段「软件源」：源列表 / 添加源（预览确认）/ 源内应用 /
// 应用详情（版本下载、转 LCSign、收藏）。数据层见 Sources.swift，
// 收藏与监控登记走 LibraryStore 的 source 集成 API。

private enum SourceUI {
    static func kindColor(_ kind: SourceKind) -> Color {
        switch kind {
        case .json: return .indigo
        case .web: return .teal
        case .direct: return .orange
        }
    }

    static func kindIcon(_ kind: SourceKind) -> String {
        switch kind {
        case .json: return "list.bullet.rectangle.fill"
        case .web: return "globe"
        case .direct: return "link"
        }
    }

    /// 上次刷新时间：yyyy-MM-dd HH:mm；从未刷新返回 nil。
    static func refreshedText(_ date: Date?) -> String? {
        guard let date else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    static func isGitHubURL(_ urlString: String) -> Bool {
        let host = URL(string: urlString)?.host?.lowercased() ?? ""
        return host == "github.com" || host.hasSuffix(".github.com")
    }

    static func isHTTPURL(_ urlString: String) -> Bool {
        urlString.lowercased().hasPrefix("http://")
    }

    /// tintColor 十六进制（#RGB / #RRGGBB / #RRGGBBAA）→ Color，解析不了返回 nil。
    static func tint(_ raw: String?) -> Color? {
        guard var hex = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !hex.isEmpty else { return nil }
        if hex.hasPrefix("#") { hex.removeFirst() }
        if hex.count == 3 {
            hex = hex.map { "\($0)\($0)" }.joined()
        }
        guard hex.count == 6 || hex.count == 8,
              let value = UInt64(hex, radix: 16) else { return nil }
        let red, green, blue, alpha: Double
        if hex.count == 8 {
            red = Double((value >> 24) & 0xFF) / 255
            green = Double((value >> 16) & 0xFF) / 255
            blue = Double((value >> 8) & 0xFF) / 255
            alpha = Double(value & 0xFF) / 255
        } else {
            red = Double((value >> 16) & 0xFF) / 255
            green = Double((value >> 8) & 0xFF) / 255
            blue = Double(value & 0xFF) / 255
            alpha = 1
        }
        return Color(red: red, green: green, blue: blue, opacity: alpha)
    }

    /// 图标 / 截图 URL 按源级镜像开关改写（仅 GitHub 域名）。
    static func displayURL(_ urlString: String?, source: SoftwareSource,
                           prefix: String) -> String? {
        SourceMirror.apply(prefix: prefix, useMirror: source.useMirror, to: urlString)
    }
}

// MARK: - 源列表

struct SourcesView: View {
    /// 软件源页顶部分段（v1.3.2）：少年歌行精选源 / 自定义源。
    private enum Segment: String, CaseIterable, Identifiable {
        case featured = "少年歌行精选源"
        case custom = "自定义源"
        var id: String { rawValue }
    }

    @ObservedObject private var store = SourceStore.shared
    @ObservedObject private var router = ActionRouter.shared
    @State private var segment: Segment
    @State private var showingAddSheet = false
    /// 预置源 / 推送源一键添加：打开添加页并自动解析该地址（走预览与信任流程）。
    @State private var addSheetURL: String?
    @State private var pendingDelete: SoftwareSource?
    /// 远程推送源（featured-sources.json），初始为内置兜底。
    @State private var featuredSources: [FeaturedSource] = FeaturedSourcesService.fallback
    /// 推送源是否已尝试拉取（区分加载中与暂无推送源，避免闪烁误报）。
    @State private var featuredLoaded = false
    @State private var isLoadingFeatured = false
    /// 正在解析打开的金卡地址（防重复点击 + 卡上转圈）。
    @State private var openingFeaturedURL: String?
    @State private var featuredDetail: FeaturedDetailItem?
    @State private var featuredError: String?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// 宽高双 regular（Duo 内屏 / iPad）双列；窄屏单列原样。
    private var isWide: Bool {
        AdaptiveLayout.isWide(horizontal: horizontalSizeClass,
                              vertical: verticalSizeClass)
    }

    init() {
        // v1.3.5：软件源页默认展示少年歌行精选源（所有用户一致），
        // 自定义源在第二段手动切换。
        _segment = State(initialValue: Segment.featured)
    }

    /// 顶部分段选择器（拆出 body，降低单表达式类型检查负担）。
    private var segmentPicker: some View {
        Picker("软件源", selection: $segment) {
            ForEach(Segment.allCases) { item in
                Text(item.rawValue).tag(item)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal)
        .padding(.vertical, 10)
    }

    /// 分段内容（拆出 body，避免 VStack 内 switch + 条件分支
    /// 把类型检查拖超时，与 StoreView.content 同模式）。
    @ViewBuilder
    private var segmentContent: some View {
        switch segment {
        case .featured:
            featuredList
        case .custom:
            if store.sources.isEmpty {
                emptyState
            } else {
                sourceList
            }
        }
    }

    private func consumePendingCustomSegment() {
        if router.pendingCustomSources {
            segment = .custom
            router.pendingCustomSources = false
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            segmentPicker
            segmentContent
        }
        .background(Color(.systemGroupedBackground))
        .task {
            await loadFeatured()
        }
        // 自定义源自动刷新：切到自定义源段 / 回到本页时，
        // 只拉已启用且超过节流间隔（15 分钟）的源；下拉仍可立即全刷。
        .onChange(of: segment) { newSegment in
            guard newSegment == .custom else { return }
            Task { await store.autoRefreshStaleEnabled() }
        }
        .onAppear {
            consumePendingCustomSegment()
            guard segment == .custom else { return }
            Task { await store.autoRefreshStaleEnabled() }
        }
        .onChange(of: router.pendingCustomSources) { _ in
            consumePendingCustomSegment()
        }
        .onChange(of: scenePhase) { phase in
            guard phase == .active, segment == .custom else { return }
            Task { await store.autoRefreshStaleEnabled() }
        }
        .background(
            // iOS 16 兼容：navigationDestination(item:) 是 iOS 17 API，
            // 用隐藏 NavigationLink(isActive:) 等价实现。
            NavigationLink(
                isActive: Binding(
                    get: { featuredDetail != nil },
                    set: { if !$0 { featuredDetail = nil } }
                )
            ) {
                if let item = featuredDetail {
                    SourceAppsView(sourceURL: item.source.url,
                                   snapshotSource: item.source,
                                   featuredNote: item.note,
                                   featuredCategory: item.category)
                }
            } label: { EmptyView() }
            .hidden()
        )
        .alert("无法打开推送源", isPresented: Binding(
            get: { featuredError != nil },
            set: { if !$0 { featuredError = nil } }
        )) {
            Button("知道了", role: .cancel) { featuredError = nil }
        } message: {
            Text(featuredError ?? "")
        }
        .toolbar {
            // 精选源页不显示添加按钮，只能从给定源点添加；
            // 自定义源页保留右上角 + 添加入口。
            ToolbarItem(placement: .navigationBarTrailing) {
                if segment == .custom {
                    Button {
                        showingAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("添加软件源")
                } else {
                    EmptyView()
                }
            }
        }
        .sheet(isPresented: $showingAddSheet) {
            AddSourceSheet()
        }
        .sheet(item: Binding(
            get: { addSheetURL.map { PresetSheetItem(url: $0) } },
            set: { addSheetURL = $0?.url }
        )) { item in
            AddSourceSheet(initialURL: item.url)
        }
        .alert("删除软件源？", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )) {
            Button("删除", role: .destructive) {
                if let source = pendingDelete {
                    store.remove(source)
                }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("将删除「\(pendingDelete?.name ?? "")」的本地记录，其应用不再监控更新；已下载的文件不受影响。")
        }
    }

    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 16) {
                TrackBanner(
                    icon: "tray.full.fill",
                    title: "软件源",
                    message: "添加第三方软件源后，可在这里浏览、下载并监控更新。支持 AltStore / SideStore 源 JSON、含 .ipa 链接的网页、.ipa 直链，也可直接粘贴 altstore:// 等「添加源」链接。",
                    colors: [.teal, .blue]
                )
                EmptyStateView(
                    icon: "tray",
                    title: "还没有软件源",
                    message: "点右上角 + 或下方按钮，粘贴源链接添加。第三方源的 IPA 未经 Getipa 审核，只添加可信来源。"
                )
                Button {
                    showingAddSheet = true
                } label: {
                    Label("添加软件源", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        segment = .featured
                    }
                } label: {
                    Label("去少年歌行精选源看看", systemImage: "star.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(.orange)
            }
            .padding(.horizontal)
            .padding(.top, 14)
            .padding(.bottom, 20)
        }
        .refreshable {
            await store.refreshAllEnabled()
        }
    }

    private var sourceList: some View {
        List {
            Section {
                TrackBanner(
                    icon: "tray.full.fill",
                    title: "软件源",
                    message: "进入本页自动刷新过期源（15 分钟内不重复拉取），下拉可立即刷新全部启用源；停用的源不监控更新，但仍可浏览下载。长按或左划可刷新单个源 / 删除。",
                    colors: [.teal, .blue]
                )
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            Section {
                if isWide {
                    ForEach(Array(store.sources.pairs().enumerated()),
                            id: \.offset) { _, pair in
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(pair) { source in
                                sourceRow(source)
                                    .contextMenu {
                                        Button {
                                            refresh(source)
                                        } label: {
                                            Label("刷新此源", systemImage: "arrow.clockwise")
                                        }
                                        Button(role: .destructive) {
                                            pendingDelete = source
                                        } label: {
                                            Label("删除软件源", systemImage: "trash")
                                        }
                                    }
                                    .frame(maxWidth: .infinity,
                                           alignment: .top)
                            }
                            if pair.count == 1 {
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                    }
                } else {
                ForEach(store.sources) { source in
                    sourceRow(source)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                pendingDelete = source
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                            Button {
                                refresh(source)
                            } label: {
                                Label("刷新", systemImage: "arrow.clockwise")
                            }
                            .tint(.teal)
                        }
                        .contextMenu {
                            Button {
                                refresh(source)
                            } label: {
                                Label("刷新此源", systemImage: "arrow.clockwise")
                            }
                            Button(role: .destructive) {
                                pendingDelete = source
                            } label: {
                                Label("删除软件源", systemImage: "trash")
                            }
                        }
                }
                }
            }
        }
        .refreshable {
            await store.refreshAllEnabled()
        }
    }


    // MARK: 精选源分支（v1.3.2）

    /// 少年歌行精选源：预置 AltGallery 一键添加卡在上，远程推送源金卡在下。
    private var featuredList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                TrackBanner(
                    icon: "star.fill",
                    title: "少年歌行精选源",
                    message: "少年歌行pro 精选推荐的整源，点开看全部应用，一键添加为我的源。添加前仍会解析预览并做信任确认，只添加可信来源。",
                    colors: [.orange, .yellow]
                )
                Text("添加后的源在自定义源页面中统一使用，本精选源页面仅作为快捷安装通道。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("预设源 · 一键添加")
                    .font(.headline)
                presetCards
                HStack(spacing: 8) {
                    Text("推送源")
                        .font(.headline)
                    Spacer(minLength: 0)
                    if isLoadingFeatured {
                        ProgressView().controlSize(.small)
                    }
                }
                featuredCards
                Text("预置源为第三方聚合源，添加前会先解析预览，确认后再加入。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal)
            .padding(.top, 4)
            .padding(.bottom, 20)
        }
        .refreshable {
            await loadFeatured()
        }
    }

    /// 推送源金卡区（拆出 featuredList，降低类型检查负担）。
    @ViewBuilder
    private var featuredCards: some View {
        if featuredSources.isEmpty {
            if featuredLoaded {
                Label("暂无推送源，敬请期待。可先添加上方预设源。",
                      systemImage: "sparkles")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color.secondary.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: 14,
                                                     style: .continuous))
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在加载推送源…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
        } else if isWide {
            ForEach(Array(featuredSources.pairs().enumerated()),
                    id: \.offset) { _, pair in
                HStack(alignment: .top, spacing: 14) {
                    ForEach(pair) { featured in
                        goldCard(featured)
                            .frame(maxWidth: .infinity, alignment: .top)
                    }
                    if pair.count == 1 {
                        Color.clear.frame(maxWidth: .infinity)
                    }
                }
            }
        } else {
            ForEach(featuredSources) { featured in
                goldCard(featured)
            }
        }
    }

    private func goldCard(_ featured: FeaturedSource) -> some View {
        GoldSourceCard(
            featured: featured,
            style: FeaturedCardStyle.resolve(
                styleField: featured.style,
                index: featuredSources.firstIndex(where: { $0.id == featured.id }) ?? 0),
            isAdded: store.contains(url: featured.url),
            isOpening: openingFeaturedURL == featured.url,
            // onOpen 是普通 () -> Void 闭包，不继承主 actor 隔离；
            // openFeatured 是 @MainActor 方法，显式跳回主 actor 调用，
            // 避免同步非隔离上下文调用主 actor 方法的隔离错误。
            onOpen: {
                Task { @MainActor in
                    openFeatured(featured)
                }
            },
            onAdd: { addSheetURL = featured.url }
        )
    }

    /// 预设源一键添加卡区（拆出 featuredList，降低类型检查负担）。
    @ViewBuilder
    private var presetCards: some View {
        if isWide {
            ForEach(Array(PresetSources.all.pairs().enumerated()),
                    id: \.offset) { _, pair in
                HStack(alignment: .top, spacing: 14) {
                    ForEach(pair) { preset in
                        presetCard(preset)
                            .frame(maxWidth: .infinity, alignment: .top)
                    }
                    if pair.count == 1 {
                        Color.clear.frame(maxWidth: .infinity)
                    }
                }
            }
        } else {
            ForEach(PresetSources.all) { preset in
                presetCard(preset)
            }
        }
    }

    private func presetCard(_ preset: PresetSource) -> some View {
        presetRow(preset)
            .padding(12)
            .background(Color.secondary.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 14,
                                             style: .continuous))
    }

    /// 拉取远程推送源；失败保留已有列表（首次失败即内置兜底），
    /// 远程为空同样回落兜底。
    @MainActor
    private func loadFeatured() async {
        guard !isLoadingFeatured else { return }
        isLoadingFeatured = true
        if let fetched = await FeaturedSourcesService.fetch() {
            featuredSources = fetched.isEmpty
                ? FeaturedSourcesService.fallback : fetched
        }
        featuredLoaded = true
        isLoadingFeatured = false
    }

    /// 点金卡进源详情：已添加的直接用本地源；未添加的先解析成
    /// 临时源对象复用现有源详情页，详情里可一键添加为我的源。
    @MainActor
    private func openFeatured(_ featured: FeaturedSource) {
        if let existing = store.source(url: featured.url) {
            featuredDetail = FeaturedDetailItem(source: existing,
                                                note: featured.note,
                                                category: featured.category)
            return
        }
        guard openingFeaturedURL == nil else { return }
        openingFeaturedURL = featured.url
        Task { @MainActor in
            do {
                let preview = try await SourceService.preview(urlString: featured.url)
                featuredDetail = FeaturedDetailItem(source: preview.source,
                                                    note: featured.note,
                                                    category: featured.category)
            } catch {
                featuredError = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
            openingFeaturedURL = nil
        }
    }

    private func presetRow(_ preset: PresetSource) -> some View {
        let added = store.contains(url: preset.url)
        return HStack(spacing: 12) {
            Image(systemName: preset.icon)
                .font(.title2)
                .foregroundStyle(.indigo)
                .frame(width: 48, height: 48)
                .background(Color.indigo.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(preset.name)
                    .font(.headline)
                    .lineLimit(1)
                Text(preset.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Badge(text: preset.appCountText, color: .indigo)
            }
            Spacer(minLength: 0)
            Button(added ? "已添加" : "添加") {
                addSheetURL = preset.url
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(added)
        }
        .padding(.vertical, 2)
    }

    private func sourceRow(_ source: SoftwareSource) -> some View {
        HStack(spacing: 10) {
            NavigationLink {
                SourceAppsView(sourceURL: source.url)
            } label: {
                HStack(spacing: 12) {
                    RepoAvatar(urlString: source.iconURL,
                               fallbackKey: source.url, size: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(source.name)
                                .font(.headline)
                                .lineLimit(1)
                            Badge(text: source.kind.label,
                                  color: SourceUI.kindColor(source.kind))
                            if !source.isEnabled {
                                Badge(text: "已停用", color: .gray)
                            }
                        }
                        Text("\(source.apps.count) 个应用"
                             + (SourceUI.refreshedText(source.lastRefreshedAt)
                                .map { " · 上次刷新 \($0)" } ?? " · 尚未刷新"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if let error = source.lastError, !error.isEmpty {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 0)
                    if store.refreshingIDs.contains(source.id) {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            Toggle("", isOn: Binding(
                get: { source.isEnabled },
                set: { store.setEnabled(source, $0) }
            ))
            .labelsHidden()
            .accessibilityLabel(source.isEnabled ? "停用此源" : "启用此源")
        }
        .opacity(source.isEnabled ? 1 : 0.65)
    }

    @MainActor
    private func refresh(_ source: SoftwareSource) {
        // 去重与转圈状态统一走 SourceStore.refreshingIDs。
        Task {
            await store.refresh(source)
        }
    }
}

// MARK: - 推送源金卡（A 黑金闪卡，v1.3.2）

/// 金卡点开后的导航载荷：临时源对象 + 推送文案，复用现有源详情页。
private struct FeaturedDetailItem: Hashable, Identifiable {
    var source: SoftwareSource
    var note: String?
    var category: String?

    var id: String { source.id }
}

/// 远程推送源卡片：深底 + 金色渐变描边 + 斜向微光扫过动画，
/// 与普通单体项目卡 / 预设源卡明确区分。点卡面进源详情，
/// 右下角单独一键添加（走添加页预览与信任流程）。
/// 推送源卡 6 套酷炫样式（v1.3.5）：黑金 + 星空紫 / 翡翠绿 /
/// 熔岩红 / 极光蓝 / 珍珠白金。不同源按顺序套不同套、用尽轮换；
/// featured-sources.json 的 style 字段可优先指定。
struct FeaturedCardStyle {
    var name: String
    var accent: Color
    var lightAccent: Color
    var cream: Color
    var darkText: Color
    var backgroundTop: Color
    var backgroundBottom: Color
    var shadow: Color

    static let all: [FeaturedCardStyle] = [
        // 黑金（原 A 黑金闪卡）
        FeaturedCardStyle(
            name: "blackGold",
            accent: Color(red: 0.85, green: 0.65, blue: 0.18),
            lightAccent: Color(red: 0.98, green: 0.85, blue: 0.45),
            cream: Color(red: 0.99, green: 0.94, blue: 0.82),
            darkText: Color(red: 0.18, green: 0.12, blue: 0.02),
            backgroundTop: Color(red: 0.11, green: 0.09, blue: 0.04),
            backgroundBottom: Color(red: 0.05, green: 0.04, blue: 0.02),
            shadow: Color(red: 0.85, green: 0.65, blue: 0.18)),
        // 星空紫
        FeaturedCardStyle(
            name: "starPurple",
            accent: Color(red: 0.55, green: 0.36, blue: 0.96),
            lightAccent: Color(red: 0.82, green: 0.68, blue: 1.0),
            cream: Color(red: 0.95, green: 0.92, blue: 1.0),
            darkText: Color(red: 0.16, green: 0.08, blue: 0.32),
            backgroundTop: Color(red: 0.13, green: 0.07, blue: 0.28),
            backgroundBottom: Color(red: 0.05, green: 0.03, blue: 0.14),
            shadow: Color(red: 0.55, green: 0.36, blue: 0.96)),
        // 翡翠绿
        FeaturedCardStyle(
            name: "emerald",
            accent: Color(red: 0.10, green: 0.72, blue: 0.45),
            lightAccent: Color(red: 0.55, green: 0.95, blue: 0.72),
            cream: Color(red: 0.90, green: 0.99, blue: 0.94),
            darkText: Color(red: 0.02, green: 0.22, blue: 0.13),
            backgroundTop: Color(red: 0.03, green: 0.18, blue: 0.12),
            backgroundBottom: Color(red: 0.01, green: 0.08, blue: 0.06),
            shadow: Color(red: 0.10, green: 0.72, blue: 0.45)),
        // 熔岩红
        FeaturedCardStyle(
            name: "lava",
            accent: Color(red: 0.92, green: 0.30, blue: 0.16),
            lightAccent: Color(red: 1.0, green: 0.62, blue: 0.38),
            cream: Color(red: 1.0, green: 0.93, blue: 0.88),
            darkText: Color(red: 0.30, green: 0.07, blue: 0.02),
            backgroundTop: Color(red: 0.24, green: 0.06, blue: 0.04),
            backgroundBottom: Color(red: 0.11, green: 0.02, blue: 0.02),
            shadow: Color(red: 0.92, green: 0.30, blue: 0.16)),
        // 极光蓝
        FeaturedCardStyle(
            name: "aurora",
            accent: Color(red: 0.12, green: 0.62, blue: 0.95),
            lightAccent: Color(red: 0.52, green: 0.90, blue: 1.0),
            cream: Color(red: 0.90, green: 0.97, blue: 1.0),
            darkText: Color(red: 0.02, green: 0.16, blue: 0.30),
            backgroundTop: Color(red: 0.03, green: 0.13, blue: 0.26),
            backgroundBottom: Color(red: 0.01, green: 0.05, blue: 0.13),
            shadow: Color(red: 0.12, green: 0.62, blue: 0.95)),
        // 珍珠白金
        FeaturedCardStyle(
            name: "pearl",
            accent: Color(red: 0.72, green: 0.62, blue: 0.42),
            lightAccent: Color(red: 0.95, green: 0.88, blue: 0.70),
            cream: Color(red: 0.32, green: 0.27, blue: 0.18),
            darkText: Color(red: 0.98, green: 0.95, blue: 0.88),
            backgroundTop: Color(red: 0.99, green: 0.97, blue: 0.92),
            backgroundBottom: Color(red: 0.93, green: 0.88, blue: 0.78),
            shadow: Color(red: 0.72, green: 0.62, blue: 0.42)),
    ]

    /// style 字段优先（英文名/中文名均可），否则按顺序轮换。
    static func resolve(styleField: String?, index: Int) -> FeaturedCardStyle {
        if let field = styleField?.trimmingCharacters(in: .whitespaces).lowercased(),
           !field.isEmpty {
            let aliases: [String: String] = [
                "blackgold": "blackGold", "gold": "blackGold", "黑金": "blackGold",
                "starpurple": "starPurple", "purple": "starPurple", "星空紫": "starPurple",
                "emerald": "emerald", "green": "emerald", "翡翠绿": "emerald",
                "lava": "lava", "red": "lava", "熔岩红": "lava",
                "aurora": "aurora", "blue": "aurora", "极光蓝": "aurora",
                "pearl": "pearl", "珍珠白金": "pearl", "白金": "pearl",
            ]
            if let name = aliases[field],
               let matched = all.first(where: { $0.name == name }) {
                return matched
            }
        }
        return all[abs(index) % all.count]
    }
}

private struct GoldSourceCard: View {
    let featured: FeaturedSource
    var style: FeaturedCardStyle = FeaturedCardStyle.all[0]
    let isAdded: Bool
    let isOpening: Bool
    let onOpen: () -> Void
    let onAdd: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 微光带中心相对卡宽的偏移（-1.1 → 1.1 循环扫过，两端在卡外形成停顿）。
    @State private var sheenOffset: CGFloat = -1.1

    private var gold: Color { style.accent }
    private var lightGold: Color { style.lightAccent }
    private var cream: Color { style.cream }
    private var darkText: Color { style.darkText }
    /// 解析出的卡头像（v1.3.5 三级逻辑），nil 时文字缩略兜底。
    @State private var resolvedIconURL: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    noteBlock
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isOpening)
            bottomRow
        }
        .padding(16)
        .background(cardBackground,
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay { sheen }
        .overlay { goldBorder }
        .overlay { innerBorder }
        .shadow(color: style.shadow.opacity(0.25), radius: 10, y: 4)
        .onAppear {
            guard !reduceMotion else { return }
            sheenOffset = -1.1
            withAnimation(.linear(duration: 3.2).repeatForever(autoreverses: false)) {
                sheenOffset = 1.1
            }
        }
    }

    /// 卡片底行：分类 / 域名 + 打开中状态或一键添加按钮
    /// （拆出 body，降低单表达式类型检查负担）。
    private var bottomRow: some View {
        HStack(spacing: 8) {
            Text(bottomLeadingText)
                .font(.caption)
                .foregroundStyle(cream.opacity(0.55))
                .lineLimit(1)
            Spacer(minLength: 0)
            if isOpening {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(lightGold)
                    Text("打开中…")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(lightGold)
                }
            } else {
                Button(action: onAdd) {
                    Text(isAdded ? "已添加 ✓" : "添加为我的源 ›")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(isAdded
                                         ? cream.opacity(0.5)
                                         : lightGold)
                }
                .buttonStyle(.plain)
                .disabled(isAdded)
            }
        }
    }

    private var cardBackground: LinearGradient {
        LinearGradient(
            colors: [style.backgroundTop, style.backgroundBottom],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var goldBorder: some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .stroke(
                LinearGradient(colors: [lightGold, gold,
                                        lightGold.opacity(0.6)],
                               startPoint: .topLeading,
                               endPoint: .bottomTrailing),
                lineWidth: 1.5)
    }

    private var innerBorder: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(gold.opacity(0.35), lineWidth: 0.75)
            .padding(4)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let resolvedIconURL {
                    RepoAvatar(urlString: resolvedIconURL,
                               fallbackKey: featured.url, size: 56)
                } else {
                    Text("源")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(darkText)
                        .frame(width: 56, height: 56)
                        .background(
                            LinearGradient(colors: [lightGold, gold],
                                           startPoint: .topLeading,
                                           endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .task(id: featured.id) {
                resolvedIconURL = await FeaturedIconResolver.resolve(featured)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(featured.name)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(cream)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text("整源推荐 · 点开看全部应用")
                    .font(.caption)
                    .foregroundStyle(cream.opacity(0.65))
                badgeRow
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(lightGold.opacity(0.7))
                .padding(.top, 4)
        }
    }

    /// 头部徽章行：推送源金标 + 应用数 / 分类胶囊
    /// （拆出 header，降低单表达式类型检查负担）。
    private var badgeRow: some View {
        HStack(spacing: 6) {
            Text("★ 推送源")
                .font(.caption2.weight(.bold))
                .foregroundStyle(darkText)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    LinearGradient(colors: [lightGold, gold],
                                   startPoint: .leading,
                                   endPoint: .trailing),
                    in: Capsule())
            if let appCount = featured.appCount {
                goldCapsule("共 \(appCount) 个应用")
            }
            if let category = featured.category, !category.isEmpty {
                goldCapsule(category)
            }
        }
    }

    private func goldCapsule(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(lightGold)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.white.opacity(0.10), in: Capsule())
            .lineLimit(1)
    }

    private var noteBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("少年歌行pro推荐")
                .font(.caption.weight(.bold))
                .foregroundStyle(lightGold)
            Text(featured.note
                 ?? "少年歌行精选推荐的整源，点开查看全部应用，一键添加为我的源。")
                .font(.subheadline)
                .foregroundStyle(cream.opacity(0.92))
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.white.opacity(0.07),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// 斜向微光带：裁剪在卡片圆角内，不拦截点击。
    private var sheen: some View {
        GeometryReader { geo in
            Rectangle()
                .fill(LinearGradient(
                    colors: [.clear, Color.white.opacity(0.16), .clear],
                    startPoint: .leading, endPoint: .trailing))
                .frame(width: geo.size.width * 0.45,
                       height: geo.size.height * 1.8)
                .rotationEffect(.degrees(18))
                .position(x: geo.size.width / 2 + sheenOffset * geo.size.width,
                          y: geo.size.height / 2)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .allowsHitTesting(false)
    }

    private var bottomLeadingText: String {
        if let category = featured.category, !category.isEmpty {
            return category
        }
        return URL(string: featured.url)?.host ?? ""
    }
}

// MARK: - 添加源

private struct PresetSheetItem: Identifiable {
    var url: String
    var id: String { url }
}

private struct AddSourceSheet: View {
    /// 预置源一键添加时传入，出现后自动解析。
    var initialURL: String? = nil

    @ObservedObject private var store = SourceStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var urlText = ""
    @State private var isParsing = false
    @State private var errorMessage: String?
    @State private var preview: SoftwareSource?
    /// 网页源勾选要跟踪的条目（key 集合，默认全选）。
    @State private var selectedKeys: Set<String> = []
    /// 网页源 / 直链可编辑的应用名（key -> 名称）。
    @State private var editedNames: [String: String] = [:]
    /// http（非 https）警告确认勾选。
    @State private var httpConfirmed = false

    var body: some View {
        NavigationStack {
            Form {
                linkSection
                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.red)
                    }
                }
                if let preview {
                    previewSection(preview)
                    appsSection(preview)
                }
                trustSection
            }
            .navigationTitle("添加软件源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") { confirmAdd() }
                        .disabled(!canAdd)
                }
            }
            .onAppear {
                if let initialURL, urlText.isEmpty {
                    urlText = initialURL
                    parse()
                }
            }
            .onChange(of: urlText) { _ in
                // 链接改动后旧预览失效，避免按旧预览添加。
                preview = nil
                errorMessage = nil
                httpConfirmed = false
            }
        }
    }

    private var linkSection: some View {
        Section {
            TextField("粘贴源 JSON / 网页 / .ipa 直链，或 altstore:// 等添加源链接",
                      text: $urlText)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            HStack(spacing: 10) {
                Button {
                    if let pasted = UIPasteboard.general.string {
                        urlText = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                } label: {
                    Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
                Spacer()
                Button {
                    parse()
                } label: {
                    if isParsing {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("解析中…")
                        }
                        .font(.subheadline.weight(.semibold))
                    } else {
                        Label("解析", systemImage: "magnifyingglass")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isParsing
                          || urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } header: {
            Text("源链接")
        } footer: {
            Text("支持 AltStore / SideStore 源 JSON、含 .ipa 下载链接的普通网页、单个 .ipa 直链；altstore://、sidestore://、feather:// 等包装链接会自动解包。")
        }
    }

    @ViewBuilder
    private func previewSection(_ preview: SoftwareSource) -> some View {
        Section("预览") {
            HStack(spacing: 12) {
                RepoAvatar(urlString: preview.iconURL,
                           fallbackKey: preview.url, size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(preview.name)
                            .font(.headline)
                            .lineLimit(1)
                        Badge(text: preview.kind.label,
                              color: SourceUI.kindColor(preview.kind))
                    }
                    if let subtitle = preview.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(preview.url)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
            }
            if isDuplicate(preview) {
                Label("该源已添加过（地址相同），不能重复添加。如需更新内容，回到列表下拉刷新即可。",
                      systemImage: "info.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
            }
            if httpWarningNeeded(preview) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("该源或其下载链接使用 http（非 https）明文传输，内容可能被篡改，且系统可能拦截明文下载。",
                          systemImage: "lock.open.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                    Toggle("我了解风险，仍要添加", isOn: $httpConfirmed)
                        .font(.subheadline)
                }
            }
        }
    }

    @ViewBuilder
    private func appsSection(_ preview: SoftwareSource) -> some View {
        Section {
            if preview.kind == .web && preview.apps.count > 1 {
                HStack {
                    Text("已选 \(selectedKeys.count)/\(preview.apps.count) 个")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("全选") {
                        selectedKeys = Set(preview.apps.map(\.key))
                    }
                    .font(.caption)
                    Button("全不选") {
                        selectedKeys = []
                    }
                    .font(.caption)
                }
            }
            ForEach(preview.apps) { app in
                appPreviewRow(preview: preview, app: app)
            }
        } header: {
            Text(preview.kind == .web
                 ? "选择要跟踪的应用（\(preview.apps.count) 个）"
                 : "包含的应用（\(preview.apps.count) 个）")
        } footer: {
            if preview.kind == .web {
                Text("网页源只跟踪勾选的条目，之后页面新增的链接不会自动加入；应用名可改，方便在更新列表里识别。")
            } else if preview.kind == .direct {
                Text("直链源靠文件指纹（ETag / 修改时间 / 大小）判断更新；应用名可改。")
            } else {
                Text("JSON 源将跟踪源内全部应用，刷新时与源内容同步。")
            }
        }
    }

    @ViewBuilder
    private func appPreviewRow(preview: SoftwareSource, app: SourceApp) -> some View {
        HStack(spacing: 10) {
            if preview.kind == .web && preview.apps.count > 1 {
                Button {
                    if selectedKeys.contains(app.key) {
                        selectedKeys.remove(app.key)
                    } else {
                        selectedKeys.insert(app.key)
                    }
                } label: {
                    Image(systemName: selectedKeys.contains(app.key)
                          ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selectedKeys.contains(app.key)
                                         ? Color.teal : Color.secondary)
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(selectedKeys.contains(app.key) ? "取消勾选" : "勾选")
            }
            RepoAvatar(urlString: app.iconURL, fallbackKey: app.key, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                if preview.kind == .web || preview.kind == .direct {
                    TextField("应用名", text: Binding(
                        get: { editedNames[app.key] ?? app.name },
                        set: { editedNames[app.key] = $0 }
                    ))
                    .font(.subheadline.weight(.medium))
                    .autocorrectionDisabled()
                } else {
                    Text(app.name)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                }
                Text(appDetailText(app))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .opacity(preview.kind == .web && preview.apps.count > 1
                 && !selectedKeys.contains(app.key) ? 0.45 : 1)
    }

    private var trustSection: some View {
        Section {
            Label("第三方软件源提供的 IPA 未经 Getipa 审核，安全性请自行判断，只添加可信来源。下载后如源提供了 SHA256，Getipa 会自动校验；校验不通过的文件不要签名安装。",
                  systemImage: "shield.lefthalf.filled")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("信任提醒")
        }
    }

    // MARK: 逻辑

    private func appDetailText(_ app: SourceApp) -> String {
        var parts: [String] = []
        if let latest = app.latestVersion {
            parts.append(latest.displayVersion)
            if let size = latest.size, size > 0 {
                parts.append(Format.fileSize(size))
            }
        }
        if let bundleID = app.bundleIdentifier, !bundleID.isEmpty {
            parts.append(bundleID)
        } else if let developer = app.developerName, !developer.isEmpty {
            parts.append(developer)
        }
        return parts.joined(separator: " · ")
    }

    private func isDuplicate(_ preview: SoftwareSource) -> Bool {
        store.contains(url: preview.url)
    }

    /// 源地址或所选应用的任一下载链接为 http 时需要风险确认。
    private func httpWarningNeeded(_ preview: SoftwareSource) -> Bool {
        if SourceUI.isHTTPURL(preview.url) { return true }
        return selectedApps(in: preview).contains { app in
            app.versions.contains { SourceUI.isHTTPURL($0.downloadURL) }
        }
    }

    /// 最终要写入的条目：网页源按勾选，JSON / 直链全量。
    private func selectedApps(in preview: SoftwareSource) -> [SourceApp] {
        guard preview.kind == .web else { return preview.apps }
        return preview.apps.filter { selectedKeys.contains($0.key) }
    }

    private var canAdd: Bool {
        guard let preview, !isParsing else { return false }
        if isDuplicate(preview) { return false }
        if selectedApps(in: preview).isEmpty { return false }
        if httpWarningNeeded(preview) && !httpConfirmed { return false }
        return true
    }

    @MainActor
    private func parse() {
        let input = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, !isParsing else { return }
        isParsing = true
        errorMessage = nil
        preview = nil
        Task {
            do {
                let result = try await SourceService.preview(urlString: input)
                preview = result.source
                selectedKeys = Set(result.source.apps.map(\.key))
                editedNames = Dictionary(uniqueKeysWithValues:
                    result.source.apps.map { ($0.key, $0.name) })
                httpConfirmed = false
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
            isParsing = false
        }
    }

    @MainActor
    private func confirmAdd() {
        guard let preview, canAdd else { return }
        var source = preview
        source.apps = selectedApps(in: preview).map { app in
            var app = app
            if preview.kind == .web || preview.kind == .direct {
                let edited = (editedNames[app.key] ?? app.name)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !edited.isEmpty { app.name = edited }
            }
            return app
        }
        // 直链源名跟随改后的应用名，列表里一眼可认。
        if preview.kind == .direct, let first = source.apps.first {
            source.name = first.name
        }
        source.isEnabled = true
        source.lastError = nil
        store.add(source)
        dismiss()
    }
}

// MARK: - 源内应用列表

struct SourceAppsView: View {
    let sourceURL: String
    /// 少年歌行精选源推送文案（金卡进入时传入，普通源为空）。
    let featuredNote: String?
    let featuredCategory: String?

    @ObservedObject private var store = SourceStore.shared
    @ObservedObject private var settings = AppSettings.shared
    /// 未添加的精选源临时对象（v1.3.2）：不在 SourceStore 里也能浏览，
    /// 添加后自动切换为 store 里的正式条目。
    @State private var snapshot: SoftwareSource?
    @State private var showingAddSheet = false
    @State private var isRefreshing = false
    /// 源内搜索（名称 / 副标题 / 开发者）。
    @State private var searchText = ""
    /// 选中的分类原始值；nil = 全部。
    @State private var selectedCategory: String?
    /// 源公告是否展开全部；默认折叠只显示最新 3 条，避免公告过长挡住应用列表。
    @State private var newsExpanded = false
    /// 源内列表排序（v1.3.0），选择持久化。
    @AppStorage("sourceAppSort") private var sortRaw = SourceAppSort.updated.rawValue
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// 宽高双 regular（Duo 内屏 / iPad）双列；窄屏单列原样。
    private var isWide: Bool {
        AdaptiveLayout.isWide(horizontal: horizontalSizeClass,
                              vertical: verticalSizeClass)
    }
    private var sort: SourceAppSort { SourceAppSort(rawValue: sortRaw) ?? .updated }

    init(sourceURL: String,
         snapshotSource: SoftwareSource? = nil,
         featuredNote: String? = nil,
         featuredCategory: String? = nil) {
        self.sourceURL = sourceURL
        self.featuredNote = featuredNote
        self.featuredCategory = featuredCategory
        _snapshot = State(initialValue: snapshotSource)
    }

    private var source: SoftwareSource? {
        store.source(url: sourceURL) ?? snapshot
    }

    /// 是否已添加为我的源（临时快照不算）。
    private var isInStore: Bool {
        store.source(url: sourceURL) != nil
    }

    var body: some View {
        Group {
            if let source {
                appList(source)
            } else {
                ScrollView {
                    EmptyStateView(
                        icon: "tray",
                        title: "软件源不存在",
                        message: "该源可能已被删除。返回列表重新添加即可。"
                    )
                    .padding(.top, 60)
                }
            }
        }
        .navigationTitle(source?.name ?? "软件源")
        .navigationBarTitleDisplayMode(.inline)
        // 进详情自动刷新：已添加源过期（15 分钟）才拉，停用源也刷；
        // 未添加的临时快照刚解析完，不重复拉取。手动按钮 / 下拉不受节流限。
        .task(id: sourceURL) {
            guard let current = store.source(url: sourceURL) else { return }
            await store.autoRefreshIfStale(current)
        }
        .onChange(of: scenePhase) { phase in
            guard phase == .active,
                  let current = store.source(url: sourceURL) else { return }
            Task { await store.autoRefreshIfStale(current) }
        }
        .toolbarBackground(.regularMaterial, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .sheet(isPresented: $showingAddSheet) {
            if let source {
                AddSourceSheet(initialURL: source.url)
            }
        }
    }

    /// 该源出现过的分类（按应用数降序）。
    private func categories(_ source: SoftwareSource) -> [(raw: String, count: Int)] {
        var counts: [String: Int] = [:]
        for app in source.apps {
            if let category = app.category, !category.isEmpty {
                counts[category, default: 0] += 1
            }
        }
        return counts.map { (raw: $0.key, count: $0.value) }
            .sorted { $0.count > $1.count }
    }

    private func filteredApps(_ source: SoftwareSource) -> [SourceApp] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return sort.sorted(source.apps.filter { app in
            if let selectedCategory, app.category != selectedCategory {
                return false
            }
            guard !query.isEmpty else { return true }
            let haystack = [app.name, app.subtitle ?? "", app.developerName ?? ""]
                .joined(separator: " ").lowercased()
            return haystack.contains(query)
        })
    }

    private func appLink(_ app: SourceApp,
                         source: SoftwareSource) -> some View {
        NavigationLink {
            SourceAppDetailView(sourceURL: source.url,
                                appKey: app.key,
                                snapshotSource: source,
                                snapshotApp: app)
        } label: {
            appRow(app, source: source)
        }
    }

    private func appList(_ source: SoftwareSource) -> some View {
        let filtered = filteredApps(source)
        let featured = sort.sorted(source.apps.filter { $0.isFeatured })
        let showFeatured = searchText.trimmingCharacters(in: .whitespaces).isEmpty
            && selectedCategory == nil && !featured.isEmpty
        return List {
            Section {
                header(source)
            }
            if !source.news.isEmpty {
                newsSection(source)
            }
            if showFeatured {
                Section {
                    if isWide {
                        ForEach(Array(featured.pairs().enumerated()),
                                id: \.offset) { _, pair in
                            HStack(alignment: .top, spacing: 14) {
                                ForEach(pair) { app in
                                    appLink(app, source: source)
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
                        ForEach(featured) { app in
                            appLink(app, source: source)
                        }
                    }
                } header: {
                    Text("精选推荐")
                }
            }
            Section {
                if source.apps.isEmpty {
                    Text("该源暂无应用条目，下拉刷新试试。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else if filtered.isEmpty {
                    Text("没有符合搜索 / 分类的应用，换个关键词试试。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else if isWide {
                    ForEach(Array(filtered.pairs().enumerated()),
                            id: \.offset) { _, pair in
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(pair) { app in
                                appLink(app, source: source)
                                    .frame(maxWidth: .infinity,
                                           alignment: .top)
                            }
                            if pair.count == 1 {
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                    }
                } else {
                    ForEach(filtered) { app in
                        appLink(app, source: source)
                    }
                }
            } header: {
                Text(filtered.count == source.apps.count
                     ? "应用（\(source.apps.count) 个）"
                     : "应用（\(filtered.count)/\(source.apps.count) 个）")
            }
        }
        .searchable(text: $searchText, prompt: "搜索名称 / 开发者")
        .refreshable {
            await refreshCurrent(source)
        }
        // 分类 chips + 排序菜单吸顶：滚动时始终可见，选分类后应用变化就在眼前。
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 8) {
                if categories(source).count > 1 {
                    categoryChips(source)
                } else {
                    Spacer(minLength: 0)
                }
                sortMenu
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.regularMaterial)
        }
    }

    /// 源公告（news）：标题 / 日期 / 图片，点击打开链接（页面链接不套镜像）。
    /// 默认只显示最新 3 条，点「展开全部公告」才展开（最多 10 条）。
    @ViewBuilder
    private func newsSection(_ source: SoftwareSource) -> some View {
        Section {
            ForEach(source.news.prefix(newsExpanded ? 10 : 3)) { item in
                newsRow(item, source: source)
            }
            if source.news.count > 3 {
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        newsExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(newsExpanded
                             ? "收起公告"
                             : "展开全部公告（共 \(min(source.news.count, 10)) 条）")
                        Image(systemName: newsExpanded
                              ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                    }
                    .font(.subheadline.weight(.medium))
                }
            }
        } header: {
            Text("源公告")
        }
    }

    @ViewBuilder
    private func newsRow(_ item: SourceNews, source: SoftwareSource) -> some View {
        let row = HStack(spacing: 12) {
            if let imageURL = SourceUI.displayURL(item.imageURL, source: source, prefix: settings.mirrorPrefix),
               let url = URL(string: imageURL) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        Color.secondary.opacity(0.15)
                    }
                }
                .frame(width: 64, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                if let caption = item.caption, !caption.isEmpty {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if let date = item.date {
                    Text(Format.date(date))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if item.url != nil {
                Image(systemName: "arrow.up.right.square")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        if let link = item.url, let url = URL(string: link) {
            Link(destination: url) { row }
                .foregroundStyle(.primary)
        } else {
            row
        }
    }

    /// 排序菜单（v1.3.0）：最新更新 / 名称 / 大小，与搜索、分类叠加。
    private var sortMenu: some View {
        Menu {
            ForEach(SourceAppSort.allCases, id: \.rawValue) { option in
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        sortRaw = option.rawValue
                    }
                } label: {
                    if option == sort {
                        Label(option.label, systemImage: "checkmark")
                    } else {
                        Label(option.label, systemImage: option.icon)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.up.arrow.down")
                Text(sort.label)
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.secondary.opacity(0.15), in: Capsule())
            .foregroundStyle(.primary)
        }
        .accessibilityLabel("排序方式：\(sort.label)")
    }

    /// 分类 chips（动态生成，含「全部」）。
    @ViewBuilder
    private func categoryChips(_ source: SoftwareSource) -> some View {
        let cats = categories(source)
        if cats.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip(title: "全部", count: source.apps.count,
                         selected: selectedCategory == nil) {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            selectedCategory = nil
                            // 选分类时自动收起公告，视线直接落到应用列表。
                            newsExpanded = false
                        }
                    }
                    ForEach(cats, id: \.raw) { cat in
                        chip(title: SourceCategory.label(cat.raw), count: cat.count,
                             selected: selectedCategory == cat.raw) {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                selectedCategory = selectedCategory == cat.raw ? nil : cat.raw
                                newsExpanded = false
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func chip(title: String, count: Int, selected: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("\(title) \(count)")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(selected ? Color.indigo : Color.secondary.opacity(0.15),
                            in: Capsule())
                .foregroundStyle(selected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func header(_ source: SoftwareSource) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                RepoAvatar(urlString: source.iconURL,
                           fallbackKey: source.url, size: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(source.name)
                        .font(.title3.weight(.bold))
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Badge(text: source.kind.label,
                              color: SourceUI.kindColor(source.kind))
                        if !source.isEnabled {
                            Badge(text: "已停用 · 不监控更新", color: .gray)
                        }
                    }
                    if let subtitle = source.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            Text(source.url)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if let refreshed = SourceUI.refreshedText(source.lastRefreshedAt) {
                Text("上次刷新：\(refreshed)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error = source.lastError, !error.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if featuredNote != nil || featuredCategory != nil || !isInStore {
                featuredBanner(source)
            }
            sourceActions(source)
            // 分类 chips 已移到列表顶部吸顶（safeAreaInset），此处不再重复。
        }
        .padding(.vertical, 4)
    }

    /// 源头动作区：刷新按钮 + 监控 / 镜像开关（未添加的临时源不显示开关）。
    /// 拆出 header，降低单表达式类型检查负担。
    private func sourceActions(_ source: SoftwareSource) -> some View {
        // 自动刷新与手动刷新共用「刷新中」状态，事事有回应。
        let refreshing = isRefreshing || store.refreshingIDs.contains(source.id)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                refresh(source)
            } label: {
                if refreshing {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("刷新中…")
                    }
                    .font(.subheadline.weight(.semibold))
                } else {
                    Label("刷新此源", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                }
            }
            .buttonStyle(.bordered)
            .disabled(refreshing)
            if isInStore {
                Toggle(source.isEnabled ? "监控更新中" : "已停用监控",
                       isOn: Binding(
                        get: { source.isEnabled },
                        set: { store.setEnabled(source, $0) }
                       ))
                    .font(.subheadline)
                Toggle("下载走镜像", isOn: Binding(
                    get: { source.useMirror },
                    set: { store.setUseMirror(source, $0) }
                ))
                .font(.subheadline)
                Text(source.useMirror
                     ? (settings.hasMirrorPrefix
                        ? "该源的 GitHub 下载 / 图标链接将套用设置里的镜像前缀（\(settings.mirrorPrefix)）。"
                        : "尚未填写镜像前缀：到「设置」填好镜像前缀后此开关才生效。")
                     : "开启后，该源的 GitHub 下载 / 图标链接套用设置里的镜像前缀，适合直连慢的源。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func appRow(_ app: SourceApp, source: SoftwareSource) -> some View {
        HStack(spacing: 12) {
            RepoAvatar(urlString: SourceUI.displayURL(app.iconURL, source: source, prefix: settings.mirrorPrefix),
                       fallbackKey: app.key, size: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name)
                    .font(.headline)
                    .lineLimit(1)
                if let line = developerLine(app) {
                    Text(line)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    if let latest = app.latestVersion {
                        Badge(text: latest.displayVersion, color: .indigo)
                        if let updated = Format.relativeDate(latest.date) {
                            Badge(text: "\(updated)更新", color: .gray)
                        }
                        if let size = latest.size, size > 0 {
                            Badge(text: Format.fileSize(size), color: .teal)
                        }
                    } else {
                        Badge(text: "无版本", color: .gray)
                    }
                    if app.versions.count > 1 {
                        Badge(text: "\(app.versions.count) 个版本", color: .purple)
                    }
                    if app.isFeatured {
                        Badge(text: "精选", color: .orange)
                    }
                    if let category = app.category, !category.isEmpty {
                        Badge(text: SourceCategory.label(category),
                              color: SourceUI.tint(app.tintColor) ?? .gray)
                    }
                }
                if let bundleID = app.bundleIdentifier, !bundleID.isEmpty {
                    Text(bundleID)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    private func developerLine(_ app: SourceApp) -> String? {
        let parts = [app.developerName, app.subtitle]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 精选源横幅：推荐语 + 一键添加为我的源（走添加页预览与信任流程）；
    /// 已添加则显示已添加状态。
    private func featuredBanner(_ source: SoftwareSource) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(featuredCategory.map { "少年歌行精选源 · \($0)" }
                  ?? "少年歌行精选源",
                  systemImage: "star.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.orange)
            if let featuredNote, !featuredNote.isEmpty {
                Text(featuredNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isInStore {
                Label("已添加为我的源", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
            } else {
                Button {
                    showingAddSheet = true
                } label: {
                    Label("添加为我的源", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                Text("少年歌行随机推送 · 点开即用 · 随时轮换，长期使用请添加至自定义源")
                    .font(.caption2)
                    .foregroundStyle(.orange.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
                Text("添加前会解析预览并做信任确认；未添加时可先浏览下载，不监控更新。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.orange.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @MainActor
    private func refresh(_ source: SoftwareSource) {
        Task {
            await refreshCurrent(source)
        }
    }

    /// 已添加的源走 store 刷新；未添加的临时源只重新解析快照，
    /// 绝不因刷新被误加进我的源。
    @MainActor
    private func refreshCurrent(_ source: SoftwareSource) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        if isInStore {
            await store.refresh(source)
        } else {
            do {
                snapshot = try await SourceService.preview(
                    urlString: source.url).source
            } catch {
                var failed = source
                failed.lastError = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
                snapshot = failed
            }
        }
    }
}

// MARK: - 源应用详情

struct SourceAppDetailView: View {
    let sourceURL: String
    let appKey: String
    /// 进入详情时的快照：源被删 / 刷新后条目消失时仍可浏览下载。
    let snapshotSource: SoftwareSource
    let snapshotApp: SourceApp

    @ObservedObject private var store = SourceStore.shared
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var downloads = DownloadManager.shared
    @ObservedObject private var settings = AppSettings.shared

    @State private var alertMessage: String?
    @State private var pendingMirrorDownload: SourceVersion?
    @State private var copiedVersionID: String?
    @State private var expandedNoteIDs: Set<String> = []
    @State private var descriptionExpanded = false

    /// 优先取 store 里的最新数据，取不到回退快照。
    private var source: SoftwareSource {
        store.source(url: sourceURL) ?? snapshotSource
    }

    private var app: SourceApp {
        store.app(sourceURL: sourceURL, key: appKey) ?? snapshotApp
    }

    private var isFavorite: Bool {
        library.isFavoriteSourceApp(source: source, app: app)
    }

    var body: some View {
        List {
            Section {
                header
            }
            if !app.screenshotURLs.isEmpty {
                Section("截图") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(app.screenshotURLs, id: \.self) { shot in
                                if let display = SourceUI.displayURL(shot, source: source, prefix: settings.mirrorPrefix),
                                   let url = URL(string: display) {
                                    AsyncImage(url: url) { phase in
                                        switch phase {
                                        case .success(let image):
                                            image.resizable().scaledToFit()
                                        default:
                                            Color.secondary.opacity(0.15)
                                        }
                                    }
                                    .frame(height: 320)
                                    .clipShape(RoundedRectangle(cornerRadius: 12,
                                                                style: .continuous))
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                }
            }
            if let description = app.descriptionText,
               !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Section("简介") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(description)
                            .font(.subheadline)
                            .lineLimit(descriptionExpanded ? nil : 5)
                        if description.count > 160 {
                            Button(descriptionExpanded ? "收起" : "展开全部") {
                                descriptionExpanded.toggle()
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }
                }
            }
            Section {
                if app.versions.isEmpty {
                    Text("该应用暂无可下载版本，刷新源后再试。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(app.versions) { version in
                        versionRow(version,
                                   isLatest: version.id == app.versions.first?.id)
                    }
                }
            } header: {
                Text("版本（\(app.versions.count) 个）")
            } footer: {
                Text("下载到本地会进「已下载」记录并自动监控该应用更新；一键转入 LCSign 由 LCSign 自行下载导入，签名与安装在 LCSign 内完成。")
            }
        }
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.regularMaterial, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                ShareLink(item: shareTextForLatest) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("分享")
                Button {
                    library.toggleFavoriteSourceApp(source: source, app: app)
                } label: {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .foregroundStyle(isFavorite ? .orange : .primary)
                }
                .accessibilityLabel(isFavorite ? "取消收藏" : "收藏并关注更新")
            }
        }
        .alert("提示", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("知道了", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
        .confirmationDialog("下载镜像已开启", isPresented: Binding(
            get: { pendingMirrorDownload != nil },
            set: { if !$0 { pendingMirrorDownload = nil } }
        ), titleVisibility: .visible) {
            Button("仍要下载") {
                if let version = pendingMirrorDownload {
                    startDownload(version)
                }
                pendingMirrorDownload = nil
            }
            Button("去设置关闭镜像") {
                pendingMirrorDownload = nil
                settings.selectedTab = 4
            }
            Button("取消", role: .cancel) { pendingMirrorDownload = nil }
        } message: {
            Text("当前下载链接不是 GitHub 地址，但本地下载会按设置套用 GitHub 镜像前缀，大概率下载失败。建议先到「设置」关闭镜像再下载；转入 LCSign 不受镜像影响。")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                RepoAvatar(urlString: SourceUI.displayURL(app.iconURL, source: source, prefix: settings.mirrorPrefix),
                           fallbackKey: app.key, size: 64)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name)
                        .font(.title3.weight(.bold))
                        .lineLimit(2)
                    if let developer = app.developerName, !developer.isEmpty {
                        Text(developer)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let subtitle = app.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    HStack(spacing: 6) {
                        Badge(text: source.kind.label,
                              color: SourceUI.kindColor(source.kind))
                        if !source.isEnabled {
                            Badge(text: "源已停用", color: .gray)
                        }
                        if isFavorite {
                            Badge(text: "已收藏", color: .orange)
                        }
                        if app.isFeatured {
                            Badge(text: "精选", color: .orange)
                        }
                        if let category = app.category, !category.isEmpty {
                            Badge(text: SourceCategory.label(category),
                                  color: SourceUI.tint(app.tintColor) ?? .gray)
                        }
                        if source.useMirror {
                            Badge(text: "镜像下载", color: .teal)
                        }
                    }
                    Text("来源：\(source.name)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            if let bundleID = app.bundleIdentifier, !bundleID.isEmpty {
                Text(bundleID)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if let repo = latestRepo {
                repoLink(repo)
            }
            Button {
                library.toggleFavoriteSourceApp(source: source, app: app)
            } label: {
                Label(isFavorite ? "已收藏（点击取消）" : "收藏并关注更新",
                      systemImage: isFavorite ? "star.fill" : "star")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(SourceUI.tint(app.tintColor) ?? .orange)
            if !LCSign.isInstalled {
                Label("未检测到 LCSign，「一键转入」不可用；可先下载到本地，再用任意签名工具打开。",
                      systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: 版本行

    @ViewBuilder
    private func versionRow(_ version: SourceVersion, isLatest: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(version.displayVersion)
                    .font(.subheadline.weight(.bold))
                if isLatest {
                    Badge(text: "最新", color: .green)
                }
                if let build = version.buildVersion, !build.isEmpty {
                    Badge(text: "build \(build)", color: .gray)
                }
                Spacer(minLength: 0)
                if let date = version.date {
                    Text(Format.date(date))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 6) {
                if let size = version.size, size > 0 {
                    Badge(text: Format.fileSize(size), color: .teal)
                }
                if let minOS = version.minOSVersion, !minOS.isEmpty {
                    Badge(text: "iOS \(minOS)+", color: .blue)
                }
                if version.sha256 != nil {
                    Badge(text: "含 SHA256", color: .purple)
                }
                Spacer(minLength: 0)
            }
            if let repo = GitHubReleaseLink.repo(
                fromDownloadURL: version.downloadURL), repo != latestRepo {
                repoLink(repo)
            }
            if let notes = version.notes,
               !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(notes)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(expandedNoteIDs.contains(version.id) ? nil : 3)
                    if notes.count > 120 {
                        Button(expandedNoteIDs.contains(version.id) ? "收起更新说明" : "展开更新说明") {
                            if expandedNoteIDs.contains(version.id) {
                                expandedNoteIDs.remove(version.id)
                            } else {
                                expandedNoteIDs.insert(version.id)
                            }
                        }
                        .font(.caption2.weight(.semibold))
                    }
                }
            }
            versionActions(version)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func versionActions(_ version: SourceVersion) -> some View {
        if let progress = downloads.progressByURL[version.downloadURL] {
            ProgressView(value: progress.fraction)
            HStack {
                Text("下载中 \(Int(progress.fraction * 100))%（\(Format.fileSize(progress.receivedBytes)) / \(Format.fileSize(progress.totalBytes))）\(progress.speedBytesPerSecond > 0 ? " · \(Format.speed(progress.speedBytesPerSecond))" : "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("取消") {
                    downloads.cancelDownload(url: version.downloadURL)
                }
                .font(.caption)
            }
        } else {
            HStack(spacing: 10) {
                Button {
                    importToLCSign(version)
                } label: {
                    Label("一键转入 LCSign", systemImage: "paperplane.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!LCSign.isInstalled)

                Button {
                    requestDownload(version)
                } label: {
                    Label("下载到本地", systemImage: "arrow.down.circle")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
            }
            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = version.downloadURL
                    copiedVersionID = version.id
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        if copiedVersionID == version.id {
                            copiedVersionID = nil
                        }
                    }
                } label: {
                    Label(copiedVersionID == version.id ? "已复制" : "复制直链",
                          systemImage: copiedVersionID == version.id
                            ? "checkmark" : "link")
                        .font(.caption)
                        .foregroundStyle(copiedVersionID == version.id
                                         ? Color.green : Color.primary)
                }
                .buttonStyle(.bordered)
                ShareLink(item: shareText(version)) {
                    Label("分享", systemImage: "square.and.arrow.up")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                Spacer(minLength: 0)
            }
        }
    }

    /// 最新版下载直链反推的 GitHub 仓库（非 GitHub 直链为 nil）。
    private var latestRepo: GitHubRepoRef? {
        app.latestVersion.flatMap {
            GitHubReleaseLink.repo(fromDownloadURL: $0.downloadURL)
        }
    }

    /// 可跳转的 GitHub 仓库链接行。
    @ViewBuilder
    private func repoLink(_ repo: GitHubRepoRef) -> some View {
        if let url = URL(string: repo.urlString) {
            Link(destination: url) {
                HStack(spacing: 5) {
                    Image(systemName: "link")
                    Text(repo.displayName)
                        .lineLimit(1)
                    Image(systemName: "arrow.up.right.square")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.indigo)
            }
            .accessibilityLabel("打开 GitHub 仓库 \(repo.displayName)")
        }
    }

    /// 工具栏分享文案（纯净分享）：有版本分享最新版；
    /// 无版本时网页嗅探型分享发布页本身，其他只分享 App 名称，
    /// 不带来源订阅信息。
    private var shareTextForLatest: String {
        if let latest = app.latestVersion {
            return shareText(latest)
        }
        if source.kind == .web {
            return "\(app.name)\n发布页：\(source.url)"
        }
        return app.name
    }

    /// 分享目标：GitHub 直链 → 仓库地址；网页嗅探型源 → 发布页
    /// 本身（源页面 URL）；其他 → 下载直链。
    private func shareText(_ version: SourceVersion) -> String {
        let target = SourceShareTarget.resolve(
            sourceKind: source.kind,
            sourceURL: source.url,
            downloadURL: version.downloadURL)
        // 纯净分享：只保留 App 名+版本+目标地址，不带来源订阅信息，
        // 方便一键分享到 Muse 用 bot 发频道时直接编辑。
        return "\(app.name) \(version.displayVersion)\n\(target.label)：\(target.urlString)"
    }

    // MARK: 动作

    @MainActor
    private func importToLCSign(_ version: SourceVersion) {
        let fileName = SourceSynthetic.fileName(source: source, app: app, version: version)
        // LCSign.importURLString 内部只对 github.com 链接套镜像，
        // 第三方直链原样传入，不会被镜像前缀拼坏。
        LCSign.importURLString(version.downloadURL,
                               fileName: fileName,
                               sha256Hex: version.sha256,
                               forceMirror: source.useMirror)
        library.trackSourceImported(source: source, app: app, version: version)
    }

    /// 本地下载入口：全局镜像开启且链接非 GitHub 时先警告确认。
    /// 源级镜像开启时只对 GitHub 域名套前缀、非 GitHub 原样直连，
    /// 不再弹警告。
    @MainActor
    private func requestDownload(_ version: SourceVersion) {
        if !source.useMirror && settings.isMirrorActive
            && !SourceUI.isGitHubURL(version.downloadURL) {
            pendingMirrorDownload = version
        } else {
            startDownload(version)
        }
    }

    @MainActor
    private func startDownload(_ version: SourceVersion) {
        let sourceCopy = source
        let appCopy = app
        let (item, asset) = SourceSynthetic.item(source: sourceCopy,
                                                 app: appCopy,
                                                 version: version)
        downloads.startDownload(item: item, asset: asset,
                                forceMirror: sourceCopy.useMirror) { record in
            Task { @MainActor in
                library.trackSourceDownloaded(source: sourceCopy,
                                              app: appCopy,
                                              version: version)
                if record.checksumOK == false {
                    alertMessage = "SHA256 校验不通过：\(record.fileName) 与源记录的校验值不符，文件可能损坏或被篡改。请到「已下载」删除该文件，不要签名安装。"
                } else if record.checksumOK == true {
                    alertMessage = "已下载 \(record.fileName)，SHA256 校验通过，可在「已下载」里分享或转入签名工具。"
                } else {
                    alertMessage = "已下载 \(record.fileName)，可在「已下载」里分享或转入签名工具。源未提供 SHA256，未做校验。"
                }
            }
        } onFailed: { message in
            Task { @MainActor in
                if message != "下载已取消。" {
                    alertMessage = message
                }
            }
        }
    }
}

// MARK: - 合成模型（复用 DownloadManager 的 StoreItem / GHAsset 管线）

private enum SourceSynthetic {
    /// 把源应用版本合成为 DownloadManager 需要的 StoreItem + GHAsset：
    /// owner 固定「软件源」、repo 为 app.key 的安全 slug（带短哈希防撞），
    /// fullName 用应用名，htmlURL 用源地址，tag 用版本号。
    static func item(source: SoftwareSource, app: SourceApp,
                     version: SourceVersion) -> (StoreItem, GHAsset) {
        let asset = GHAsset(
            id: stableID(source.url + "|" + app.key + "|" + version.downloadURL),
            name: fileName(source: source, app: app, version: version),
            size: version.size ?? 0,
            browserDownloadURL: version.downloadURL,
            digest: version.sha256.map { "sha256:" + $0 },
            downloadCount: nil,
            updatedAt: version.date
        )
        let tag = version.version.trimmingCharacters(in: .whitespaces).isEmpty
            ? "latest" : version.version
        let release = GHRelease(
            id: stableID(source.url + "|" + app.key + "|" + tag),
            tagName: tag,
            name: "\(app.name) \(version.displayVersion)",
            body: version.notes,
            draft: false,
            prerelease: false,
            publishedAt: version.date,
            htmlURL: source.url,
            assets: [asset]
        )
        let repo = GHRepository(
            id: stableID(source.url + "|" + app.key),
            name: slug(source: source, app: app),
            fullName: app.name,
            owner: GHOwner(login: "软件源", avatarURL: app.iconURL),
            description: app.subtitle ?? app.descriptionText,
            stargazersCount: 0,
            language: nil,
            htmlURL: source.url,
            updatedAt: version.date,
            topics: nil
        )
        return (StoreItem(repo: repo, release: release), asset)
    }

    /// 下载文件名：优先链接里的文件名并确保 .ipa 后缀；
    /// 链接无可用文件名时用「应用名.ipa」。
    static func fileName(source: SoftwareSource, app: SourceApp,
                         version: SourceVersion) -> String {
        let path = URL(string: version.downloadURL)?.path ?? version.downloadURL
        var name = (path as NSString).lastPathComponent
        name = name.removingPercentEncoding ?? name
        let lower = name.lowercased()
        if lower.hasSuffix(".ipa") || lower.hasSuffix(".tipa") {
            let stem = String(name.dropLast(lower.hasSuffix(".tipa") ? 5 : 4))
            if stem.contains(where: { $0.isLetter || $0.isNumber }) {
                return name
            }
        }
        if !name.isEmpty, name.contains(where: { $0.isLetter || $0.isNumber }) {
            return name + ".ipa"
        }
        let fallback = app.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return (fallback.isEmpty ? "app" : fallback) + ".ipa"
    }

    /// app.key 的安全 slug：小写、非字母数字转 -、折叠连字符、截断，
    /// 再拼 6 位稳定哈希，避免不同源 / 不同 key 撞名。
    private static func slug(source: SoftwareSource, app: SourceApp) -> String {
        let base = (app.bundleIdentifier ?? app.key).lowercased()
        var slug = ""
        var lastWasDash = true // 开头不留连字符
        for character in base {
            if character.isLetter || character.isNumber {
                slug.append(character)
                lastWasDash = false
            } else if !lastWasDash {
                slug.append("-")
                lastWasDash = true
            }
            if slug.count >= 48 { break }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        if slug.isEmpty { slug = "app" }
        return slug + "-" + shortHash(source.url + "|" + app.key)
    }

    /// FNV-1a 64 位稳定哈希（不依赖 Swift 随机化 hashValue）。
    private static func fnv1a(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }

    private static func shortHash(_ string: String) -> String {
        String(format: "%06x", fnv1a(string) & 0xFF_FFFF)
    }

    private static func stableID(_ string: String) -> Int {
        Int(fnv1a(string) & 0x7FFF_FFFF)
    }
}
