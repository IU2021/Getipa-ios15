import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var library = LibraryStore.shared
    @State private var tokenInput = ""
    @State private var showClearConfirm = false
    @State private var clearConfirmInput = ""
    @State private var message: String?
    // 备份导出/导入
    @State private var backupShareItem: ShareItem?
    @State private var showBackupImporter = false
    @State private var pendingImport: PendingBackupImport?
    // 镜像测速
    @State private var speedResults: [MirrorSpeedResult] = []
    @State private var isSpeedTesting = false
    @State private var speedTestTask: Task<Void, Never>?

    static var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "10"
        return "v\(version) (\(build))"
    }

    var body: some View {
        NavigationView {
            Form {
                Section("GitHub Token（可选）") {
                    if settings.hasToken {
                        Label("已设置 Token，API 额度为每小时 5000 次", systemImage: "checkmark.shield.fill")
                            .foregroundStyle(.green)
                        Button("删除 Token", role: .destructive) {
                            settings.deleteToken()
                            message = "Token 已删除。"
                        }
                    } else {
                        Text("未登录时 GitHub API 每小时只有 60 次，商店筛选和更新检查容易受限。填入你自己的 GitHub Token（只需公开仓库只读权限）可提高到每小时 5000 次。Token 只存在本机钥匙串，不会上传。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        SecureField("粘贴 GitHub Token", text: $tokenInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("保存 Token") {
                            settings.saveToken(tokenInput)
                            tokenInput = ""
                            message = settings.hasToken ? "Token 已保存到钥匙串。" : "Token 为空，未保存。"
                        }
                        .disabled(tokenInput.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    NavigationLink {
                        TokenTutorialView()
                    } label: {
                        Label("点击查看教程", systemImage: "book.pages")
                    }
                }

                Section("下载镜像") {
                    Toggle("启用下载镜像", isOn: $settings.mirrorEnabled)
                    if settings.mirrorEnabled {
                        TextField("镜像前缀，如 https://gh-proxy.example.com/", text: $settings.mirrorPrefix)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        Text("自带示例前缀（点选自动填入）：")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(MirrorExamples.prefixes, id: \.self) { prefix in
                            Button {
                                settings.mirrorPrefix = prefix
                                message = "镜像前缀已填入：\(prefix)"
                            } label: {
                                HStack {
                                    Text(prefix)
                                        .font(.subheadline.monospaced())
                                    Spacer()
                                    if settings.mirrorPrefix == prefix {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.green)
                                    }
                                }
                            }
                        }
                        Text("格式：镜像前缀 + 原始完整下载链接。开启后，本地下载和一键转入 LCSign 的链接都会套镜像。镜像模式为单连接下载（镜像站普遍限制单 IP 并发连接，多连接会被限流甚至卡死），直连时才使用多连接分块。下载走系统网络，开启 VPN/代理全局或分流命中时自动享受节点加速。安全提示：镜像服务器能看到并可能篡改下载内容，请只使用你信任的镜像；Getipa 与 LCSign 都会用 SHA256 校验，校验不符时会警告或拒绝导入。")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else {
                        Text("默认关闭。国内直连 GitHub 下载慢或失败时，可开启并填入你信任的镜像前缀。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    // 测速区常显：镜像未开启时也能先测再决定用不用。
                    // 只测速不自动改设置，点「使用」/「一键使用最快镜像」才填入并开启。
                    Button {
                        if isSpeedTesting {
                            speedTestTask?.cancel()
                        } else {
                            startMirrorSpeedTest()
                        }
                    } label: {
                        if isSpeedTesting {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text("正在测速…点此取消")
                            }
                        } else {
                            Label("测速（内置镜像\(settings.mirrorPrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : " + 当前前缀")）",
                                  systemImage: "speedometer")
                        }
                    }
                    ForEach(speedResults) { result in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(result.prefix)
                                    .font(.subheadline.monospaced())
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(speedStatusText(result))
                                    .font(.caption)
                                    .foregroundStyle(speedStatusColor(result))
                            }
                            Spacer()
                            if result.id == fastestSpeedResult?.id,
                               result.successMilliseconds != nil {
                                Text("最快")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.green.opacity(0.15), in: Capsule())
                                    .foregroundStyle(.green)
                            }
                            if result.successMilliseconds != nil {
                                Button("使用") {
                                    useMirrorPrefix(result.prefix)
                                }
                                .font(.subheadline)
                                .disabled(isSpeedTesting)
                            }
                        }
                    }
                    if let fastest = fastestSpeedResult, !isSpeedTesting {
                        Button {
                            useMirrorPrefix(fastest.prefix)
                        } label: {
                            Label("一键使用最快镜像（\(fastest.successMilliseconds ?? 0) ms）",
                                  systemImage: "bolt.fill")
                        }
                    }
                    Text("测速方法：逐个对镜像发小请求，只取 Getipa 最新 IPA 的前 64KB 计时（单个超时 8 秒），不下载完整文件。测速不会自动改设置，点「使用」才会填入前缀并开启镜像。结果只代表此刻的网络，镜像站限流或抽风时可能与实际下载速度不一致。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("热门精选") {
                    Stepper("每页显示条数：\(settings.hotPageSize) 条",
                            value: $settings.hotPageSize, in: 3...10)
                    Text("商店「热门精选」每批随机展示的项目数，3~10 条可选，默认 3 条。改完回商店即按新条数展示，点「换一批」随机换一组。看过的项目 10 小时内不重复出现，之后可再次被推荐。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    NavigationLink {
                        BlockedListView()
                    } label: {
                        Label("已屏蔽项目", systemImage: "eye.slash")
                    }
                    Text("在项目详情页点屏蔽按钮后，该项目永不主动出现在热门精选（手动搜索仍可搜到），可在此解除屏蔽。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("更新监控") {
                    Toggle("包含预发布版本", isOn: $settings.includePrerelease)
                    Text("开启后，商店筛选与更新检查会把 Pre-release 也算作最新版本；关闭时只认正式 Release。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button {
                        Task { await library.checkForUpdates() }
                    } label: {
                        if library.isCheckingUpdates {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text("正在检查…")
                            }
                        } else {
                            Text("立即检查全部更新")
                        }
                    }
                    .disabled(library.isCheckingUpdates)
                    if let last = library.lastCheckMessage {
                        Text(last).font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section("提醒") {
                    Toggle("下载完成提醒", isOn: $settings.downloadCompleteAlertEnabled)
                        .onChange(of: settings.downloadCompleteAlertEnabled) { enabled in
                            if enabled {
                                NotificationManager.requestAuthorizationIfNeeded()
                            }
                        }
                    Text("开启后，下载完成时发本地通知，App 在前台时弹窗提醒；关闭后下载完成不打扰，可在「已下载」查看。通知权限未授权时只保留前台弹窗，不会反复请求权限。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("存储") {
                    HStack {
                        Text("本地下载")
                        Spacer()
                        Text("\(library.downloads.count) 个文件 · \(Format.fileSize(library.totalDownloadSize))")
                            .foregroundStyle(.secondary)
                    }
                    Button("清空本地下载", role: .destructive) {
                        showClearConfirm = true
                    }
                    .disabled(library.downloads.isEmpty)
                }

                Section("备份与恢复") {
                    Button {
                        exportBackup()
                    } label: {
                        Label("导出备份（JSON）", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        showBackupImporter = true
                    } label: {
                        Label("导入备份（JSON）", systemImage: "square.and.arrow.down")
                    }
                    .disabled(library.isCheckingUpdates)
                    Text("备份包含收藏/监控条目、软件源、已屏蔽项目、搜索历史和主要设置（镜像开关与前缀、每页条数、预发布、下载完成提醒），不包含 GitHub Token，也不包含已下载的 IPA 文件。导出经分享页保存到「文件」等位置；导入按条目合并恢复（同项目/同软件源以导入为准，设置直接覆盖），不会清空本地现有数据，旧版（v1）备份也可导入。软件源、屏蔽与设置导入后即时生效；监控与搜索历史需导入后立即重启 Getipa 生效，重启前不要先下载、收藏或搜索，以免旧状态覆盖导入结果。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                // 分享页 / 文件选择 / 导入确认挂在备份区上，
                // 避免与根视图已有的两个 alert 叠在同一层互相干扰。
                .sheet(item: $backupShareItem) { share in
                    ShareSheet(items: [share.url])
                }
                .fileImporter(isPresented: $showBackupImporter,
                              allowedContentTypes: [.json],
                              allowsMultipleSelection: false) { result in
                    handleBackupFilePick(result)
                }
                .alert("导入备份？", isPresented: Binding(
                    get: { pendingImport != nil },
                    set: { if !$0 { pendingImport = nil } }
                ), presenting: pendingImport) { pending in
                    Button("合并恢复") {
                        pendingImport = nil
                        applyPendingImport(pending)
                    }
                    Button("取消", role: .cancel) { pendingImport = nil }
                } message: { pending in
                    Text(importConfirmationText(pending))
                }

                Section("使用说明") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. 商店分「热门精选」（按 GitHub 热度自动筛选带 IPA 的项目）与「少年歌行pro推荐」（人工推荐）两条链路。")
                        Text("2. 点进项目后，「一键转入 LCSign」会把下载直链交给 LCSign，由 LCSign 下载并导入为项目；签名与安装在 LCSign 中用你自己的证书完成。")
                        Text("3. 「下载到本地」把 IPA 保存在 Getipa 内并做 SHA256 校验，之后可在「已下载」通过分享面板转入 LCSign。")
                        Text("4. 下载、收藏或转入过的项目会自动监控更新，有新版发本地通知，也可在「更新」页一键转入新版。")
                        Text("5. 本 App 发布的是未签名 IPA，需用 LCSign 等工具以自己的开发者证书签名后安装。")
                    }
                    .font(.subheadline)
                }

                Section("关于") {
                    HStack {
                        Text("Getipa")
                        Spacer()
                        Text(Self.versionText).foregroundStyle(.secondary)
                    }
                    Text("轻量版 IPA 商店客户端：浏览 GitHub Release 中带 IPA 的开源项目，下载并一键转入 LCSign。灵感参考 Komi Store，感谢其商店化浏览与资产筛选的思路。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("与 GitHub、Komi Store、LCSign 无隶属关系。所有 IPA 均来自第三方开发者在 GitHub 的公开发布，下载与安装风险自担，请只安装你信任的项目。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("关注与来源") {
                    VStack(spacing: 10) {
                        Text("扫码关注公众号")
                            .font(.subheadline.weight(.semibold))
                        Image("WeChatQR")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 200)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .contextMenu {
                                Button {
                                    saveQRCodeToPhotos()
                                } label: {
                                    Label("保存到相册", systemImage: "square.and.arrow.down")
                                }
                            }
                        Text("长按二维码可保存到相册，再到微信扫一扫识别关注「少年歌行 Pro」。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    Link(destination: URL(string: "https://github.com/sngxpro3/Getipa")!) {
                        HStack {
                            Label("GitHub 仓库", systemImage: "chevron.left.forwardslash.chevron.right")
                            Spacer()
                            Text("sngxpro3/Getipa")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Image(systemName: "arrow.up.right.square")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    VStack(spacing: 4) {
                        Text("开发者：公众号少年歌行pro")
                            .font(.subheadline.weight(.semibold))
                        Text("Getipa \(Self.versionText) · Apache-2.0 开源")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("设置")
            .alert("清空全部本地下载？", isPresented: $showClearConfirm) {
                TextField("请输入：确认清空", text: $clearConfirmInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("清空", role: .destructive) {
                    library.clearAllDownloads()
                    clearConfirmInput = ""
                    message = "本地下载已清空，更新监控记录保留。"
                }
                .disabled(clearConfirmInput != "确认清空")
                Button("取消", role: .cancel) { clearConfirmInput = "" }
            } message: {
                Text("将删除全部 \(library.downloads.count) 个本地 IPA 文件（更新监控记录保留）。为防误清，请输入「确认清空」四个字后才能执行。")
            }
            .alert("提示", isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )) {
                Button("知道了", role: .cancel) { message = nil }
            } message: {
                Text(message ?? "")
            }
        }
    }
    // MARK: - 备份导出 / 导入

    @MainActor
    private func exportBackup() {
        do {
            let url = try BackupManager.exportToTempFile(
                settings: settings, library: library)
            backupShareItem = ShareItem(url: url)
        } catch {
            message = (error as? LocalizedError)?.errorDescription
                ?? "导出失败：\(error.localizedDescription)"
        }
    }

    /// fileImporter 回调：读文件（安全域）→ 解析校验 → 弹确认，
    /// 确认前不落盘任何数据。
    @MainActor
    private func handleBackupFilePick(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            // 用户取消选择时系统也可能回调失败，静默即可。
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain,
               nsError.code == NSUserCancelledError {
                return
            }
            message = "读取备份文件失败：\(error.localizedDescription)"
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let backup = try BackupManager.parse(data: data)
                pendingImport = PendingBackupImport(
                    backup: backup, fileName: url.lastPathComponent)
            } catch let error as BackupError {
                message = error.errorDescription
            } catch {
                message = "读取备份文件失败：\(error.localizedDescription)"
            }
        }
    }

    @MainActor
    private func importConfirmationText(_ pending: PendingBackupImport) -> String {
        let backup = pending.backup
        var lines = ["文件：\(pending.fileName)"]
        if let exportedAt = backup.exportedAt {
            lines.append("导出时间：\(Format.date(exportedAt))")
        }
        lines.append("将合并恢复：监控/收藏 \(backup.trackedItems.count) 条、"
            + "软件源 \(backup.softwareSources.count) 个、"
            + "屏蔽 \(backup.blockedRepos.count) 条、"
            + "搜索历史 \(backup.searchHistory.count) 条，"
            + "主要设置将被覆盖（GitHub Token 不受影响）。")
        lines.append("同项目/同软件源以导入内容为准，本地独有条目保留，不会清空现有数据。"
            + "软件源即时生效；导入后请立即重启 Getipa 使监控与搜索历史生效。")
        return lines.joined(separator: "\n")
    }

    @MainActor
    private func applyPendingImport(_ pending: PendingBackupImport) {
        do {
            let summary = try BackupManager.apply(
                pending.backup, settings: settings, library: library)
            message = summary
                + "\n\n请立即重启 Getipa（从后台划掉后重新打开）使监控与搜索历史生效；"
                + "重启前不要先下载、收藏或搜索，以免旧状态覆盖导入结果。"
                + "软件源、屏蔽列表与设置已即时生效。"
        } catch {
            message = (error as? LocalizedError)?.errorDescription
                ?? "导入失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 镜像测速

    @MainActor
    private var fastestSpeedResult: MirrorSpeedResult? {
        speedResults
            .filter { $0.successMilliseconds != nil }
            .min { ($0.successMilliseconds ?? .max) < ($1.successMilliseconds ?? .max) }
    }

    private func speedStatusText(_ result: MirrorSpeedResult) -> String {
        let kind = result.isCustom ? "当前自定义 · " : "内置 · "
        switch result.status {
        case .pending:
            return kind + "等待测速"
        case .testing:
            return kind + "测速中…"
        case .success(let milliseconds):
            return kind + "\(milliseconds) ms"
        case .failure(let reason):
            return kind + "失败：\(reason)"
        }
    }

    private func speedStatusColor(_ result: MirrorSpeedResult) -> Color {
        switch result.status {
        case .success:
            return .green
        case .failure:
            return .red
        case .pending, .testing:
            return .secondary
        }
    }

    /// 逐个顺序测速（并行会互相抢带宽、结果失真），逐行刷新状态，可取消。
    @MainActor
    private func startMirrorSpeedTest() {
        speedResults = MirrorSpeedTester.candidates(
            currentPrefix: settings.mirrorPrefix)
        isSpeedTesting = true
        speedTestTask = Task {
            for index in speedResults.indices {
                if Task.isCancelled {
                    markRemainingSpeedResultsCancelled(from: index)
                    break
                }
                speedResults[index].status = .testing
                let status = await MirrorSpeedTester.measure(
                    prefix: speedResults[index].prefix)
                // 测速期间用户可能已离开/取消，索引仍在结果数组范围内。
                guard speedResults.indices.contains(index) else { break }
                speedResults[index].status = status
                if Task.isCancelled {
                    markRemainingSpeedResultsCancelled(from: index + 1)
                    break
                }
            }
            isSpeedTesting = false
            speedTestTask = nil
        }
    }

    @MainActor
    private func markRemainingSpeedResultsCancelled(from startIndex: Int) {
        for index in speedResults.indices where index >= startIndex {
            if case .success = speedResults[index].status { continue }
            if case .failure = speedResults[index].status { continue }
            speedResults[index].status = .failure("已取消")
        }
    }

    /// 一键填入并开启镜像（测速本身不自动改设置，到这里才改）。
    @MainActor
    private func useMirrorPrefix(_ prefix: String) {
        settings.mirrorPrefix = prefix
        settings.mirrorEnabled = true
        message = "已填入并开启镜像：\(prefix)"
    }

    /// 长按二维码保存到相册（需 Info.plist 的 NSPhotoLibraryAddUsageDescription）。
    private func saveQRCodeToPhotos() {
        guard let image = UIImage(named: "WeChatQR") else {
            message = "二维码图片读取失败。"
            return
        }
        PhotoSaver.shared.save(image) { success in
            message = success ? "二维码已保存到相册，去微信扫一扫识别吧。"
                              : "保存失败，请在系统设置中允许 Getipa 添加照片后重试。"
        }
    }
}


/// 已解析校验、等待用户确认合并恢复的备份。
private struct PendingBackupImport {
    let backup: GetipaBackup
    let fileName: String
}


/// UIImageWriteToSavedPhotosAlbum 的完成回调载体（需 NSObject + @objc selector）。
private final class PhotoSaver: NSObject {
    static let shared = PhotoSaver()
    private var completion: ((Bool) -> Void)?

    func save(_ image: UIImage, completion: @escaping (Bool) -> Void) {
        self.completion = completion
        UIImageWriteToSavedPhotosAlbum(
            image, self,
            #selector(image(_:didFinishSavingWithError:contextInfo:)), nil)
    }

    @objc private func image(_ image: UIImage,
                             didFinishSavingWithError error: Error?,
                             contextInfo: UnsafeRawPointer) {
        let callback = completion
        completion = nil
        DispatchQueue.main.async { callback?(error == nil) }
    }
}


/// GitHub Token 新手教程页。
struct TokenTutorialView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("为什么要填 Token？")
                    .font(.headline)
                Text("不填也能用：GitHub 对未登录请求每小时只给 60 次额度，商店筛选、搜索和更新检查都靠它，逛几下就可能用完。填入你自己的 GitHub Token 后额度升到每小时 5000 次，基本用不完。Token 只保存在本机钥匙串，Getipa 不会把它上传到任何服务器。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                step(1, "登录 GitHub 网页版",
                     "用浏览器打开 github.com 并登录你的账号（手机浏览器也可以，建议用电脑更方便）。没有账号先免费注册一个。")
                step(2, "打开开发者设置",
                     "点头像 → Settings（设置）→ 左侧菜单最下方 Developer settings（开发者设置）→ Personal access tokens → Fine-grained tokens。")
                step(3, "新建 Token",
                     "点 Generate new token（生成新令牌）。Token name 随便起，比如 Getipa；Expiration（过期时间）建议选 90 天或自定义一年，到期后重新生成一个替换即可。")
                step(4, "权限保持最小",
                     "Repository access 选 Public repositories（公开仓库只读）即可，Getipa 只需要读公开仓库信息，不需要任何写权限。其他权限全部不用勾。")
                step(5, "生成并立刻复制",
                     "点页面下方 Generate token，页面会显示一串以 github_pat_ 开头的字符。立刻复制保存——它只显示这一次，关掉页面就再也看不到了，只能重新生成。")
                step(6, "粘贴到 Getipa",
                     "回到 Getipa「设置 → GitHub Token（可选）」，把复制的 Token 粘贴进输入框，点「保存 Token」。看到绿色「已设置 Token」就成功了。")
                step(7, "验证生效",
                     "回商店下拉刷新，或在设置里点「立即检查全部更新」。不再频繁提示 API 额度用完，即说明 Token 已生效。")

                Text("注意事项")
                    .font(.headline)
                VStack(alignment: .leading, spacing: 6) {
                    Text("• Token 相当于你账号的一把钥匙，不要发给任何人，也不要截图外传。")
                    Text("• 如果怀疑泄露：回 GitHub 的 Fine-grained tokens 页面点该 Token 的 Delete 立刻撤销，再生成新的替换。")
                    Text("• Token 过期后 Getipa 会退回每小时 60 次额度，按上面步骤重新生成并粘贴即可。")
                    Text("• 不想用了：在 Getipa 设置里点「删除 Token」，本机钥匙串里的记录会被清除。")
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("GitHub Token 教程")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.indigo))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}


/// 已屏蔽项目列表：可逐个解除屏蔽，解除后可再次出现在热门精选。
struct BlockedListView: View {
    @State private var blocked: [String: String] = HotBlockStore.loadAll()

    var body: some View {
        List {
            if blocked.isEmpty {
                Text("暂无已屏蔽项目。在项目详情页收藏按钮旁点屏蔽按钮即可屏蔽。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(blocked.sorted { $0.value < $1.value }, id: \.key) { id, fullName in
                    HStack {
                        Text(fullName)
                            .font(.subheadline)
                        Spacer()
                        Button("解除屏蔽") {
                            HotBlockStore.unblock(id: id)
                            blocked = HotBlockStore.loadAll()
                        }
                        .font(.subheadline)
                    }
                }
            }
        }
        .navigationTitle("已屏蔽项目")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { blocked = HotBlockStore.loadAll() }
    }
}
