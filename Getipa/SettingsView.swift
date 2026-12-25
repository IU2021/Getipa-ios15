import SwiftUI
import UIKit
import UserNotifications
import UniformTypeIdentifiers
import CoreImage.CIFilterBuiltins

struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var shortcutCenter = ShortcutCenterStore.shared
    @ObservedObject private var onlineSource = OnlineSourceManager.shared
    @State private var showOnlineShare = false
    @State private var tokenInput = ""
    @State private var showClearConfirm = false
    @State private var clearConfirmInput = ""
    @State private var message: String?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// 宽高双 regular（Duo 内屏 / iPad）表单限宽居中；窄屏原样全宽。
    private var isWide: Bool {
        AdaptiveLayout.isWide(horizontal: horizontalSizeClass,
                              vertical: verticalSizeClass)
    }
    // 备份导出/导入、AltStore 源导出（共用一个分享页状态，避免多 sheet 冲突）
    @State private var shareItem: ShareItem?
    /// 分享页关闭后要汇报的结果（Alt 导出计数），关闭时弹提示。
    @State private var shareDismissMessage: String?
    @State private var showBackupImporter = false
    @State private var pendingImport: PendingBackupImport?
    // 镜像测速
    @State private var speedResults: [MirrorSpeedResult] = []
    @State private var isSpeedTesting = false
    @State private var speedTestTask: Task<Void, Never>?
    // 通知权限 / 后台刷新状态（进页面与回前台时刷新）
    @State private var notificationStatus: UNAuthorizationStatus?
    @State private var backgroundRefreshStatus: UIBackgroundRefreshStatus = .available
    @Environment(\.scenePhase) private var scenePhase

    static var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.9"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "41"
        return "v\(version) (\(build))"
    }

    @ViewBuilder private var updateAndReminderSections: some View {
                Section(L10n.t("更新监控")) {
                    Picker(L10n.t("默认发布通道"), selection: $settings.defaultChannel) {
                        ForEach(ReleaseChannel.allCases) { channel in
                            Text(L10n.t(channel.displayName)).tag(channel)
                        }
                    }
                    Text(L10n.t("新收藏/下载项目默认跟随此通道检查更新：稳定只认正式版，Beta 含 alpha/beta/rc，Nightly 含开发构建。每个项目可在「更新」页长按单独切换通道。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button {
                        Task { await library.checkForUpdates() }
                    } label: {
                        if library.isCheckingUpdates {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text(L10n.t("正在检查…"))
                            }
                        } else {
                            Text(L10n.t("立即检查全部更新"))
                        }
                    }
                    .disabled(library.isCheckingUpdates)
                    if let last = library.lastCheckMessage {
                        Text(last).font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section(L10n.t("提醒")) {
                    Toggle(L10n.t("下载完成提醒"), isOn: $settings.downloadCompleteAlertEnabled)
                        .onChange(of: settings.downloadCompleteAlertEnabled) { enabled in
                            if enabled {
                                NotificationManager.requestAuthorizationIfNeeded()
                            }
                        }
                    Text(L10n.t("开启后，下载完成时发本地通知，App 在前台时弹窗提醒；关闭后下载完成不打扰，可在「已下载」查看。通知权限未授权时只保留前台弹窗，不会反复请求权限。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle(L10n.t("发现更新通知"), isOn: $settings.notifyUpdateEnabled)
                    Toggle(L10n.t("无更新时也通知"), isOn: $settings.notifyNoUpdateEnabled)
                    Toggle(L10n.t("快捷指令中心新卡片通知"), isOn: $settings.notifyShortcutCardEnabled)
                    Text(L10n.t("事事有回应、不需要手动操作：检查、下载开始/完成/失败等结果都会通知到位，点通知直达对应页面；App 在前台时改用桌宠气泡，不重复双响。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Label(L10n.t("通知权限"), systemImage: "bell.badge")
                        Spacer()
                        Text(notificationStatusText)
                            .foregroundStyle(notificationStatusColor)
                    }
                    HStack {
                        Label(L10n.t("后台刷新"), systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        Text(backgroundRefreshStatusText)
                            .foregroundStyle(backgroundRefreshStatusColor)
                    }
                    Text(L10n.t("后台刷新可用时，Getipa 才能在后台定期检查监控项目的更新并推送通知；若显示已关闭/受限，请到系统「设置 → 通用 → 后台 App 刷新」中开启（低电量模式下也会受限）。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button {
                        sendTestNotification()
                    } label: {
                        Label(L10n.t("发送测试通知"), systemImage: "paperplane")
                    }
                    if notificationStatus == .denied {
                        Button {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            Label(L10n.t("通知已被拒绝，前往系统设置开启"), systemImage: "gearshape")
                        }
                    }
                }

    }

    @ViewBuilder private var mirrorSection: some View {
                Section(L10n.t("下载镜像")) {
                    Toggle(L10n.t("展示加速（镜像）"), isOn: $settings.displayMirrorEnabled)
                    Text(L10n.t("开启后，首页推荐/推送源列表、热门池与图标等 GitHub 展示链接默认套镜像快速加载，失败自动回退直连，解决首次打开直连慢、空白的问题。只影响展示，不改变 IPA 下载方式。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle(L10n.t("启用下载镜像"), isOn: $settings.mirrorEnabled)
                    if settings.mirrorEnabled {
                        TextField(L10n.t("镜像前缀，如 https://gh-proxy.example.com/"), text: $settings.mirrorPrefix)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        Text(L10n.t("自带示例前缀（点选自动填入）："))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(MirrorExamples.prefixes, id: \.self) { prefix in
                            Button {
                                settings.mirrorPrefix = prefix
                                message = L10n.f("镜像前缀已填入：%@", String(describing: prefix))
                            } label: {
                                HStack {
                                    Text(prefix)
                                        .font(.system(.subheadline, design: .monospaced))
                                    Spacer()
                                    if settings.mirrorPrefix == prefix {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.green)
                                    }
                                }
                            }
                        }
                        Text(L10n.t("格式：镜像前缀 + 原始完整下载链接。开启后，本地下载和一键转入 LCSign 的链接都会套镜像。镜像模式为单连接下载（镜像站普遍限制单 IP 并发连接，多连接会被限流甚至卡死），直连时才使用多连接分块。下载走系统网络，开启 VPN/代理全局或分流命中时自动享受节点加速。安全提示：镜像服务器能看到并可能篡改下载内容，请只使用你信任的镜像；Getipa 与 LCSign 都会用 SHA256 校验，校验不符时会警告或拒绝导入。"))
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else {
                        Text(L10n.t("默认关闭。国内直连 GitHub 下载慢或失败时，可开启并填入你信任的镜像前缀。"))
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
                                Text(L10n.t("正在测速…点此取消"))
                            }
                        } else {
                            Label(L10n.f("测速（内置镜像%@）", String(describing: settings.mirrorPrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : L10n.t(" + 当前前缀"))),
                                  systemImage: "speedometer")
                        }
                    }
                    ForEach(speedResults) { result in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(result.prefix)
                                    .font(.system(.subheadline, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(speedStatusText(result))
                                    .font(.caption)
                                    .foregroundStyle(speedStatusColor(result))
                            }
                            Spacer()
                            if result.id == fastestSpeedResult?.id,
                               result.successMilliseconds != nil {
                                Text(L10n.t("最快"))
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.green.opacity(0.15), in: Capsule())
                                    .foregroundStyle(.green)
                            }
                            if result.successMilliseconds != nil {
                                Button(L10n.t("使用")) {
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
                            Label(L10n.f("一键使用最快镜像（%@ ms）", String(describing: fastest.successMilliseconds ?? 0)),
                                  systemImage: "bolt.fill")
                        }
                    }
                    Text(L10n.t("测速方法：逐个对镜像发小请求，只取 Getipa 最新 IPA 的前 64KB 计时（单个超时 8 秒），不下载完整文件。测速不会自动改设置，点「使用」才会填入前缀并开启镜像。结果只代表此刻的网络，镜像站限流或抽风时可能与实际下载速度不一致。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
    }

    @ViewBuilder private var followSection: some View {
                Section(L10n.t("关注与来源")) {
                    VStack(spacing: 10) {
                        Text(L10n.t("扫码关注公众号"))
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
                                    Label(L10n.t("保存到相册"), systemImage: "square.and.arrow.down")
                                }
                            }
                        Text(L10n.t("长按二维码可保存到相册，再到微信扫一扫识别关注「少年歌行 Pro」。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    Button {
                        openTelegramChannel()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "paperplane.fill")
                                .font(.title3)
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .background(Circle().fill(Color(red: 0.15, green: 0.65, blue: 0.95)))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.t("少年歌行频道"))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(L10n.t("Telegram 频道 @sngxpost · 新 IPA 与更新第一时间发布"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                            Text(L10n.t("一键关注"))
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color(red: 0.15, green: 0.65, blue: 0.95).opacity(0.15),
                                            in: Capsule())
                                .foregroundStyle(Color(red: 0.1, green: 0.55, blue: 0.85))
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Link(destination: URL(string: "https://github.com/sngxpro3/Getipa")!) {
                        HStack {
                            Label(L10n.t("GitHub 仓库"), systemImage: "chevron.left.forwardslash.chevron.right")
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
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(L10n.t("语言")) {
                    Picker(L10n.t("界面语言"), selection: $settings.appLanguage) {
                        ForEach(L10n.supported, id: \.code) { option in
                            Text(option.name).tag(option.code)
                        }
                    }
                    Text(L10n.t("默认跟随系统语言；手动选择后立即生效。推荐语、软件源内容与通知暂不翻译。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section(L10n.t("GitHub Token（可选）")) {
                    if settings.hasToken {
                        Label(L10n.t("已设置 Token，API 额度为每小时 5000 次"), systemImage: "checkmark.shield.fill")
                            .foregroundStyle(.green)
                        Button(L10n.t("删除 Token"), role: .destructive) {
                            settings.deleteToken()
                            message = L10n.t("Token 已删除。")
                        }
                    } else {
                        Text(L10n.t("未登录时 GitHub API 每小时只有 60 次，商店筛选和更新检查容易受限。填入你自己的 GitHub Token（只需公开仓库只读权限）可提高到每小时 5000 次。Token 只存在本机钥匙串，不会上传。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        SecureField(L10n.t("粘贴 GitHub Token"), text: $tokenInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button(L10n.t("保存 Token")) {
                            settings.saveToken(tokenInput)
                            tokenInput = ""
                            message = settings.hasToken ? L10n.t("Token 已保存到钥匙串。") : L10n.t("Token 为空，未保存。")
                        }
                        .disabled(tokenInput.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    NavigationLink {
                        TokenTutorialView()
                    } label: {
                        Label(L10n.t("点击查看教程"), systemImage: "book.pages")
                    }
                }

                mirrorSection

                Section(L10n.t("热门精选")) {
                    Stepper(L10n.f("每页显示条数：%@ 条", String(describing: settings.hotPageSize)),
                            value: $settings.hotPageSize, in: 3...10)
                    Text(L10n.t("商店「热门精选」每批随机展示的项目数，3~10 条可选，默认 3 条。改完回商店即按新条数展示，点「换一批」随机换一组。一轮内看过的项目不重复出现，整池看完后自动开始新一轮。候选池含 AltGallery 精选源应用。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    NavigationLink {
                        BlockedListView()
                    } label: {
                        Label(L10n.t("已屏蔽项目"), systemImage: "eye.slash")
                    }
                    Text(L10n.t("在项目详情页点屏蔽按钮后，该项目永不主动出现在热门精选（手动搜索仍可搜到），可在此解除屏蔽。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section(L10n.t("桌宠")) {
                    NavigationLink {
                        PetSettingsView()
                    } label: {
                        Label(L10n.t("桌宠形象与开关"), systemImage: "pawprint.fill")
                    }
                    Text(L10n.t("默认开启鲸鱼娘陪伴；可更换形象（预览免下载，点选才下载素材包）或关闭，关闭后不会自动开启。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                updateAndReminderSections

                Section(L10n.t("存储")) {
                    HStack {
                        Text(L10n.t("本地下载"))
                        Spacer()
                        Text(L10n.f("%@ 个文件 · %@", String(describing: library.downloads.count), String(describing: Format.fileSize(library.totalDownloadSize))))
                            .foregroundStyle(.secondary)
                    }
                    Button(L10n.t("清空本地下载"), role: .destructive) {
                        showClearConfirm = true
                    }
                    .disabled(library.downloads.isEmpty)
                }

                Section(L10n.t("备份与恢复")) {
                    Button {
                        exportBackup()
                    } label: {
                        Label(L10n.t("导出备份（JSON）"), systemImage: "square.and.arrow.up")
                    }
                    Button {
                        showBackupImporter = true
                    } label: {
                        Label(L10n.t("导入备份（JSON）"), systemImage: "square.and.arrow.down")
                    }
                    .disabled(library.isCheckingUpdates)
                    Button {
                        exportAltSource()
                    } label: {
                        Label(L10n.t("导出监控为 AltStore 源（JSON）"),
                              systemImage: "square.and.arrow.up.on.square")
                    }
                    onlineSourceRows
                    Text(L10n.t("备份包含收藏/监控条目、软件源、已屏蔽项目、搜索历史和主要设置（镜像与展示加速、每页条数、发布通道、通知开关、界面语言），不包含 GitHub Token，也不包含已下载的 IPA 文件。导出经分享页保存到「文件」等位置；导入可选合并恢复（保留本地独有条目）或全覆盖恢复（以备份整体替换，本地独有条目会被清掉，Getipa 自身监控保留），旧版（v1/v2）备份也可导入。导入前会自动把当前配置快照到 Documents 以便回滚。软件源、屏蔽与设置导入后即时生效；监控与搜索历史需导入后立即重启 Getipa 生效，重启前不要先下载、收藏或搜索，以免旧状态覆盖导入结果。另外可把监控中的项目导出为 AltStore 标准源文件，分享给 AltStore/SideStore 添加。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                // 分享页 / 文件选择 / 导入确认挂在备份区上，
                // 避免与根视图已有的两个 alert 叠在同一层互相干扰。
                .sheet(item: $shareItem, onDismiss: {
                    if let summary = shareDismissMessage {
                        shareDismissMessage = nil
                        message = summary
                    }
                }) { share in
                    ShareSheet(items: [share.url])
                }
                .sheet(isPresented: $showOnlineShare) {
                    if let state = onlineSource.state {
                        OnlineSourceShareView(urlString: state.urlString)
                    }
                }
                .fileImporter(isPresented: $showBackupImporter,
                              allowedContentTypes: [.json],
                              allowsMultipleSelection: false) { result in
                    handleBackupFilePick(result)
                }
                .alert(L10n.t("导入备份？"), isPresented: Binding(
                    get: { pendingImport != nil },
                    set: { if !$0 { pendingImport = nil } }
                ), presenting: pendingImport) { pending in
                    Button(L10n.t("合并恢复")) {
                        pendingImport = nil
                        applyPendingImport(pending, mode: .merge)
                    }
                    Button(L10n.t("全覆盖恢复"), role: .destructive) {
                        pendingImport = nil
                        applyPendingImport(pending, mode: .overwrite)
                    }
                    Button(L10n.t("取消"), role: .cancel) { pendingImport = nil }
                } message: { pending in
                    Text(importConfirmationText(pending))
                }

                Section(L10n.t("快捷指令与链接")) {
                    NavigationLink {
                        ShortcutCenterView()
                    } label: {
                        HStack {
                            Label(L10n.t("快捷指令中心"), systemImage: "square.grid.2x2.fill")
                            Spacer()
                            if shortcutCenter.newCount > 0 {
                                Text("\(shortcutCenter.newCount)")
                                    .font(.caption2.bold()).foregroundStyle(.white)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Color.red, in: Capsule())
                            }
                        }
                    }
                    NavigationLink {
                        ActionsGuideView()
                    } label: {
                        Label(L10n.t("快捷指令与 URL Scheme 说明"), systemImage: "bolt.fill")
                    }
                    Text(L10n.t("在快捷指令中查更新、下载、收藏，或用 getipa:// 链接打开页面、项目与软件源。点进查看全部动作与示例。"))
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section(L10n.t("使用说明")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.t("1. 商店分「热门精选」（按 GitHub 热度自动筛选带 IPA 的项目）与「少年歌行pro推荐」（人工推荐）两条链路。"))
                        Text(L10n.t("2. 点进项目后，「一键转入 LCSign」会把下载直链交给 LCSign，由 LCSign 下载并导入为项目；签名与安装在 LCSign 中用你自己的证书完成。"))
                        Text(L10n.t("3. 「下载到本地」把 IPA 保存在 Getipa 内并做 SHA256 校验，之后可在「已下载」通过分享面板转入 LCSign。"))
                        Text(L10n.t("4. 下载、收藏或转入过的项目会自动监控更新，有新版发本地通知，也可在「更新」页一键转入新版。"))
                        Text(L10n.t("5. 本 App 发布的是未签名 IPA，需用 LCSign 等工具以自己的开发者证书签名后安装。"))
                    }
                    .font(.subheadline)
                }

                Section(L10n.t("关于")) {
                    HStack {
                        Text("Getipa")
                        Spacer()
                        Text(Self.versionText).foregroundStyle(.secondary)
                    }
                    Text(L10n.t("轻量版 IPA 商店客户端：浏览 GitHub Release 中带 IPA 的开源项目，下载并一键转入 LCSign。灵感参考 Komi Store，感谢其商店化浏览与资产筛选的思路。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(L10n.t("与 GitHub、Komi Store、LCSign 无隶属关系。所有 IPA 均来自第三方开发者在 GitHub 的公开发布，下载与安装风险自担，请只安装你信任的项目。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                followSection

                Section {
                    VStack(spacing: 4) {
                        Text(L10n.t("开发者：公众号少年歌行pro"))
                            .font(.subheadline.weight(.semibold))
                        Text(L10n.f("Getipa %@ · Apache-2.0 开源", String(describing: Self.versionText)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
            }
            .frame(maxWidth: isWide ? 820 : .infinity)
            .frame(maxWidth: .infinity)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(L10n.t("设置"))
            .onAppear {
                refreshNotificationAndBackgroundStatus()
                Task { await onlineSource.syncIfNeeded() }
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active { refreshNotificationAndBackgroundStatus() }
            }
            .alert(L10n.t("清空全部本地下载？"), isPresented: $showClearConfirm) {
                TextField(L10n.t("请输入：确认清空"), text: $clearConfirmInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button(L10n.t("清空"), role: .destructive) {
                    library.clearAllDownloads()
                    clearConfirmInput = ""
                    message = L10n.t("本地下载已清空，更新监控记录保留。")
                }
                .disabled(clearConfirmInput != "确认清空")
                Button(L10n.t("取消"), role: .cancel) { clearConfirmInput = "" }
            } message: {
                Text(L10n.f("将删除全部 %@ 个本地 IPA 文件（更新监控记录保留）。为防误清，请输入「确认清空」四个字后才能执行。", String(describing: library.downloads.count)))
            }
            .alert(L10n.t("提示"), isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )) {
                Button(L10n.t("知道了"), role: .cancel) { message = nil }
            } message: {
                Text(message ?? "")
            }
        }
    }
    // MARK: - 在线订阅源（v1.5.9）

    @ViewBuilder private var onlineSourceRows: some View {
        if let state = onlineSource.state {
            HStack {
                Label(L10n.t("我的在线订阅源"), systemImage: "link.circle.fill")
                    .foregroundStyle(.green)
                Spacer()
                Text(state.hosting == .gist ? "GitHub Gist" : L10n.t("免登录托管"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(state.urlString)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
            if let lastSyncAt = state.lastSyncAt {
                Text(L10n.f("上次同步：%@", Format.date(lastSyncAt)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let lastError = state.lastError {
                Text(L10n.f("上次同步失败：%@", lastError))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            HStack(spacing: 16) {
                Button {
                    UIPasteboard.general.string = state.urlString
                    message = L10n.t("在线订阅链接已复制。")
                } label: {
                    Label(L10n.t("复制链接"), systemImage: "doc.on.doc")
                }
                Button {
                    showOnlineShare = true
                } label: {
                    Label(L10n.t("分享/二维码"), systemImage: "qrcode")
                }
            }
            .font(.subheadline)
            Button {
                runOnlineSourceSync()
            } label: {
                if onlineSource.isWorking {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(L10n.t("正在同步…"))
                    }
                } else if onlineSource.hostingMismatch {
                    Label(L10n.t("切换托管并生成新链接"),
                          systemImage: "arrow.triangle.2.circlepath")
                } else {
                    Label(L10n.t("立即同步在线源"),
                          systemImage: "arrow.triangle.2.circlepath")
                }
            }
            .disabled(onlineSource.isWorking)
            Button(role: .destructive) {
                onlineSource.disable()
                message = L10n.t("在线订阅源已停用并移除挂载，停止自动同步。远程托管内容不保证删除，已分享的链接仍可能可达且不再更新；Gist 未自动删除，可自行到 GitHub 删除。")
            } label: {
                Label(L10n.t("停用在线订阅源"), systemImage: "link.badge.plus")
            }
            .disabled(onlineSource.isWorking)
        } else {
            Button {
                runOnlineSourceSync()
            } label: {
                if onlineSource.isWorking {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(L10n.t("正在生成…"))
                    }
                } else {
                    Label(L10n.t("生成在线订阅链接"),
                          systemImage: "link.circle.fill")
                }
            }
            .disabled(onlineSource.isWorking)
        }
        Toggle(L10n.t("使用 GitHub Gist 托管在线源"),
               isOn: $onlineSource.useGist)
            .disabled(onlineSource.isWorking)
        Text(L10n.t("在线订阅：把监控项目生成固定链接，分享给别人即可在 AltStore/SideStore/Getipa 添加订阅，监控变化后自动同步、链接不变，并自动挂载到你的软件源列表。默认免登录一步生成；打开上方开关改用 GitHub Gist（需 Token 带 gist 权限，secret Gist 固定链接）。链接公开可达，知道链接的人能看到源内应用与下载地址；源里只含应用与下载直链，不含 Token 与个人配置，请只分享给信任的人。"))
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    @MainActor
    private func runOnlineSourceSync() {
        Task {
            do {
                message = try await onlineSource.generateOrSync()
            } catch {
                message = (error as? LocalizedError)?.errorDescription
                    ?? L10n.f("在线源同步失败：%@", error.localizedDescription)
            }
        }
    }

    // MARK: - 备份导出 / 导入

    @MainActor
    private func exportBackup() {
        do {
            let url = try BackupManager.exportToTempFile(
                settings: settings, library: library)
            shareDismissMessage = nil
            shareItem = ShareItem(url: url)
        } catch {
            message = (error as? LocalizedError)?.errorDescription
                ?? L10n.f("导出失败：%@", String(describing: error.localizedDescription))
        }
    }

    /// 导出监控项目为 AltStore 源：生成文件经分享页保存，
    /// 关闭分享页后汇报导出/跳过/派生 Bundle ID 计数；
    /// 无可导出项目时直接提示，不生成空文件。
    @MainActor
    private func exportAltSource() {
        do {
            let result = try AltSourceExporter.exportToTempFile(library: library)
            shareDismissMessage = L10n.f(
                "AltStore 源已生成：导出 %@ 个应用，跳过 %@ 个（无可用直链、直链已过期或 Bundle ID 重复），其中 %@ 个无真实 Bundle ID、已用派生标识。把导出的文件分享或保存后，在 AltStore/SideStore 里添加该源即可。",
                String(describing: result.exportedCount),
                String(describing: result.skippedCount),
                String(describing: result.derivedBundleIDCount))
            shareItem = ShareItem(url: result.url)
        } catch {
            message = (error as? LocalizedError)?.errorDescription
                ?? L10n.f("导出失败：%@", String(describing: error.localizedDescription))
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
            message = L10n.f("读取备份文件失败：%@", String(describing: error.localizedDescription))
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
                message = L10n.f("读取备份文件失败：%@", String(describing: error.localizedDescription))
            }
        }
    }

    @MainActor
    private func importConfirmationText(_ pending: PendingBackupImport) -> String {
        let backup = pending.backup
        var lines = [L10n.f("文件：%@", String(describing: pending.fileName))]
        if let exportedAt = backup.exportedAt {
            lines.append(L10n.f("导出时间：%@", String(describing: Format.date(exportedAt))))
        }
        lines.append(L10n.f("备份内容：监控/收藏 %@ 条、", String(describing: backup.trackedItems.count))
            + L10n.f("软件源 %@ 个、", String(describing: backup.softwareSources.count))
            + L10n.f("屏蔽 %@ 条、", String(describing: backup.blockedRepos.count))
            + L10n.f("搜索历史 %@ 条，", String(describing: backup.searchHistory.count))
            + L10n.t("主要设置将被覆盖（GitHub Token 不受影响）。"))
        lines.append(L10n.t("点「合并恢复」保留本地独有条目；点「全覆盖恢复」以备份整体替换监控、软件源、屏蔽、搜索历史与设置（本地独有条目会被清掉，Getipa 自身监控保留）。两种方式导入前都会自动把当前配置快照到 Documents，可用快照文件恢复。")
            + L10n.t("软件源即时生效；导入后请立即重启 Getipa 使监控与搜索历史生效。"))
        return lines.joined(separator: "\n")
    }

    @MainActor
    private func applyPendingImport(_ pending: PendingBackupImport,
                                    mode: BackupImportMode) {
        do {
            let summary = try BackupManager.apply(
                pending.backup, mode: mode,
                settings: settings, library: library)
            message = summary
                + L10n.t("\n\n请立即重启 Getipa（从后台划掉后重新打开）使监控与搜索历史生效；")
                + L10n.t("重启前不要先下载、收藏或搜索，以免旧状态覆盖导入结果。")
                + L10n.t("软件源、屏蔽列表与设置已即时生效。")
        } catch {
            message = (error as? LocalizedError)?.errorDescription
                ?? L10n.f("导入失败：%@", String(describing: error.localizedDescription))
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
        let kind = result.isCustom ? L10n.t("当前自定义 · ") : L10n.t("内置 · ")
        switch result.status {
        case .pending:
            return kind + L10n.t("等待测速")
        case .testing:
            return kind + L10n.t("测速中…")
        case .success(let milliseconds):
            return kind + "\(milliseconds) ms"
        case .failure(let reason):
            return kind + L10n.f("失败：%@", String(describing: reason))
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
            speedResults[index].status = .failure(L10n.t("已取消"))
        }
    }

    /// 一键填入并开启镜像（测速本身不自动改设置，到这里才改）。
    @MainActor
    private func useMirrorPrefix(_ prefix: String) {
        settings.mirrorPrefix = prefix
        settings.mirrorEnabled = true
        message = L10n.f("已填入并开启镜像：%@", String(describing: prefix))
    }

    // MARK: - TG 频道 / 通知状态与测试

    /// 一键跳转 TG 频道：优先 tg:// 深链直达 Telegram App，
    /// 打不开（未装 TG 等）降级 https://t.me 网页。
    /// 用 open 的完成回调判断成败，不依赖 canOpenURL，
    /// 因此即使 Info.plist 未声明 tg scheme 也能直达；
    /// 仍建议在 LSApplicationQueriesSchemes 中补上 tg 以便日后 canOpenURL 预检。
    private func openTelegramChannel() {
        let appURL = URL(string: "tg://resolve?domain=sngxpost")!
        let webURL = URL(string: "https://t.me/sngxpost")!
        UIApplication.shared.open(appURL, options: [:]) { success in
            if !success {
                UIApplication.shared.open(webURL)
            }
        }
    }

    private var notificationStatusText: String {
        guard let notificationStatus else { return L10n.t("读取中…") }
        switch notificationStatus {
        case .authorized: return L10n.t("已授权")
        case .denied: return L10n.t("未授权（已拒绝）")
        case .notDetermined: return L10n.t("未决定")
        case .provisional: return L10n.t("已授权（临时/静默）")
        case .ephemeral: return L10n.t("已授权（临时）")
        @unknown default: return L10n.t("未知")
        }
    }

    private var notificationStatusColor: Color {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral: return .green
        case .denied: return .red
        default: return .secondary
        }
    }

    private var backgroundRefreshStatusText: String {
        switch backgroundRefreshStatus {
        case .available: return L10n.t("可用")
        case .denied: return L10n.t("已关闭")
        case .restricted: return L10n.t("受限")
        @unknown default: return L10n.t("未知")
        }
    }

    private var backgroundRefreshStatusColor: Color {
        backgroundRefreshStatus == .available ? .green : .orange
    }

    @MainActor
    private func refreshNotificationAndBackgroundStatus() {
        backgroundRefreshStatus = UIApplication.shared.backgroundRefreshStatus
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            Task { @MainActor in
                notificationStatus = settings.authorizationStatus
            }
        }
    }

    /// 测试通知：未决定先请求权限，授权后延迟 2 秒发一条本地通知
    /// （留出切到后台/锁屏的时间，前台是否横幅取决于系统呈现设置）；
    /// 已拒绝则提示去系统设置开启，不反复弹窗请求。
    @MainActor
    private func sendTestNotification() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            Task { @MainActor in
                notificationStatus = settings.authorizationStatus
                switch settings.authorizationStatus {
                case .notDetermined:
                    center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                        Task { @MainActor in
                            refreshNotificationAndBackgroundStatus()
                            if granted {
                                scheduleTestNotification()
                            } else {
                                message = L10n.t("通知权限未授予，测试通知未发送。可在系统「设置 → 通知 → Getipa」中开启后重试。")
                            }
                        }
                    }
                case .authorized, .provisional, .ephemeral:
                    scheduleTestNotification()
                case .denied:
                    message = L10n.t("通知权限已被拒绝，测试通知无法发送。请点下方按钮前往系统设置开启通知后重试。")
                @unknown default:
                    message = L10n.t("通知权限状态未知，测试通知未发送。")
                }
            }
        }
    }

    @MainActor
    private func scheduleTestNotification() {
        let content = UNMutableNotificationContent()
        content.title = L10n.t("Getipa 测试通知")
        content.body = L10n.t("通知功能正常：监控项目有新版、下载完成时都会这样提醒你。")
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "test-\(Date().timeIntervalSince1970)",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 2, repeats: false))
        UNUserNotificationCenter.current().add(request) { error in
            Task { @MainActor in
                message = error == nil
                    ? L10n.t("测试通知将在 2 秒后送达，请切到后台或锁屏查看横幅。")
                    : L10n.f("测试通知发送失败：%@", String(describing: error!.localizedDescription))
            }
        }
    }

    /// 长按二维码保存到相册（需 Info.plist 的 NSPhotoLibraryAddUsageDescription）。
    private func saveQRCodeToPhotos() {
        guard let image = UIImage(named: "WeChatQR") else {
            message = L10n.t("二维码图片读取失败。")
            return
        }
        PhotoSaver.shared.save(image) { success in
            message = success ? L10n.t("二维码已保存到相册，去微信扫一扫识别吧。")
                              : L10n.t("保存失败，请在系统设置中允许 Getipa 添加照片后重试。")
        }
    }
}


/// 在线订阅链接分享页：二维码 + 复制 + 系统分享。
private struct OnlineSourceShareView: View {
    let urlString: String
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                if let qr = Self.qrImage(for: urlString) {
                    Image(uiImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 240, height: 240)
                        .padding(16)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(
                            cornerRadius: 16, style: .continuous))
                }
                Text(urlString)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                Text(L10n.t("对方在 AltStore/SideStore/Getipa 里添加这个源地址，即可订阅你监控中的应用；内容会自动同步，链接不变。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: 16) {
                    Button {
                        UIPasteboard.general.string = urlString
                        copied = true
                    } label: {
                        Label(copied ? L10n.t("已复制") : L10n.t("复制链接"),
                              systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.borderedProminent)
                    if let url = URL(string: urlString) {
                        ShareLink(item: url) {
                            Label(L10n.t("分享"), systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                Spacer()
            }
            .padding()
            .navigationTitle(L10n.t("在线订阅源"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.t("完成")) { dismiss() }
                }
            }
        }
    }

    private static func qrImage(for string: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(
            by: CGAffineTransform(scaleX: 12, y: 12))
        guard let cgImage = CIContext().createCGImage(
            scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}


/// 已解析校验、等待用户确认合并/全覆盖恢复的备份。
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
                Text(L10n.t("为什么要填 Token？"))
                    .font(.headline)
                Text(L10n.t("不填也能用：GitHub 对未登录请求每小时只给 60 次额度，商店筛选、搜索和更新检查都靠它，逛几下就可能用完。填入你自己的 GitHub Token 后额度升到每小时 5000 次，基本用不完。Token 只保存在本机钥匙串，Getipa 不会把它上传到任何服务器。"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                step(1, L10n.t("登录 GitHub 网页版"),
                     L10n.t("用浏览器打开 github.com 并登录你的账号（手机浏览器也可以，建议用电脑更方便）。没有账号先免费注册一个。"))
                step(2, L10n.t("打开开发者设置"),
                     L10n.t("点头像 → Settings（设置）→ 左侧菜单最下方 Developer settings（开发者设置）→ Personal access tokens → Fine-grained tokens。"))
                step(3, L10n.t("新建 Token"),
                     L10n.t("点 Generate new token（生成新令牌）。Token name 随便起，比如 Getipa；Expiration（过期时间）建议选 90 天或自定义一年，到期后重新生成一个替换即可。"))
                step(4, L10n.t("权限保持最小"),
                     L10n.t("Repository access 选 Public repositories（公开仓库只读）即可，Getipa 只需要读公开仓库信息，不需要任何写权限。其他权限全部不用勾。"))
                step(5, L10n.t("生成并立刻复制"),
                     L10n.t("点页面下方 Generate token，页面会显示一串以 github_pat_ 开头的字符。立刻复制保存——它只显示这一次，关掉页面就再也看不到了，只能重新生成。"))
                step(6, L10n.t("粘贴到 Getipa"),
                     L10n.t("回到 Getipa「设置 → GitHub Token（可选）」，把复制的 Token 粘贴进输入框，点「保存 Token」。看到绿色「已设置 Token」就成功了。"))
                step(7, L10n.t("验证生效"),
                     L10n.t("回商店下拉刷新，或在设置里点「立即检查全部更新」。不再频繁提示 API 额度用完，即说明 Token 已生效。"))

                Text(L10n.t("注意事项"))
                    .font(.headline)
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.t("• Token 相当于你账号的一把钥匙，不要发给任何人，也不要截图外传。"))
                    Text(L10n.t("• 如果怀疑泄露：回 GitHub 的 Fine-grained tokens 页面点该 Token 的 Delete 立刻撤销，再生成新的替换。"))
                    Text(L10n.t("• Token 过期后 Getipa 会退回每小时 60 次额度，按上面步骤重新生成并粘贴即可。"))
                    Text(L10n.t("• 不想用了：在 Getipa 设置里点「删除 Token」，本机钥匙串里的记录会被清除。"))
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .toolbarBackground(.regularMaterial, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .navigationTitle(L10n.t("GitHub Token 教程"))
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
                Text(L10n.t("暂无已屏蔽项目。在项目详情页收藏按钮旁点屏蔽按钮即可屏蔽。"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(blocked.sorted { $0.value < $1.value }, id: \.key) { id, fullName in
                    HStack {
                        Text(fullName)
                            .font(.subheadline)
                        Spacer()
                        Button(L10n.t("解除屏蔽")) {
                            HotBlockStore.unblock(id: id)
                            blocked = HotBlockStore.loadAll()
                        }
                        .font(.subheadline)
                    }
                }
            }
        }
        .navigationTitle(L10n.t("已屏蔽项目"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { blocked = HotBlockStore.loadAll() }
    }
}
