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
}

// MARK: - 源列表

struct SourcesView: View {
    @ObservedObject private var store = SourceStore.shared
    @State private var showingAddSheet = false
    @State private var pendingDelete: SoftwareSource?
    @State private var refreshingIDs: Set<String> = []

    var body: some View {
        Group {
            if store.sources.isEmpty {
                emptyState
            } else {
                sourceList
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingAddSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("添加软件源")
            }
        }
        .sheet(isPresented: $showingAddSheet) {
            AddSourceSheet()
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
                    message: "下拉刷新全部启用源；停用的源不监控更新，但仍可浏览下载。长按或左划可刷新单个源 / 删除。",
                    colors: [.teal, .blue]
                )
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            Section {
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
        .refreshable {
            await store.refreshAllEnabled()
        }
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
                    if refreshingIDs.contains(source.id) {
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
        guard !refreshingIDs.contains(source.id) else { return }
        refreshingIDs.insert(source.id)
        Task {
            await store.refresh(source)
            refreshingIDs.remove(source.id)
        }
    }
}

// MARK: - 添加源

private struct AddSourceSheet: View {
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
        NavigationView {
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
                      text: $urlText, axis: .vertical)
                .lineLimit(1...4)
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

    @ObservedObject private var store = SourceStore.shared
    @State private var isRefreshing = false

    private var source: SoftwareSource? {
        store.source(url: sourceURL)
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
    }

    private func appList(_ source: SoftwareSource) -> some View {
        List {
            Section {
                header(source)
            }
            Section {
                if source.apps.isEmpty {
                    Text("该源暂无应用条目，下拉刷新试试。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(source.apps) { app in
                        NavigationLink {
                            SourceAppDetailView(sourceURL: source.url,
                                                appKey: app.key,
                                                snapshotSource: source,
                                                snapshotApp: app)
                        } label: {
                            appRow(app)
                        }
                    }
                }
            } header: {
                Text("应用（\(source.apps.count) 个）")
            }
        }
        .refreshable {
            await store.refresh(source)
        }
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
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    refresh(source)
                } label: {
                    if isRefreshing {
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
                .disabled(isRefreshing)
                Toggle(source.isEnabled ? "监控更新中" : "已停用监控",
                       isOn: Binding(
                        get: { source.isEnabled },
                        set: { store.setEnabled(source, $0) }
                       ))
                    .font(.subheadline)
            }
        }
        .padding(.vertical, 4)
    }

    private func appRow(_ app: SourceApp) -> some View {
        HStack(spacing: 12) {
            RepoAvatar(urlString: app.iconURL, fallbackKey: app.key, size: 52)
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
                        if let size = latest.size, size > 0 {
                            Badge(text: Format.fileSize(size), color: .teal)
                        }
                    } else {
                        Badge(text: "无版本", color: .gray)
                    }
                    if app.versions.count > 1 {
                        Badge(text: "\(app.versions.count) 个版本", color: .purple)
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

    @MainActor
    private func refresh(_ source: SoftwareSource) {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task {
            await store.refresh(source)
            isRefreshing = false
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
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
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
                RepoAvatar(urlString: app.iconURL, fallbackKey: app.key, size: 64)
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
            Button {
                library.toggleFavoriteSourceApp(source: source, app: app)
            } label: {
                Label(isFavorite ? "已收藏（点击取消）" : "收藏并关注更新",
                      systemImage: isFavorite ? "star.fill" : "star")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.orange)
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
                CompatShareLink(item: shareText(version)) {
                    Label("分享", systemImage: "square.and.arrow.up")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                Spacer(minLength: 0)
            }
        }
    }

    private func shareText(_ version: SourceVersion) -> String {
        """
        \(app.name) \(version.displayVersion)
        下载：\(version.downloadURL)
        来源：\(source.name)（\(source.url)）
        """
    }

    // MARK: 动作

    @MainActor
    private func importToLCSign(_ version: SourceVersion) {
        let fileName = SourceSynthetic.fileName(source: source, app: app, version: version)
        // LCSign.importURLString 内部只对 github.com 链接套镜像，
        // 第三方直链原样传入，不会被镜像前缀拼坏。
        LCSign.importURLString(version.downloadURL,
                               fileName: fileName,
                               sha256Hex: version.sha256)
        library.trackSourceImported(source: source, app: app, version: version)
    }

    /// 本地下载入口：镜像开启且链接非 GitHub 时先警告确认。
    /// DownloadManager 内部对任意链接套镜像（无法从 UI 绕开，
    /// 见报告），套到第三方直链上大概率失败，故让用户知情选择。
    @MainActor
    private func requestDownload(_ version: SourceVersion) {
        if settings.isMirrorActive && !SourceUI.isGitHubURL(version.downloadURL) {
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
        downloads.startDownload(item: item, asset: asset) { record in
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
