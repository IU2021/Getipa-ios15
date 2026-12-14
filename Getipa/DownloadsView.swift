import SwiftUI

struct DownloadsView: View {
    @ObservedObject private var library = LibraryStore.shared
    @ObservedObject private var downloads = DownloadManager.shared
    @State private var shareItem: ShareItem?
    @State private var pendingDelete: DownloadedItem?

    var body: some View {
        NavigationView {
            Group {
                if library.downloads.isEmpty && downloads.progressByURL.isEmpty {
                    ScrollView {
                        EmptyStateView(
                            icon: "arrow.down.circle",
                            title: "还没有本地下载",
                            message: "在商店或搜索里点「下载到本地」，IPA 会保存在这里，可随时通过分享面板转入 LCSign。"
                        )
                        .padding(.top, 60)
                    }
                } else {
                    List {
                        if !downloads.progressByURL.isEmpty {
                            Section("正在下载") {
                                ForEach(Array(downloads.progressByURL.keys.sorted()), id: \.self) { url in
                                    if let progress = downloads.progressByURL[url] {
                                        activeRow(url: url, progress: progress)
                                    }
                                }
                            }
                        }
                        Section {
                            ForEach(library.downloads) { item in
                                row(item)
                                    .swipeActions(edge: .trailing) {
                                        Button(role: .destructive) {
                                            pendingDelete = item
                                        } label: {
                                            Label("删除", systemImage: "trash")
                                        }
                                    }
                            }
                        } header: {
                            Text("共 \(library.downloads.count) 个文件，占用 \(Format.fileSize(library.totalDownloadSize))")
                        }
                    }
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("已下载")
            .sheet(item: $shareItem) { share in
                ShareSheet(items: [share.url])
            }
            .confirmationDialog("删除这个文件？", isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ), titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    if let pendingDelete { library.deleteDownload(pendingDelete) }
                    pendingDelete = nil
                }
                Button("取消", role: .cancel) { pendingDelete = nil }
            } message: {
                Text(pendingDelete?.assetName ?? "")
            }
            .alert("下载完成", isPresented: Binding(
                get: { downloads.lastCompletedMessage != nil },
                set: { if !$0 { downloads.lastCompletedMessage = nil } }
            )) {
                Button("知道了", role: .cancel) { downloads.lastCompletedMessage = nil }
            } message: {
                Text(downloads.lastCompletedMessage ?? "")
            }
        }
    }

    private func activeRow(url: String, progress: DownloadManager.Progress) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(progress.assetName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Spacer()
                Button("取消") {
                    downloads.cancelDownload(url: url)
                }
                .font(.caption)
            }
            ProgressView(value: progress.fraction)
            Text("下载中 \(Int(progress.fraction * 100))%（\(Format.fileSize(progress.receivedBytes)) / \(Format.fileSize(progress.totalBytes))）\(progress.speedBytesPerSecond > 0 ? " · \(Format.speed(progress.speedBytesPerSecond))" : "")")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private func row(_ item: DownloadedItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                RepoAvatar(urlString: item.avatarURL, fallbackKey: item.repoFullName, size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.assetName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Text("\(item.repoFullName) · \(item.tag)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(Format.fileSize(item.size)) · \(Format.date(item.downloadedAt)) 下载")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            if item.checksumOK == false {
                Label("SHA256 与 GitHub 记录不符，请谨慎使用", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if item.checksumOK == true {
                Label("SHA256 校验通过", systemImage: "checkmark.shield.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            HStack(spacing: 10) {
                Button {
                    shareItem = ShareItem(url: library.fileURL(for: item))
                } label: {
                    Label("转入 LCSign / 分享", systemImage: "square.and.arrow.up")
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
                .accessibilityLabel("删除")
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        // 整行点击进项目版本下载详情；行内按钮与左滑删除不受影响。
        .background(
            NavigationLink {
                ProjectDetailLoaderView(owner: item.owner, repo: item.repo,
                                        fullName: item.repoFullName)
            } label: {
                EmptyView()
            }
            .opacity(0)
        )
    }
}
