import SwiftUI
import UIKit

struct DownloadsView: View {
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var downloads = DownloadManager.shared
    @State private var shareItem: ShareItem?
    @State private var pendingDelete: DownloadedItem?
    /// 排序方式（持久化）：时间 / 大小 / 名称。
    @AppStorage("downloadSort") private var sortRaw = DownloadSort.time.rawValue
    @State private var editMode: EditMode = .inactive
    @State private var selection: Set<String> = []
    @State private var showBatchDeleteConfirm = false
    /// IPA 内部信息（真实应用名/图标等）缓存与异步解析。
    @StateObject private var ipaInfoStore = IPAInfoStore()
    @State private var showCleanupConfirm = false
    /// 长按复制后的轻提示 pill 文案，约 1.5 秒自动消失。
    @State private var copiedMessage: String?
    /// 连续复制时以最新一次为准，避免旧计时器提前收起新提示。
    @State private var copiedToken = UUID()
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// 宽高双 regular（Duo 内屏 / iPad）双列；窄屏单列原样。
    private var isWide: Bool {
        AdaptiveLayout.isWide(horizontal: horizontalSizeClass,
                              vertical: verticalSizeClass)
    }

    enum DownloadSort: String, CaseIterable, Identifiable {
        case time = "按时间"
        case size = "按大小"
        case name = "按名称"
        var id: String { rawValue }
    }

    private var sort: DownloadSort { DownloadSort(rawValue: sortRaw) ?? .time }

    private var sortedDownloads: [DownloadedItem] {
        switch sort {
        case .time:
            return library.downloads.sorted { $0.downloadedAt > $1.downloadedAt }
        case .size:
            return library.downloads.sorted { $0.size > $1.size }
        case .name:
            return library.downloads.sorted {
                $0.assetName.localizedStandardCompare($1.assetName) == .orderedAscending
            }
        }
    }

    private var selectedItems: [DownloadedItem] {
        library.downloads.filter { selection.contains($0.id) }
    }

    // MARK: - 旧版本清理

    /// 同一项目（owner/repo）下载了多个文件时，除每项目最新下载的一个外，
    /// 其余都视为可清理的旧版本。
    private var staleItems: [DownloadedItem] {
        let grouped = Dictionary(grouping: library.downloads) {
            "\($0.owner)/\($0.repo)".lowercased()
        }
        return grouped.values
            .filter { $0.count > 1 }
            .flatMap { group in
                group.sorted { $0.downloadedAt > $1.downloadedAt }.dropFirst()
            }
    }

    private var staleProjectCount: Int {
        let grouped = Dictionary(grouping: library.downloads) {
            "\($0.owner)/\($0.repo)".lowercased()
        }
        return grouped.values.filter { $0.count > 1 }.count
    }

    private var staleSize: Int64 {
        staleItems.reduce(0) { $0 + $1.size }
    }

    /// 删除文件前先清 IPA 信息缓存，避免同路径再下载时读到旧信息。
    private func forgetIPAInfo(_ items: [DownloadedItem]) {
        for item in items {
            ipaInfoStore.forget(item: item, fileURL: library.fileURL(for: item))
        }
    }

