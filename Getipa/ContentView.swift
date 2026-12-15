import SwiftUI

struct ContentView: View {
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var downloads = DownloadManager.shared
    @ObservedObject private var selfUpdate = SelfUpdateManager.shared
    @State private var shareItem: ShareItem?

    var body: some View {
        TabView(selection: $settings.selectedTab) {
            StoreView()
                .tabItem { Label("商店", systemImage: "bag.fill") }
                .tag(0)
            SearchView()
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                .tag(1)
            DownloadsView()
                .tabItem { Label("已下载", systemImage: "arrow.down.circle.fill") }
                .tag(2)
            UpdatesView()
                .tabItem { Label("更新", systemImage: "bell.badge.fill") }
                .badge(library.updatesAvailable.count)
                .tag(3)
            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
                .tag(4)
        }
        .task {
            // 打开 App 时检查一次更新（含 Getipa 自身新版弹窗判定）。
            await selfUpdate.checkOnLaunch()
        }
        // 自更新弹窗：有新版才弹；稍后=今天不再弹，跳过=该版本不再弹。
        .alert("Getipa 有新版本", isPresented: Binding(
            get: { selfUpdate.promptTag != nil },
            set: { if !$0 { selfUpdate.snooze() } }
        )) {
            Button("立即更新") { selfUpdate.startUpdate() }
            Button("稍后") { selfUpdate.snooze() }
            Button("跳过此版本", role: .destructive) { selfUpdate.skip() }
        } message: {
            Text("新版本 \(selfUpdate.promptTag ?? "") 已发布（当前 \(selfUpdate.currentTag)）。点「立即更新」自动下载最新版，下载完成后打开分享页，你可自选签名工具安装。")
        }
        // 自更新下载进度；关闭后若有待分享文件则打开分享页。
        .sheet(isPresented: $selfUpdate.isDownloading, onDismiss: {
            if let pending = selfUpdate.pendingShareItem {
                selfUpdate.pendingShareItem = nil
                shareItem = pending
            }
        }) {
            selfUpdateProgressSheet
        }
        .sheet(item: $shareItem) { share in
            ShareSheet(items: [share.url])
        }
        .alert("提示", isPresented: Binding(
            get: { selfUpdate.errorMessage != nil },
            set: { if !$0 { selfUpdate.errorMessage = nil } }
        )) {
            Button("知道了", role: .cancel) { selfUpdate.errorMessage = nil }
        } message: {
            Text(selfUpdate.errorMessage ?? "")
        }
        // 下载完成前台弹窗（全局一份，避免各页重复弹；开关关闭时不设置此消息）。
        .alert("下载完成", isPresented: Binding(
            get: { downloads.lastCompletedMessage != nil },
            set: { if !$0 { downloads.lastCompletedMessage = nil } }
        )) {
            Button("知道了", role: .cancel) { downloads.lastCompletedMessage = nil }
        } message: {
            Text(downloads.lastCompletedMessage ?? "")
        }
        // 已有文件直接分享（不经下载进度 sheet）时立即打开分享页。
        .onChange(of: selfUpdate.pendingShareItem?.id) { _ in
            if !selfUpdate.isDownloading, let pending = selfUpdate.pendingShareItem {
                selfUpdate.pendingShareItem = nil
                shareItem = pending
            }
        }
    }

    private var selfUpdateProgressSheet: some View {
        VStack(spacing: 16) {
            Text("正在下载 Getipa \(selfUpdate.downloadingTag ?? "")")
                .font(.headline)
            if let url = selfUpdate.downloadingAssetURL,
               let progress = downloads.progressByURL[url] {
                ProgressView(value: progress.fraction)
                Text("下载中 \(Int(progress.fraction * 100))%（\(Format.fileSize(progress.receivedBytes)) / \(Format.fileSize(progress.totalBytes))）\(progress.speedBytesPerSecond > 0 ? " · \(Format.speed(progress.speedBytesPerSecond))" : "")")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
                Text("正在准备下载…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Text("下载完成后将自动打开分享页，请选择你常用的签名工具。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("取消下载", role: .destructive) {
                selfUpdate.cancelDownload()
            }
            .buttonStyle(.bordered)
        }
        .padding(28)
        .interactiveDismissDisabled()
    }
}
