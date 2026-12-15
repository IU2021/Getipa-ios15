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
    /// 自身条目不可暂停、不可取消监控（见 togglePause / cancelMonitoring 的守卫），
    /// 启动时强制恢复为监控中，兜底旧数据或异常状态。
    private func ensureSelfTracked() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.0"
        let currentTag = "v\(version)"
        if let index = tracked.firstIndex(where: { $0.isSelf }) {
            var changed = false
            if tracked[index].isPaused {
                tracked[index].isPaused = false
                changed = true
            }
            if !tracked[index].isMonitoring {
                tracked[index].isMonitoring = true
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
                lastCheckedAt: nil, isPaused: false, isMonitoring: true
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
        // 软件源下载的合成记录（owner 为 "source"/「软件源」，或 repoFullName /
        // 下载链接命中已有源条目）不走 GitHub upsert：源条目由
        // trackSourceDownloaded 维护，避免生成一条 GitHub 形态的重复条目
        // 或覆盖源条目的指纹/源字段。下载记录本身照常保留。
        guard !isSourceDownloadRecord(item) else { return }
        upsertTracked(owner: item.owner, repo: item.repo, repoFullName: item.repoFullName,
                      avatarURL: item.avatarURL, knownTag: item.tag,
                      assetName: item.assetName, digest: item.sha256, favorite: nil)
    }

    /// 下载记录是否属于软件源（合成标记或命中已有源条目）。
    func isSourceDownloadRecord(_ item: DownloadedItem) -> Bool {
        let owner = item.owner.lowercased()
        if owner == SourceTrackedID.owner || item.owner == "软件源" { return true }
        return tracked.contains { trackedItem in
            trackedItem.isSourceItem
                && (trackedItem.repoFullName == item.repoFullName
                    || trackedItem.sourceDownloadURL == item.downloadURL
                    || trackedItem.latestAssetURL == item.downloadURL)
        }
    }

    func deleteDownload(_ item: DownloadedItem) {
        let fileURL = Self.downloadsDirectory.appendingPathComponent(item.fileName)
        try? FileManager.default.removeItem(at: fileURL)
        downloads.removeAll { $0.id == item.id }
        persistDownloads()
    }

    /// 批量删除（已下载页编辑模式多选）。
    func deleteDownloads(_ items: [DownloadedItem]) {
        let ids = Set(items.map { $0.id })
        for item in downloads where ids.contains(item.id) {
            try? FileManager.default.removeItem(
                at: Self.downloadsDirectory.appendingPathComponent(item.fileName))
        }
        downloads.removeAll { ids.contains($0.id) }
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
            applyFavorite(at: index, !tracked[index].isFavorite)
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

    /// 收藏状态变更的统一规则（详情页 toggleFavorite 与收藏段 setFavorite 共用）：
    /// - 重新收藏：恢复监控（此前取消监控/暂停的，一并恢复实际检查）；
    /// - 取消收藏且未下载、非自身：条目再无保留理由，移除；
    /// - 取消收藏但已下载：保留为监控条目（恢复监控），仅取消收藏，
    ///   避免条目既不在更新段也不在收藏段、变成看不见的孤儿记录。
    /// 调用方负责 persistTracked()。
    private func applyFavorite(at index: Int, _ favorite: Bool) {
        tracked[index].isFavorite = favorite
        if favorite {
            restoreMonitoring(at: index)
        } else if !tracked[index].isSelf {
            if tracked[index].isSourceItem {
                // 源条目取消收藏一律保留为监控条目（放宽「已下载保留」判断）：
                // 合成下载记录的形态不完全可控，宁可保留监控也不误删收藏条目；
                // 用户仍可另行取消监控将其移除。
                restoreMonitoring(at: index)
            } else if downloads.contains(where: { $0.repoFullName.lowercased() == tracked[index].id }) {
                restoreMonitoring(at: index)
            } else {
                tracked.remove(at: index)
            }
        }
    }

    /// 恢复实际监控：监控中且未暂停。调用方负责 persistTracked()。
    private func restoreMonitoring(at index: Int) {
        tracked[index].isMonitoring = true
        tracked[index].isPaused = false
    }

    private func upsertTracked(owner: String, repo: String, repoFullName: String,
                               avatarURL: String?, knownTag: String,
                               assetName: String?, digest: String?, favorite: Bool?) {
        let key = "\(owner)/\(repo)".lowercased()
        if let index = tracked.firstIndex(where: { $0.id == key }) {
            tracked[index].repoFullName = repoFullName
            if let avatarURL { tracked[index].avatarURL = avatarURL }
            if let favorite { tracked[index].isFavorite = favorite }
            // 再次下载 / 转入 LCSign / 收藏入口命中已有条目：恢复监控
            // （此前取消监控或暂停的，重新纳入实际检查）。
            restoreMonitoring(at: index)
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

    // MARK: - 软件源收藏 / 监控

    /// 源条目在 tracked 中的下标：先按稳定 slug id，再按 sourceURL+appKey 兜底
    /// （源地址大小写差异等情况下仍能命中已有条目，不断链）。
    private func sourceTrackedIndex(source: SoftwareSource, app: SourceApp) -> Int? {
        let id = SourceTrackedID.itemID(sourceURL: source.url, appKey: app.key)
        if let index = tracked.firstIndex(where: { $0.id == id }) { return index }
        return tracked.firstIndex {
            $0.isSourceItem
                && $0.sourceURL?.lowercased() == source.url.lowercased()
                && $0.sourceAppKey == app.key
        }
    }

    func isFavoriteSourceApp(source: SoftwareSource, app: SourceApp) -> Bool {
        guard let index = sourceTrackedIndex(source: source, app: app) else { return false }
        return tracked[index].isFavorite
    }

    /// 收藏/取消收藏源应用，规则与 GitHub 收藏一致（applyFavorite）：
    /// 收藏恢复监控；取消收藏保留为监控条目（见 applyFavorite 源条目放宽）。
    /// 新建条目已知版本 = 当前最新版本/指纹，收藏当下不误报更新。
    func toggleFavoriteSourceApp(source: SoftwareSource, app: SourceApp) {
        if let index = sourceTrackedIndex(source: source, app: app) {
            let becomingFavorite = !tracked[index].isFavorite
            // 先同步源字段与最新信息（不推进 known，避免吞掉待提醒的更新），
            // 再走统一收藏规则。
            syncSourceFields(at: index, source: source, app: app)
            applyFavorite(at: index, becomingFavorite)
            persistTracked()
            if becomingFavorite {
                NotificationManager.requestAuthorizationIfNeeded()
            }
        } else {
            upsertSourceTracked(source: source, app: app,
                                version: app.latestVersion,
                                favorite: true, advanceKnown: true)
            NotificationManager.requestAuthorizationIfNeeded()
        }
    }

    /// 源应用一键转入 LCSign 后纳入监控（不改变收藏状态），
    /// 已知版本直接设为转入的该版本/指纹。
    func trackSourceImported(source: SoftwareSource, app: SourceApp, version: SourceVersion) {
        upsertSourceTracked(source: source, app: app, version: version,
                            favorite: nil, advanceKnown: true)
        NotificationManager.requestAuthorizationIfNeeded()
    }

    /// 源应用本地下载完成后纳入监控，已知版本推进到下载的该版本/指纹。
    func trackSourceDownloaded(source: SoftwareSource, app: SourceApp, version: SourceVersion) {
        upsertSourceTracked(source: source, app: app, version: version,
                            favorite: nil, advanceKnown: true)
    }

    /// 源条目统一 upsert：已有条目更新源字段/名称/图标并恢复监控；
    /// advanceKnown 时（下载/导入/新建收藏）known 直接设为 version 的版本与指纹，
    /// 否则 known 只前进不后退。latest* 始终同步为源内当前最新版本，
    /// 下载的是旧版时 hasUpdate 仍能正确显示有更新。
    private func upsertSourceTracked(source: SoftwareSource, app: SourceApp,
                                     version: SourceVersion?,
                                     favorite: Bool?, advanceKnown: Bool) {
        if let index = sourceTrackedIndex(source: source, app: app) {
            syncSourceFields(at: index, source: source, app: app)
            if let favorite { tracked[index].isFavorite = favorite }
            restoreMonitoring(at: index)
            if advanceKnown, let version {
                advanceKnownVersion(at: index, to: version)
            }
        } else {
            let latest = app.latestVersion
            tracked.append(TrackedItem(
                owner: SourceTrackedID.owner,
                repo: SourceTrackedID.repoSlug(sourceURL: source.url, appKey: app.key),
                repoFullName: app.name,
                avatarURL: app.iconURL ?? source.iconURL,
                isFavorite: favorite ?? false,
                knownTag: version?.version ?? "",
                knownAssetName: version.map { Self.fileName(of: $0.downloadURL) },
                knownDigest: version?.sha256,
                latestTag: latest.map { Self.sourceLatestTag(for: $0) },
                latestAssetName: latest.map { Self.fileName(of: $0.downloadURL) },
                latestAssetURL: latest?.downloadURL,
                latestAssetSize: latest?.size,
                latestDigest: latest?.sha256,
                latestPublishedAt: latest?.date,
                lastCheckedAt: nil,
                isPaused: false, isMonitoring: true,
                sourceKind: source.kind.rawValue,
                sourceURL: source.url,
                sourceAppKey: app.key,
                bundleIdentifier: app.bundleIdentifier,
                sourceDownloadURL: version?.downloadURL ?? latest?.downloadURL,
                knownFingerprint: version?.fingerprint,
                latestFingerprint: latest?.fingerprint
            ))
        }
        persistTracked()
    }

    /// 同步源字段/名称/图标与 latest*（不触碰 known 与收藏/监控状态）。
    private func syncSourceFields(at index: Int, source: SoftwareSource, app: SourceApp) {
        tracked[index].repoFullName = app.name
        if let icon = app.iconURL ?? source.iconURL { tracked[index].avatarURL = icon }
        tracked[index].sourceKind = source.kind.rawValue
        tracked[index].sourceURL = source.url
        tracked[index].sourceAppKey = app.key
        if let bundleIdentifier = app.bundleIdentifier {
            tracked[index].bundleIdentifier = bundleIdentifier
        }
        if let latest = app.latestVersion {
            tracked[index].latestTag = Self.sourceLatestTag(for: latest)
            tracked[index].latestAssetName = Self.fileName(of: latest.downloadURL)
            tracked[index].latestAssetURL = latest.downloadURL
            tracked[index].latestAssetSize = latest.size
            tracked[index].latestDigest = latest.sha256
            tracked[index].latestPublishedAt = latest.date
            tracked[index].latestFingerprint = latest.fingerprint
        }
    }

    /// known 直接推进到用户实际拿到的版本（下载/导入）。
    private func advanceKnownVersion(at index: Int, to version: SourceVersion) {
        tracked[index].knownTag = version.version
        tracked[index].knownAssetName = Self.fileName(of: version.downloadURL)
        tracked[index].knownDigest = version.sha256
        tracked[index].knownFingerprint = version.fingerprint
        tracked[index].sourceDownloadURL = version.downloadURL
    }

    /// 源最新版本的 latestTag 展示值：无版本号时用占位文案，靠指纹判定更新。
    static func sourceLatestTag(for version: SourceVersion) -> String {
        version.version.trimmingCharacters(in: .whitespaces).isEmpty
            ? TrackedItem.sourceFileUpdatedTag
            : version.version
    }

    static func fileName(of urlString: String) -> String {
        let path = URL(string: urlString)?.path ?? urlString
        let last = (path as NSString).lastPathComponent
        let decoded = last.removingPercentEncoding ?? last
        return decoded.isEmpty ? "app.ipa" : decoded
    }

    /// 收藏段取消/恢复收藏，规则见 applyFavorite，
    /// 与详情页 toggleFavorite 一致。
    func setFavorite(_ item: TrackedItem, _ favorite: Bool) {
        guard let index = tracked.firstIndex(where: { $0.id == item.id }) else { return }
        applyFavorite(at: index, favorite)
        persistTracked()
    }

    /// 收藏段条目（含已取消监控、仅保留收藏的）。
    var favorites: [TrackedItem] { tracked.filter { $0.isFavorite } }
    /// 更新段条目：监控中的项目（含已暂停的，暂停仍留在更新段）。
    /// 已取消监控的收藏不出现在这里。
    var monitoredItems: [TrackedItem] { tracked.filter { $0.isMonitoring } }
    /// 有更新且实际监控中的项目（暂停/未监控的不进「有更新」区、不计角标）。
    var updatesAvailable: [TrackedItem] { tracked.filter { $0.hasUpdate && $0.isActivelyMonitored } }
    var pausedCount: Int { tracked.filter { $0.isMonitoring && $0.isPaused }.count }

    /// 用户已把新版转入 LCSign（或手动忽略）后，把已知版本推进到最新。
    func markUpdateHandled(_ item: TrackedItem) {
        guard let index = tracked.firstIndex(where: { $0.id == item.id }) else { return }
        if tracked[index].isSourceItem {
            // 源条目同时推进指纹；latestTag 为「文件已更新」占位时 knownTag
            // 置空串，之后纯靠指纹判定，不把占位文案当版本号存。
            if let latestFingerprint = tracked[index].latestFingerprint {
                tracked[index].knownFingerprint = latestFingerprint
            }
            if let latestTag = tracked[index].latestTag {
                tracked[index].knownTag = latestTag == TrackedItem.sourceFileUpdatedTag
                    ? "" : latestTag
            }
            tracked[index].knownAssetName = tracked[index].latestAssetName
            tracked[index].knownDigest = tracked[index].latestDigest
            if let latestAssetURL = tracked[index].latestAssetURL {
                tracked[index].sourceDownloadURL = latestAssetURL
            }
            persistTracked()
            return
        }
        guard let latestTag = tracked[index].latestTag else { return }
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
        // 手动确认已装版本仅 GitHub 条目（源条目靠版本/指纹自动判定）。
        guard !item.isSelf, !item.isSourceItem,
              let index = tracked.firstIndex(where: { $0.id == item.id }) else { return }
        tracked[index].knownTag = release.tagName
        tracked[index].knownAssetName = release.ipaAssets.first?.name
        tracked[index].knownDigest = release.ipaAssets.first?.sha256Hex
        persistTracked()
        // 未监控（仅收藏）/已暂停的条目可手动确认版本，但不发通知。
        if tracked[index].hasUpdate && tracked[index].isActivelyMonitored {
            NotificationManager.requestAuthorizationIfNeeded()
            NotificationManager.notifyUpdate(item: tracked[index])
        }
    }

    /// 取消监控（与暂停/恢复并列），收藏与监控解耦：
    /// - 已收藏：保留条目，仅置为未监控——收藏段灰显「未监控」，
    ///   更新段不再出现、不检查、不通知、不计角标，可一键恢复；
    ///   同时清掉暂停标记与过期的最新版本信息，避免恢复前误显「有更新」。
    /// - 未收藏：直接移除条目（已下载文件不受影响）。
    /// Getipa 自身为默认监控，不可取消。
    func cancelMonitoring(_ item: TrackedItem) {
        guard !item.isSelf,
              let index = tracked.firstIndex(where: { $0.id == item.id }) else { return }
        if tracked[index].isFavorite {
            tracked[index].isMonitoring = false
            tracked[index].isPaused = false
            tracked[index].latestTag = nil
            tracked[index].latestAssetName = nil
            tracked[index].latestAssetURL = nil
            tracked[index].latestAssetSize = nil
            tracked[index].latestDigest = nil
            tracked[index].latestPublishedAt = nil
            tracked[index].latestFingerprint = nil
        } else {
            tracked.remove(at: index)
        }
        persistTracked()
    }

    /// 一键恢复监控（收藏段未监控条目）：恢复后由界面触发一次检查。
    /// Getipa 自身恒为监控中，无需恢复。
    func resumeMonitoring(_ item: TrackedItem) {
        guard !item.isSelf,
              let index = tracked.firstIndex(where: { $0.id == item.id }) else { return }
        restoreMonitoring(at: index)
        persistTracked()
    }

    /// 暂停/恢复监控切换：暂停后项目留在更新段里，不再检查更新、不发通知，
    /// 一键恢复。Getipa 自身为默认监控，不可暂停；
    /// 已取消监控（仅收藏）的条目没有暂停一说，同样不处理。
    func togglePause(_ item: TrackedItem) {
        guard !item.isSelf,
              let index = tracked.firstIndex(where: { $0.id == item.id }),
              tracked[index].isMonitoring else { return }
        tracked[index].isPaused.toggle()
        persistTracked()
    }

    // MARK: - 更新检查

    /// 检查全部被监控项目。打开 App 与后台刷新都会调用。
    /// 返回新发现更新的项目数（用于后台任务结果与通知去重）。
    @discardableResult
    func checkForUpdates(notify: Bool = true) async -> Int {
        guard !isCheckingUpdates else { return 0 }
        guard !monitoredItems.isEmpty else {
            lastCheckMessage = tracked.isEmpty
                ? "暂无被监控的项目，下载或收藏后会自动监控更新。"
                : "暂无被监控的项目（收藏均已取消监控，可在「收藏」段恢复监控）。"
            return 0
        }
        isCheckingUpdates = true
        defer { isCheckingUpdates = false }
        if notify { NotificationManager.requestAuthorizationIfNeeded() }

        let includePrerelease = AppSettings.shared.includePrerelease
        var newlyFound: [TrackedItem] = []
        var rateLimited = false

        // 先查软件源条目、再查 GitHub 条目：GitHub 限额 break 不影响
        // 已处理完的源条目结果与通知。只检查实际监控中的项目：
        // 已暂停与已取消监控（仅收藏）的跳过。
        newlyFound.append(contentsOf: await checkSourceUpdates())

        for snapshot in tracked where snapshot.isActivelyMonitored && !snapshot.isSourceItem {
            do {
                let release = try await api.latestRelease(
                    owner: snapshot.owner, repo: snapshot.repo,
                    includePrerelease: includePrerelease)
                // 检查期间被取消监控/暂停的，不再写入结果、不通知。
                guard let index = tracked.firstIndex(where: { $0.id == snapshot.id }),
                      tracked[index].isActivelyMonitored else { continue }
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
                    if let tag = try await api.latestTag(owner: snapshot.owner, repo: snapshot.repo),
                       let index = tracked.firstIndex(where: { $0.id == snapshot.id }),
                       tracked[index].isActivelyMonitored {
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
            lastCheckMessage = "上次检查 \(formatter.string(from: Date()))，共监控 \(monitoredItems.count) 个项目\(pausedNote)，\(updatesAvailable.count) 个有更新。"
        }
        return newlyFound.count
    }

    /// 软件源条目更新检查：不走 GitHub API。
    /// 同一源多条目只刷新一次；源已删除/停用则跳过并保留条目；
    /// 刷新失败时 SourceStore 保留缓存，这里读缓存比对（不误报）。
    private func checkSourceUpdates() async -> [TrackedItem] {
        var newlyFound: [TrackedItem] = []
        let sourceSnapshots = tracked.filter { $0.isActivelyMonitored && $0.isSourceItem }
        guard !sourceSnapshots.isEmpty else { return newlyFound }

        // 按源地址去重刷新（停用/已删除的源不刷新）。
        var refreshedSourceIDs = Set<String>()
        for snapshot in sourceSnapshots {
            guard let sourceURL = snapshot.sourceURL,
                  let source = SourceStore.shared.source(url: sourceURL),
                  source.isEnabled,
                  !refreshedSourceIDs.contains(source.id) else { continue }
            refreshedSourceIDs.insert(source.id)
            await SourceStore.shared.refresh(source)
        }

        for snapshot in sourceSnapshots {
            guard let sourceURL = snapshot.sourceURL,
                  let appKey = snapshot.sourceAppKey,
                  let source = SourceStore.shared.source(url: sourceURL),
                  source.isEnabled,
                  let app = SourceStore.shared.app(sourceURL: sourceURL, key: appKey),
                  let latest = app.latestVersion,
                  let index = tracked.firstIndex(where: { $0.id == snapshot.id }),
                  tracked[index].isActivelyMonitored else { continue }
            let wasUpdate = tracked[index].hasUpdate
            let previousLatestTag = tracked[index].latestTag
            let previousFingerprint = tracked[index].latestFingerprint
            syncSourceFields(at: index, source: source, app: app)
            tracked[index].lastCheckedAt = Date()
            if tracked[index].hasUpdate
                && (!wasUpdate
                    || previousLatestTag != tracked[index].latestTag
                    || previousFingerprint != tracked[index].latestFingerprint) {
                newlyFound.append(tracked[index])
            }
        }
        return newlyFound
    }
}


// MARK: - 本地通知

enum NotificationManager {
    private static var didRequest = false

    /// 只在权限未决定时请求一次；已拒绝/已授权都不再打扰，静默降级。
    static func requestAuthorizationIfNeeded() {
        guard !didRequest else { return }
        didRequest = true
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        }
    }

    /// 下载完成本地通知（开关在调用方判断；权限未授权时系统自动不展示）。
    static func notifyDownloadCompleted(assetName: String, checksumOK: Bool?) {
        let content = UNMutableNotificationContent()
        content.title = "下载完成"
        content.body = checksumOK == false
            ? "\(assetName) 已下载，但 SHA256 与 GitHub 记录不符，请谨慎使用。"
            : "\(assetName) 已下载，可在「已下载」里分享或转入签名工具。"
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "download-\(assetName)-\(Date().timeIntervalSince1970)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    static func notifyUpdate(item: TrackedItem) {
        let content = UNMutableNotificationContent()
        content.title = "Getipa 发现更新"
        content.body = "\(item.repoFullName) 有新版本 \(item.latestTag ?? "")（当前已知 \(item.knownTag.isEmpty ? "版本未知" : item.knownTag)），打开 Getipa 可一键转入 LCSign。"
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "update-\(item.id)-\(item.latestTag ?? "")",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }
}

// MARK: - App 自更新弹窗

/// 打开 App 时检查 Getipa 自身新版并弹窗提醒（每次启动最多查一次）。
/// 复用 LibraryStore 的 self 监控检查结果，不额外打 API；
/// 「立即更新」复用 DownloadManager 下载最新 IPA，下完打开系统分享页，
/// 用户自选签名工具（不绑定 LCSign）。失败/无网静默，不弹错误。
@MainActor
final class SelfUpdateManager: ObservableObject {
    static let shared = SelfUpdateManager()

    /// 待弹窗的新版本 tag（nil = 不弹）。
    @Published var promptTag: String?
    /// 正在准备/下载新版（驱动进度 sheet）。
    @Published var isDownloading = false
    @Published var downloadingAssetURL: String?
    @Published var downloadingTag: String?
    /// 下载完成后待打开的分享页（进度 sheet 关闭后由界面消费）。
    @Published var pendingShareItem: ShareItem?
    @Published var errorMessage: String?

    private var didCheckThisLaunch = false

    private enum Keys {
        static let skippedTag = "selfUpdateSkippedTag"
        static let snoozedTag = "selfUpdateSnoozedTag"
        static let snoozedDay = "selfUpdateSnoozedDay"
    }

    var currentTag: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.0"
        return "v\(version)"
    }

    /// 启动检查：先跑一遍全部监控检查（含自身，预发布跟随设置），
    /// 再按稍后/跳过策略决定是否弹窗。检查失败时 latestTag 不更新，静默不弹。
    func checkOnLaunch() async {
        guard !didCheckThisLaunch else { return }
        didCheckThisLaunch = true
        if !LibraryStore.shared.monitoredItems.isEmpty {
            await LibraryStore.shared.checkForUpdates()
        }
        guard let selfItem = LibraryStore.shared.tracked.first(where: { $0.isSelf }) else { return }
        let defaults = UserDefaults.standard
        if SelfUpdatePromptPolicy.shouldPrompt(
            latestTag: selfItem.latestTag,
            currentTag: currentTag,
            skippedTag: defaults.string(forKey: Keys.skippedTag),
            snoozedTag: defaults.string(forKey: Keys.snoozedTag),
            snoozedDay: defaults.string(forKey: Keys.snoozedDay),
            today: SelfUpdatePromptPolicy.dayString(for: Date())) {
            promptTag = selfItem.latestTag
        }
    }

    /// 稍后：今天不再弹，明天恢复提醒。
    func snooze() {
        guard let promptTag else { return }
        let defaults = UserDefaults.standard
        defaults.set(promptTag, forKey: Keys.snoozedTag)
        defaults.set(SelfUpdatePromptPolicy.dayString(for: Date()), forKey: Keys.snoozedDay)
        self.promptTag = nil
    }

    /// 跳过此版本：该 tag 永不再弹，下个版本再提醒。
    func skip() {
        guard let promptTag else { return }
        UserDefaults.standard.set(promptTag, forKey: Keys.skippedTag)
        self.promptTag = nil
    }

    /// 立即更新：下载最新版 IPA（走镜像/代理设置），下完打开分享页。
    /// 该版本已下载过且文件还在时直接分享已有文件，不重复下载。
    func startUpdate() {
        guard let tag = promptTag else { return }
        promptTag = nil
        downloadingTag = tag
        if let existing = LibraryStore.shared.downloads.first(where: {
            $0.repoFullName.lowercased() == TrackedItem.selfID && $0.tag == tag
        }), FileManager.default.fileExists(
            atPath: LibraryStore.shared.fileURL(for: existing).path) {
            pendingShareItem = ShareItem(url: LibraryStore.shared.fileURL(for: existing))
            return
        }
        isDownloading = true
        Task { [weak self] in
            // 等弹窗关闭动画结束再呈现进度 sheet，避免呈现冲突。
            try? await Task.sleep(nanoseconds: 350_000_000)
            await self?.prepareAndDownload(tag: tag)
        }
    }

    private func prepareAndDownload(tag: String) async {
        do {
            let repo = try await GitHubAPI.shared.repository(owner: "sngxpro3", repo: "Getipa")
            guard let item = try await GitHubAPI.shared.verifiedStoreItem(
                repo: repo, includePrerelease: AppSettings.shared.includePrerelease),
                  let asset = item.primaryAsset else {
                isDownloading = false
                errorMessage = "最新版没有可下载的 IPA 资产，请稍后再试或到「更新」页查看。"
                return
            }
            downloadingAssetURL = asset.browserDownloadURL
            DownloadManager.shared.startDownload(item: item, asset: asset) { [weak self] record in
                guard let self else { return }
                self.isDownloading = false
                self.downloadingAssetURL = nil
                self.pendingShareItem = ShareItem(
                    url: LibraryStore.shared.fileURL(for: record))
            } onFailed: { [weak self] message in
                guard let self else { return }
                self.isDownloading = false
                self.downloadingAssetURL = nil
                if message != "下载已取消。" {
                    self.errorMessage = "新版下载失败：\(message)可到「更新」页重试。"
                }
            }
        } catch {
            isDownloading = false
            errorMessage = "获取新版信息失败：\((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }
    }

    func cancelDownload() {
        if let downloadingAssetURL {
            DownloadManager.shared.cancelDownload(url: downloadingAssetURL)
        }
        isDownloading = false
        downloadingAssetURL = nil
    }
}