    /// 列表主体（拆出 body，降低单表达式类型检查负担）。
    @ViewBuilder
    private var downloadsContent: some View {
        Group {
                if library.downloads.isEmpty && downloads.progressByURL.isEmpty {
                    ScrollView {
                        EmptyStateView(
                            icon: "arrow.down.circle",
                            title: L10n.t("还没有本地下载"),
                            message: L10n.t("在商店或搜索里点「下载到本地」，IPA 会保存在这里，可随时通过分享面板转入 LCSign。")
                        )
                        .padding(.top, 60)
                    }
                } else {
                    List(selection: $selection) {
                        if editMode != .active, !staleItems.isEmpty {
                            Section {
                                cleanupBanner
                                    .selectionDisabledCompat()
                            }
                        }
                        Section {
                            HStack(spacing: 16) {
                                Label(L10n.f("%@ 个文件", String(describing: library.downloads.count)),
                                      systemImage: "doc.on.doc")
                                Label(L10n.f("占用 %@", String(describing: Format.fileSize(library.totalDownloadSize))),
                                      systemImage: "internaldrive")
                                Spacer()
                                Text(L10n.t(sort.rawValue))
                                    .foregroundStyle(.secondary)
                            }
                            .font(.subheadline.weight(.semibold))
                            .selectionDisabledCompat()
                        }
                        if !downloads.progressByURL.isEmpty {
                            Section(L10n.t("正在下载")) {
                                ForEach(Array(downloads.progressByURL.keys.sorted()), id: \.self) { url in
                                    if let progress = downloads.progressByURL[url] {
                                        activeRow(url: url, progress: progress)
                                            .selectionDisabledCompat()
                                    }
                                }
                            }
                        }
                        Section {
                            if isWide && editMode != .active {
                                ForEach(Array(sortedDownloads.pairs().enumerated()),
                                        id: \.offset) { _, pair in
                                    HStack(alignment: .top, spacing: 14) {
                                        ForEach(pair) { item in
                                            row(item)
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
                                ForEach(sortedDownloads) { item in
                                    if editMode == .active {
                                        editRow(item).tag(item.id)
                                    } else {
                                        row(item)
                                            .swipeActions(edge: .trailing) {
                                                Button(role: .destructive) {
                                                    pendingDelete = item
                                                } label: {
                                                    Label(L10n.t("删除"), systemImage: "trash")
                                                }
                                            }
                                    }
                                }
                            }
                        } header: {
                            Text(L10n.f("共 %@ 个文件，占用 %@", String(describing: library.downloads.count), String(describing: Format.fileSize(library.totalDownloadSize))))
                        }
                    }
                }
        }
    }

    var body: some View {
        NavigationStack {
            downloadsContent
            .background(Color(.systemGroupedBackground))
            .overlay(alignment: .bottom) { copiedPill }
            .navigationTitle(L10n.t("已下载"))
            .environment(\.editMode, $editMode)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if editMode == .active {
                        Button(L10n.f("删除所选（%@）", String(describing: selection.count)), role: .destructive) {
                            showBatchDeleteConfirm = true
                        }
                        .disabled(selection.isEmpty)
                        Button(L10n.t("完成")) {
                            editMode = .inactive
                            selection = []
                        }
                    } else {
                        Menu {
                            ForEach(DownloadSort.allCases) { option in
                                Button {
                                    sortRaw = option.rawValue
                                } label: {
                                    if option == sort {
                                        Label(option.rawValue, systemImage: "checkmark")
                                    } else {
                                        Text(L10n.t(option.rawValue))
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "arrow.up.arrow.down")
                        }
                        .accessibilityLabel(Text(L10n.t("排序")))
                        Button(L10n.t("编辑")) { editMode = .active }
                            .disabled(library.downloads.isEmpty)
                    }
                }
            }
            .confirmationDialog(
                L10n.f("删除所选 %@ 个文件？", String(describing: selection.count)),
                isPresented: $showBatchDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button(L10n.t("删除"), role: .destructive) {
                    forgetIPAInfo(selectedItems)
                    library.deleteDownloads(selectedItems)
                    selection = []
                    editMode = .inactive
                }
                Button(L10n.t("取消"), role: .cancel) {}
            } message: {
                Text(L10n.f("将删除所选本地 IPA 文件（占用 %@），更新监控记录保留。此操作不可恢复。", String(describing: Format.fileSize(selectedItems.reduce(0) { $0 + $1.size }))))
            }
            .confirmationDialog(
                L10n.f("清理 %@ 个旧版本？", String(describing: staleItems.count)),
                isPresented: $showCleanupConfirm,
                titleVisibility: .visible
            ) {
                Button(L10n.t("清理旧版"), role: .destructive) {
                    let stale = staleItems
                    forgetIPAInfo(stale)
                    library.deleteDownloads(stale)
                    selection.subtract(stale.map { $0.id })
                }
                Button(L10n.t("取消"), role: .cancel) {}
            } message: {
                Text(L10n.f("每个项目只保留最新下载的一个版本，其余 %@ 个旧版本文件将被删除，可释放 %@，更新监控记录保留。此操作不可恢复。", String(describing: staleItems.count), String(describing: Format.fileSize(staleSize))))
            }
            .toolbarBackground(.regularMaterial, for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
            .sheet(item: $shareItem) { share in
                ShareSheet(items: [share.url])
            }
            .confirmationDialog(L10n.t("删除这个文件？"), isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ), titleVisibility: .visible) {
                Button(L10n.t("删除"), role: .destructive) {
                    if let pendingDelete {
                        forgetIPAInfo([pendingDelete])
                        library.deleteDownload(pendingDelete)
                    }
                    pendingDelete = nil
                }
                Button(L10n.t("取消"), role: .cancel) { pendingDelete = nil }
            } message: {
                Text(pendingDelete?.assetName ?? "")
            }
        }
    }

    /// 顶部旧版本清理提示条：同项目多版本时出现，一键清理（二次确认）。
    private var cleanupBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.f("有 %@ 个旧版本可清理", String(describing: staleItems.count)))
                    .font(.subheadline.weight(.semibold))
                Text(L10n.f("%@ 个项目下载了多个版本，保留每项目最新下载的一个，清理旧版可释放 %@。", String(describing: staleProjectCount), String(describing: Format.fileSize(staleSize))))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(L10n.t("清理旧版")) {
                showCleanupConfirm = true
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.borderedProminent)
        }
        .padding(.vertical, 4)
    }

