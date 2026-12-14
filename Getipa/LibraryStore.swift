import Foundation
import UserNotifications

/// 本地库：已下载记录 + 收藏/关注 + 更新监控。
@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published private(set) var downloads: [DownloadedItem] = []
    @Published private(set) var tracked: [TrackedItem] = []
    @Published private(set) var isCheckingUpdates = false
    @Published var lastCheckMessage: String?

    private let api = GitHubAPI.shared

    private init() {
        downloads = Self.load([DownloadedItem].self, file: "downloads.json") ?? []
        tracked = Self.load([TrackedItem].self, file: "tracked.json") ?? []
        ensureSelfTracked()
    }

    /// Getipa 默认监控自己（sngxpro3/Getipa），无需用户任何操作：
    /// 启动时确保监控列表里有自身条目，已知版本以当前 Bundle 版本为准；
    /// 自身条目不可暂停、不可取消（见 togglePause / removeTracked 的守卫）。
    private func ensureSelfTracked() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.7"
        let currentTag = "v\(version)"
        if let index = tracked.firstIndex(where: { $0.isSelf }) {
            var changed = false
            if tracked[index].isPaused {
                tracked[index].isPaused = false
                changed = true
            }
            // App 已升级到新版时，已知版本随之前进，避免误报「有更新」。
            if TagCompare.isUpdate(latest: currentTag, known: tracked[index].knownTag) {
                tracked[index].knownTag = currentTag
                changed = true
            }
            if changed { persistTracked() }
        } else {
            tracked.insert(TrackedItem(
                owner: "sngxpro3", repo: "Getipa", repoFullName: "sngxpro3/Getipa",
                avatarURL: nil, isFavorite: false,
                knownTag: currentTag, knownAssetName: nil, knownDigest: nil,
                latestTag: nil, latestAssetName: nil, latestAssetURL: nil,
                latestAssetSize: nil, latestDigest: nil, latestPublishedAt: nil,
                lastCheckedAt: nil, isPaused: false
            ), at: 0)
            persistTracked()
        }
    }

    // MARK: - 路径与持久化

    static var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var downloadsDirectory: URL {
        let dir = documentsDirectory.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func load<T: Decodable>(_ type: T.Type, file: String) -> T? {
        let url = documentsDirectory.appendingPathComponent(file)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(T.self, from: data)
    }

    private func save<T: Encodable>(_ value: T, file: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: Self.documentsDirectory.appendingPathComponent(file), options: .atomic)
    }

    private func persistDownloads() { save(downloads, file: "downloads.json") }
    private func persistTracked() { save(tracked, file: "tracked.json") }

    // MARK: - 已下载

    func addDownload(_ item: DownloadedItem) {
        downloads.removeAll { $0.id == item.id }
        downloads.insert(item, at: 0)
        persistDownloads()
        upsertTracked(owner: item.owner, repo: item.repo, repoFullName: item.repoFullName,
                      avatarURL: item.avatarURL, knownTag: item.tag,
                      assetName: item.assetName, digest: item.sha256, favorite: nil)
    }

    func deleteDownload(_ item: DownloadedItem) {
        let fileURL = Self.downloadsDirectory.appendingPathComponent(item.fileName)
        try? FileManager.default.removeItem(at: fileURL)
        downloads.removeAll { $0.id == item.id }
        persistDownloads()
    }

    func clearAllDownloads() {
        for item in downloads {
            try? FileManager.default.removeItem(
                at: Self.downloadsDirectory.appendingPathComponent(item.fileName))
        }
        downloads = []
        persistDownloads()
    }

    var totalDownloadSize: Int64 {
        downloads.reduce(0) { $0 + $1.size }
    }

    func fileURL(for item: DownloadedItem) -> URL {
        Self.downloadsDirectory.appendingPathComponent(item.fileName)
    }

    // MARK: - 收藏 / 关注

    func isFavorite(owner: String, repo: String) -> Bool {
        tracked.first { $0.id == "\(owner)/\(repo)".lowercased() }?.isFavorite ?? false
    }

    func toggleFavorite(item: StoreItem) {
        let key = item.id
        if let index = tracked.firstIndex(where: { $0.id == key }) {
            tracked[index].isFavorite.toggle()
            // 取消收藏且从未下载过、也没有待处理更新时，移除监控记录
            if !tracked[index].isFavorite, !tracked[index].isSelf,
               !downloads.contains(where: { $0.repoFullName.lowercased() == key }) {
                tracked.remove(at: index)
            }
            persistTracked()
        } else {
            upsertTracked(owner: item.repo.ownerLogin, repo: item.repo.repoName,
                          repoFullName: item.repo.fullName,
                          avatarURL: item.repo.owner.avatarURL,
                          knownTag: item.release.tagName,
                          assetName: item.primaryAsset?.name,
                          digest: item.primaryAsset?.sha256Hex,
                          favorite: true)
            NotificationManager.requestAuthorizationIfNeeded()
        }
    }

    private func upsertTracked(owner: String, repo: String, repoFullName: String,
                               avatarURL: String?, knownTag: String,
                               assetName: String?, digest: String?, favorite: Bool?) {
        let key = "\(owner)/\(repo)".lowercased()
        if let index = tracked.firstIndex(where: { $0.id == key }) {
            tracked[index].repoFullName = repoFullName
            if let avatarURL { tracked[index].avatarURL = avatarURL }
            if let favorite { tracked[index].isFavorite = favorite }
            // 已知版本只前进不后退：新下载的 tag 更新时才覆盖
            if TagCompare.isUpdate(latest: knownTag, known: tracked[index].knownTag)
                || tracked[index].knownTag.isEmpty {
                tracked[index].knownTag = knownTag
                tracked[index].knownAssetName = assetName
                tracked[index].knownDigest = digest
            }
        } else {
            tracked.append(TrackedItem(
                owner: owner, repo: repo, repoFullName: repoFullName,
                avatarURL: avatarURL, isFavorite: favorite ?? false,
                knownTag: knownTag, knownAssetName: assetName, knownDigest: digest,
                latestTag: nil, latestAssetName: nil, latestAssetURL: nil,
                latestAssetSize: nil, latestDigest: nil, latestPublishedAt: nil,
                lastCheckedAt: nil
            ))
        }
        persistTracked()
    }


    /// 通过 LCSign 转入某个版本后，把该项目纳入更新监控（不改变收藏状态）。
    func trackImported(item: StoreItem, release: GHRelease) {
        upsertTracked(owner: item.repo.ownerLogin, repo: item.repo.repoName,
                      repoFullName: item.repo.fullName,
                      avatarURL: item.repo.owner.avatarURL,
                      knownTag: release.tagName,
                      assetName: release.ipaAssets.first?.name,
                      digest: release.ipaAssets.first?.sha256Hex,
                      favorite: nil)
        NotificationManager.requestAuthorizationIfNeeded()
    }

    var favorites: [TrackedItem] { tracked.filter { $0.isFavorite } }
    /// 有更新且未暂停的项目（暂停的不进「有更新」区、不计角标）。
    var updatesAvailable: [TrackedItem] { tracked.filter { $0.hasUpdate && !$0.isPaused } }
    var pausedCount: Int { tracked.filter { $0.isPaused }.count }

    /// 用户已把新版转入 LCSign（或手动忽略）后，把已知版本推进到最新。
    func markUpdateHandled(_ item: TrackedItem) {
        guard let index = tracked.firstIndex(where: { $0.id == item.id }),
              let latestTag = tracked[index].latestTag else { return }
        tracked[index].knownTag = latestTag
        tracked[index].knownAssetName = tracked[index].latestAssetName
        tracked[index].knownDigest = tracked[index].latestDigest
        persistTracked()
    }

    /// 手动确认实际已装版本：纠正「安装失败却被标记为最新」的情况。
    /// knownTag 改为用户点选的 tag 后 hasUpdate 自动重算：
    /// 低于最新则重新显示有更新并补发一次通知，等于最新则不再提醒。
    /// Getipa 自身已知版本跟随当前 App 版本，不允许手动改。
    func setKnownVersion(_ item: TrackedItem, release: GHRelease) {
        guard !item.isSelf,
              let index = tracked.firstIndex(where: { $0.id == item.id }) else { return }
        tracked[index].knownTag = release.tagName
        tracked[index].knownAssetName = release.ipaAssets.first?.name
        tracked[index].knownDigest = release.ipaAssets.first?.sha256Hex
        persistTracked()
        if tracked[index].hasUpdate && !tracked[index].isPaused {
            NotificationManager.requestAuthorizationIfNeeded()
            NotificationManager.notifyUpdate(item: tracked[index])
        }
    }

    /// 取消监控（与暂停/恢复并列）：从监控列表移除，
    /// 已下载文件与收藏记录不受影响；永不移除 Getipa 自身条目。
    func removeTracked(_ item: TrackedItem) {
        guard !item.isSelf else { return }
        tracked.removeAll { $0.id == item.id }
        persistTracked()
    }

    /// 暂停/恢复监控切换：暂停后项目留在列表里，不再检查更新、不发通知，
    /// 一键恢复。Getipa 自身为默认监控，不可暂停。
    func togglePause(_ item: TrackedItem) {
        guard !item.isSelf,
              let index = tracked.firstIndex(where: { $0.id == item.id }) else { return }
        tracked[index].isPaused.toggle()
        persistTracked()
    }

    // MARK: - 更新检查

    /// 检查全部被监控项目。打开 App 与后台刷新都会调用。
    /// 返回新发现更新的项目数（用于后台任务结果与通知去重）。
    @discardableResult
    func checkForUpdates(notify: Bool = true) async -> Int {
        guard !isCheckingUpdates else { return 0 }
        guard !tracked.isEmpty else {
            lastCheckMessage = "暂无被监控的项目，下载或收藏后会自动监控更新。"
            return 0
        }
        isCheckingUpdates = true
        defer { isCheckingUpdates = false }
        if notify { NotificationManager.requestAuthorizationIfNeeded() }

        let includePrerelease = AppSettings.shared.includePrerelease
        var newlyFound: [TrackedItem] = []
        var rateLimited = false

        for snapshot in tracked where !snapshot.isPaused {
            do {
                let release = try await api.latestRelease(
                    owner: snapshot.owner, repo: snapshot.repo,
                    includePrerelease: includePrerelease)
                guard let index = tracked.firstIndex(where: { $0.id == snapshot.id }) else { continue }
                tracked[index].lastCheckedAt = Date()
                if let release, let asset = release.ipaAssets.first {
                    let wasUpdate = tracked[index].hasUpdate
                    let previousLatest = tracked[index].latestTag
                    tracked[index].latestTag = release.tagName
                    tracked[index].latestAssetName = asset.name
                    tracked[index].latestAssetURL = asset.browserDownloadURL
                    tracked[index].latestAssetSize = asset.size
                    tracked[index].latestDigest = asset.sha256Hex
                    tracked[index].latestPublishedAt = release.publishedAt
                    if tracked[index].hasUpdate && (!wasUpdate || previousLatest != release.tagName) {
                        newlyFound.append(tracked[index])
                    }
                } else if release == nil {
                    // 无 Release：比对 tags
                    if let tag = try await api.latestTag(owner: snapshot.owner, repo: snapshot.repo) {
                        let wasUpdate = tracked[index].hasUpdate
                        tracked[index].latestTag = tag
                        tracked[index].latestAssetName = nil
                        tracked[index].latestAssetURL = nil
                        if tracked[index].hasUpdate && !wasUpdate {
                            newlyFound.append(tracked[index])
                        }
                    }
                }
            } catch let error as GitHubAPIError {
                if case .rateLimited = error {
                    rateLimited = true
                    lastCheckMessage = error.errorDescription
                    break
                }
                continue
            } catch {
                continue
            }
        }
        persistTracked()

        if notify {
            for item in newlyFound {
                NotificationManager.notifyUpdate(item: item)
            }
        }
        if !rateLimited {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.dateFormat = "HH:mm"
            let pausedNote = pausedCount > 0 ? "（\(pausedCount) 个已暂停）" : ""
            lastCheckMessage = "上次检查 \(formatter.string(from: Date()))，共监控 \(tracked.count) 个项目\(pausedNote)，\(updatesAvailable.count) 个有更新。"
        }
        return newlyFound.count
    }
}

// MARK: - 本地通知

enum NotificationManager {
    private static var didRequest = false

    static func requestAuthorizationIfNeeded() {
        guard !didRequest else { return }
        didRequest = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func notifyUpdate(item: TrackedItem) {
        let content = UNMutableNotificationContent()
        content.title = "Getipa 发现更新"
        content.body = "\(item.repoFullName) 有新版本 \(item.latestTag ?? "")（当前已知 \(item.knownTag)），打开 Getipa 可一键转入 LCSign。"
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "update-\(item.id)-\(item.latestTag ?? "")",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }
}
