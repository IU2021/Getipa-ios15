import SwiftUI
import UIKit

struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var library = LibraryStore.shared
    @State private var tokenInput = ""
    @State private var showClearConfirm = false
    @State private var clearConfirmInput = ""
    @State private var message: String?

    static var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.7"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "8"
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