    // MARK: - IPA 内部信息展示

    /// 行图标：解析到真实图标时显示图标，否则回退原有仓库头像/默认图标
    /// （图标只在 Assets.car 内或解析失败时即走回退）。
    @ViewBuilder
    private func ipaIcon(_ item: DownloadedItem, size: CGFloat) -> some View {
        if let image = ipaInfoStore.icon(for: item, fileURL: library.fileURL(for: item)) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        } else {
            RepoAvatar(urlString: item.avatarURL, fallbackKey: item.repoFullName, size: size)
        }
    }

    /// 行标题：解析到真实应用名时显示应用名，否则回退资产文件名。
    private func displayTitle(_ item: DownloadedItem) -> String {
        ipaInfoStore.info(for: item, fileURL: library.fileURL(for: item))?.displayName
            ?? item.assetName
    }

    /// 软件源下载的合成记录：不进 GitHub 详情（无仓库可跳）。
    private func isSourceDownload(_ item: DownloadedItem) -> Bool {
        library.isSourceDownloadRecord(item)
    }

    /// 来源副标题：源记录标注「软件源」，tag 为空时不拼空版本。
    private func originText(_ item: DownloadedItem) -> String {
        if item.isExternalImport { return L10n.t("外部导入") }
        let tag = item.tag.trimmingCharacters(in: .whitespaces)
        if isSourceDownload(item) {
            return tag.isEmpty ? L10n.f("%@ · 软件源", String(describing: item.repoFullName))
                               : L10n.f("%@ · %@ · 软件源", String(describing: item.repoFullName), String(describing: tag))
        }
        return tag.isEmpty ? item.repoFullName : "\(item.repoFullName) · \(tag)"
    }

    /// IPA 细节副标题：Bundle ID · v版本 · iOS 最低系统+；未解析到时 nil。
    private func ipaDetailText(_ item: DownloadedItem) -> String? {
        ipaInfoStore.info(for: item, fileURL: library.fileURL(for: item))?.detailText
    }

    // MARK: - 长按复制

    /// IPA 内部解析到的 Bundle ID；未解析到/为空时 nil（长按菜单该项禁用）。
    private func bundleID(_ item: DownloadedItem) -> String? {
        guard let bundleID = ipaInfoStore.info(for: item,
                                               fileURL: library.fileURL(for: item))?.bundleID,
              !bundleID.trimmingCharacters(in: .whitespaces).isEmpty else {
            return nil
        }
        return bundleID
    }

    /// 复制到剪贴板并弹轻提示 pill，约 1.5 秒后自动消失。
    private func copyToPasteboard(_ text: String, message: String) {
        UIPasteboard.general.string = text
        let token = UUID()
        copiedToken = token
        withAnimation(.easeInOut(duration: 0.2)) {
            copiedMessage = message
        }
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if copiedToken == token {
                withAnimation(.easeInOut(duration: 0.2)) {
                    copiedMessage = nil
                }
            }
        }
    }

    @ViewBuilder
    private var copiedPill: some View {
        if let copiedMessage {
            Label(copiedMessage, systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.black.opacity(0.78), in: Capsule())
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                .padding(.bottom, 18)
                .allowsHitTesting(false)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// 长按菜单三项的可复制文本（名称 / Bundle ID / 下载链接），
    /// 在 ViewBuilder 外预先算好，避免菜单闭包内声明加重类型检查。
    private func copyTexts(_ item: DownloadedItem)
        -> (name: String, bundleID: String?, link: String) {
        (name: displayTitle(item).trimmingCharacters(in: .whitespacesAndNewlines),
         bundleID: bundleID(item),
         link: item.downloadURL.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 长按菜单：复制 App 名称 / Bundle ID / 下载链接。
    /// 无对应数据时该项禁用（Bundle ID 依赖 IPA 内部解析，
    /// 解析完成后自动可用；下载链接为空的旧记录同样禁用）。
    @ViewBuilder
    private func copyMenu(_ item: DownloadedItem) -> some View {
        let texts = copyTexts(item)
        Button {
            copyToPasteboard(texts.name, message: L10n.t("已复制 App 名称"))
        } label: {
            Label(L10n.t("复制 App 名称"), systemImage: "app.badge")
        }
        .disabled(texts.name.isEmpty)
        Button {
            if let bundleID = texts.bundleID {
                copyToPasteboard(bundleID, message: L10n.t("已复制 Bundle ID"))
            }
        } label: {
            Label(L10n.t("复制 Bundle ID"), systemImage: "number")
        }
        .disabled(texts.bundleID == nil)
        Button {
            copyToPasteboard(texts.link, message: L10n.t("已复制下载链接"))
        } label: {
            Label(L10n.t("复制下载链接"), systemImage: "link")
        }
        .disabled(texts.link.isEmpty)
    }

    /// 长按预览：紧凑的图标 + 名称 + Bundle ID/来源，不整行放大。
    private func copyPreview(_ item: DownloadedItem) -> some View {
        HStack(spacing: 12) {
            ipaIcon(item, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(displayTitle(item))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text(bundleID(item) ?? originText(item))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(width: 300)
    }

    private func activeRow(url: String, progress: DownloadManager.Progress) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(progress.assetName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Spacer()
                Button(L10n.t("取消")) {
                    downloads.cancelDownload(url: url)
                }
                .font(.caption)
            }
            ProgressView(value: progress.fraction)
            Text(L10n.f("下载中 %@%（%@ / %@）%@", String(describing: Int(progress.fraction * 100)), String(describing: Format.fileSize(progress.receivedBytes)), String(describing: Format.fileSize(progress.totalBytes)), String(describing: progress.speedBytesPerSecond > 0 ? " · \(Format.speed(progress.speedBytesPerSecond))" : "")))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    /// 编辑模式简化行：只展示信息供多选，不带按钮/跳转，避免与选择手势冲突。
    private func editRow(_ item: DownloadedItem) -> some View {
        HStack(spacing: 12) {
            ipaIcon(item, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(displayTitle(item))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text("\(originText(item)) · \(Format.fileSize(item.size))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let detail = ipaDetailText(item) {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
        .task(id: "\(item.id)|\(item.size)") {
            ipaInfoStore.loadIfNeeded(item: item, fileURL: library.fileURL(for: item))
        }
    }

    private func row(_ item: DownloadedItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ipaIcon(item, size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text(displayTitle(item))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    // 标题已是真实应用名时，资产文件名仍保留一行便于辨认文件。
                    if displayTitle(item) != item.assetName {
                        Text(item.assetName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(originText(item))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let detail = ipaDetailText(item) {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(L10n.f("%@ · %@ 下载", String(describing: Format.fileSize(item.size)), String(describing: Format.date(item.downloadedAt))))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !isSourceDownload(item), !item.isExternalImport {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            if item.checksumOK == false {
                Label(isSourceDownload(item) ? L10n.t("SHA256 与软件源记录不符，请谨慎使用") : L10n.t("SHA256 与 GitHub 记录不符，请谨慎使用"), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if item.checksumOK == true {
                Label(L10n.t("SHA256 校验通过"), systemImage: "checkmark.shield.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            HStack(spacing: 10) {
                Button {
                    shareItem = ShareItem(url: library.fileURL(for: item))
                } label: {
                    Label(L10n.t("转入 LCSign / 分享"), systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button(role: .destructive) {
                    pendingDelete = item
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(Text(L10n.t("删除")))
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        // 整行点击进项目版本下载详情；行内按钮与左滑删除不受影响。
        // 软件源下载记录没有 GitHub 仓库，行不可点（分享/删除按钮照常）。
        .background {
            if !isSourceDownload(item), !item.isExternalImport {
                NavigationLink {
                    ProjectDetailLoaderView(owner: item.owner, repo: item.repo,
                                            fullName: item.repoFullName)
                } label: {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .opacity(0)
            }
        }
        // 长按复制 App 名称 / Bundle ID / 下载链接（编辑多选模式不挂，
        // 避免与选择手势冲突）；与整行跳转、左滑删除共存。
        .contextMenu {
            copyMenu(item)
        } preview: {
            copyPreview(item)
        }
        .task(id: "\(item.id)|\(item.size)") {
            ipaInfoStore.loadIfNeeded(item: item, fileURL: library.fileURL(for: item))
        }
    }
}

// MARK: - iOS 16 兼容

private extension View {
    /// selectionDisabled 是 iOS 17 API；iOS 16 上不禁用选择（统计/下载中行无 tag，不会被选中）。
    @ViewBuilder
    func selectionDisabledCompat() -> some View {
        if #available(iOS 17.0, *) {
            self.selectionDisabled()
        } else {
            self
        }
    }
}
