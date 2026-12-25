import XCTest
@testable import Getipa

final class GetipaTests: XCTestCase {

    // MARK: - 资产筛选

    func testIPAAssetFilter() {
        XCTAssertTrue(AssetFilter.isIPAAsset(name: "App.ipa"))
        XCTAssertTrue(AssetFilter.isIPAAsset(name: "App-unsigned.IPA"))
        XCTAssertTrue(AssetFilter.isIPAAsset(name: "tweak.tipa"))
        XCTAssertFalse(AssetFilter.isIPAAsset(name: "App.apk"))
        XCTAssertFalse(AssetFilter.isIPAAsset(name: "App.ipa.zip"))
        XCTAssertFalse(AssetFilter.isIPAAsset(name: "checksums.txt"))
        XCTAssertFalse(AssetFilter.isIPAAsset(name: "ipa"))
    }

    // MARK: - digest 解析

    func testDigestParser() {
        let hex = String(repeating: "a", count: 64)
        XCTAssertEqual(DigestParser.sha256Hex(from: "sha256:\(hex)"), hex)
        XCTAssertEqual(DigestParser.sha256Hex(from: "SHA256:\(hex.uppercased())"), hex)
        XCTAssertEqual(DigestParser.sha256Hex(from: hex), hex)
        XCTAssertNil(DigestParser.sha256Hex(from: "sha256:abc"))
        XCTAssertNil(DigestParser.sha256Hex(from: nil))
        XCTAssertNil(DigestParser.sha256Hex(from: "md5:\(hex)"))
    }

    // MARK: - LCSign URL 构造

    func testLCSignImportURL() {
        let hex = String(repeating: "b", count: 64)
        let url = LCSignURLBuilder.importURL(
            downloadURL: "https://github.com/owner/repo/releases/download/v1.0.0/My App.ipa",
            fileName: "My App.ipa",
            sha256Hex: hex
        )
        XCTAssertNotNil(url)
        let string = url!.absoluteString
        XCTAssertTrue(string.hasPrefix("loadcontroller://import?url="))
        XCTAssertTrue(string.contains("https%3A%2F%2Fgithub.com%2Fowner%2Frepo"))
        XCTAssertTrue(string.contains("My%20App.ipa"))
        XCTAssertTrue(string.contains("&name=My%20App.ipa"))
        XCTAssertTrue(string.contains("&sha256=\(hex)"))
    }

    func testLCSignImportURLRejectsNonHTTP() {
        XCTAssertNil(LCSignURLBuilder.importURL(
            downloadURL: "file:///tmp/App.ipa", fileName: "App.ipa", sha256Hex: nil))
        XCTAssertNil(LCSignURLBuilder.importURL(
            downloadURL: "ftp://example.com/App.ipa", fileName: "App.ipa", sha256Hex: nil))
    }

    func testLCSignImportURLWithoutDigest() {
        let url = LCSignURLBuilder.importURL(
            downloadURL: "https://example.com/App.ipa", fileName: "App.ipa", sha256Hex: "bad")
        XCTAssertNotNil(url)
        XCTAssertFalse(url!.absoluteString.contains("sha256="))
    }

    // MARK: - tag 比较

    func testTagCompare() {
        XCTAssertTrue(TagCompare.isUpdate(latest: "v1.2.0", known: "v1.1.9"))
        XCTAssertTrue(TagCompare.isUpdate(latest: "v2.0", known: "v1.9.9"))
        XCTAssertTrue(TagCompare.isUpdate(latest: "1.0.1", known: "1.0.0"))
        XCTAssertFalse(TagCompare.isUpdate(latest: "v1.0.0", known: "v1.0.0"))
        XCTAssertFalse(TagCompare.isUpdate(latest: "v1.0.0", known: "v1.0.1"))
        XCTAssertFalse(TagCompare.isUpdate(latest: "v1.9.0", known: "v2.0.0"))
        // 数字段全等但字符串不同（beta -> 正式）视为更新
        XCTAssertTrue(TagCompare.isUpdate(latest: "v1.0.0", known: "v1.0.0-beta"))
        // 无法解析的 tag：不同即提醒
        XCTAssertTrue(TagCompare.isUpdate(latest: "release-2026", known: "release-2025"))
        XCTAssertFalse(TagCompare.isUpdate(latest: "nightly", known: "nightly"))
    }

    // MARK: - 仓库引用解析

    func testRepoRefParser() {
        XCTAssertEqual(RepoRefParser.parse("sngxpro3/t9-dialer")?.fullName, "sngxpro3/t9-dialer")
        XCTAssertEqual(RepoRefParser.parse("https://github.com/sngxpro3/t9-dialer")?.fullName, "sngxpro3/t9-dialer")
        XCTAssertEqual(RepoRefParser.parse("https://github.com/sngxpro3/t9-dialer/releases/tag/v1.2.0")?.fullName, "sngxpro3/t9-dialer")
        XCTAssertEqual(RepoRefParser.parse("git@github.com:sngxpro3/t9-dialer.git")?.fullName, "sngxpro3/t9-dialer")
        XCTAssertNil(RepoRefParser.parse("just-a-word"))
        XCTAssertNil(RepoRefParser.parse(""))
        XCTAssertNil(RepoRefParser.parse("https://github.com/onlyowner"))
    }

    // MARK: - recommendations 解析

    func testRecommendationsParserObjectFormat() throws {
        let json = """
        {"version":1,"items":[
          {"owner":"b","repo":"two","note":"第二","category":"工具","order":2},
          {"owner":"a","repo":"one","note":"第一","order":1}
        ]}
        """
        let items = try RecommendationsParser.parse(data: Data(json.utf8))
        XCTAssertEqual(items.map { $0.fullName }, ["a/one", "b/two"])
        XCTAssertEqual(items.first?.note, "第一")
    }

    func testRecommendationsParserArrayFormat() throws {
        let json = """
        [{"owner":"sngxpro3","repo":"t9-dialer","note":"推荐语","category":"工具","order":1}]
        """
        let items = try RecommendationsParser.parse(data: Data(json.utf8))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.fullName, "sngxpro3/t9-dialer")
    }

    // MARK: - 镜像拼接

    func testMirrorApplier() {
        let url = "https://github.com/o/r/releases/download/v1/App.ipa"
        XCTAssertEqual(MirrorApplier.apply(prefix: "https://m.example.com/", enabled: false, to: url), url)
        XCTAssertEqual(MirrorApplier.apply(prefix: "", enabled: true, to: url), url)
        XCTAssertEqual(MirrorApplier.apply(prefix: "https://m.example.com/", enabled: true, to: url),
                       "https://m.example.com/" + url)
        // 已套过镜像不重复套
        let mirrored = "https://m.example.com/" + url
        XCTAssertEqual(MirrorApplier.apply(prefix: "https://m.example.com/", enabled: true, to: mirrored), mirrored)
    }

    // MARK: - 热门粗分类推断

    func testHotCategoryClassifier() {
        // topics 强信号
        XCTAssertEqual(HotCategoryClassifier.classify(
            topics: ["emulator", "ios"], language: "Swift",
            name: "RetroArch", description: nil), .game)
        XCTAssertEqual(HotCategoryClassifier.classify(
            topics: ["video-player"], language: nil,
            name: "KSPlayer", description: "A video player"), .media)
        // 名称/描述中文关键词
        XCTAssertEqual(HotCategoryClassifier.classify(
            topics: nil, language: nil,
            name: "T9Dialer", description: "T9 拼音拨号器"), .tool)
        XCTAssertEqual(HotCategoryClassifier.classify(
            topics: nil, language: nil,
            name: "CatLoc", description: "虚拟定位工具"), .other) // 系统/工具打平归其他
        XCTAssertEqual(HotCategoryClassifier.classify(
            topics: ["jailbreak", "tweak"], language: nil,
            name: "SomeTweak", description: nil), .system)
        // 推断不出归其他；英文词元匹配避免子串误判
        XCTAssertEqual(HotCategoryClassifier.classify(
            topics: nil, language: "Swift",
            name: "BusinessApp", description: "A business client"), .other)
        XCTAssertEqual(HotCategoryClassifier.classify(
            topics: nil, language: "GDScript",
            name: "MyProject", description: nil), .game)
    }

    // MARK: - 自更新弹窗策略

    func testSelfUpdatePromptPolicy() {
        let today = "2026-12-15"
        // 有新版且未稍后/跳过：弹
        XCTAssertTrue(SelfUpdatePromptPolicy.shouldPrompt(
            latestTag: "v1.0.8", currentTag: "v1.0.7",
            skippedTag: nil, snoozedTag: nil, snoozedDay: nil, today: today))
        // 无新版：不弹
        XCTAssertFalse(SelfUpdatePromptPolicy.shouldPrompt(
            latestTag: "v1.0.7", currentTag: "v1.0.7",
            skippedTag: nil, snoozedTag: nil, snoozedDay: nil, today: today))
        XCTAssertFalse(SelfUpdatePromptPolicy.shouldPrompt(
            latestTag: nil, currentTag: "v1.0.7",
            skippedTag: nil, snoozedTag: nil, snoozedDay: nil, today: today))
        // 跳过此版本：不弹；下个版本恢复
        XCTAssertFalse(SelfUpdatePromptPolicy.shouldPrompt(
            latestTag: "v1.0.8", currentTag: "v1.0.7",
            skippedTag: "v1.0.8", snoozedTag: nil, snoozedDay: nil, today: today))
        XCTAssertTrue(SelfUpdatePromptPolicy.shouldPrompt(
            latestTag: "v1.0.9", currentTag: "v1.0.7",
            skippedTag: "v1.0.8", snoozedTag: nil, snoozedDay: nil, today: today))
        // 稍后：当天不弹，明天弹
        XCTAssertFalse(SelfUpdatePromptPolicy.shouldPrompt(
            latestTag: "v1.0.8", currentTag: "v1.0.7",
            skippedTag: nil, snoozedTag: "v1.0.8", snoozedDay: today, today: today))
        XCTAssertTrue(SelfUpdatePromptPolicy.shouldPrompt(
            latestTag: "v1.0.8", currentTag: "v1.0.7",
            skippedTag: nil, snoozedTag: "v1.0.8", snoozedDay: "2026-12-14", today: today))
    }

    // MARK: - 相对日期与源内排序（v1.3.0）

    func testRelativeDate() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNil(Format.relativeDate(nil, now: now))
        XCTAssertEqual(Format.relativeDate(now, now: now), "今天")
        XCTAssertEqual(Format.relativeDate(now.addingTimeInterval(-86_400), now: now), "昨天")
        XCTAssertEqual(Format.relativeDate(now.addingTimeInterval(-5 * 86_400), now: now), "5 天前")
        XCTAssertEqual(Format.relativeDate(now.addingTimeInterval(-60 * 86_400), now: now),
                       Format.date(now.addingTimeInterval(-60 * 86_400)))
    }

    func testSourceAppSort() {
        func app(_ name: String, daysAgo: Double?, size: Int64?) -> SourceApp {
            SourceApp(key: name, name: name, versions: [SourceVersion(
                version: "1.0",
                date: daysAgo.map { Date(timeIntervalSince1970: 1_800_000_000 - $0 * 86_400) },
                downloadURL: "https://example.com/\(name).ipa", size: size)])
        }
        let apps = [app("Beta", daysAgo: 10, size: 300),
                    app("alpha", daysAgo: 1, size: 100),
                    app("Gamma", daysAgo: nil, size: 200)]
        XCTAssertEqual(SourceAppSort.updated.sorted(apps).map(\.name),
                       ["alpha", "Beta", "Gamma"])
        XCTAssertEqual(SourceAppSort.name.sorted(apps).map(\.name),
                       ["alpha", "Beta", "Gamma"])
        XCTAssertEqual(SourceAppSort.size.sorted(apps).map(\.name),
                       ["Beta", "Gamma", "alpha"])
    }

    // MARK: - 推送源卡样式与头像字段（v1.3.5）

    func testFeaturedCardStyleRotation() {
        XCTAssertEqual(FeaturedCardStyle.all.count, 6)
        XCTAssertEqual(FeaturedCardStyle.resolve(styleField: nil, index: 0).name, "blackGold")
        XCTAssertEqual(FeaturedCardStyle.resolve(styleField: nil, index: 1).name, "starPurple")
        XCTAssertEqual(FeaturedCardStyle.resolve(styleField: nil, index: 6).name, "blackGold")
        XCTAssertEqual(FeaturedCardStyle.resolve(styleField: "lava", index: 0).name, "lava")
        XCTAssertEqual(FeaturedCardStyle.resolve(styleField: "极光蓝", index: 0).name, "aurora")
        XCTAssertEqual(FeaturedCardStyle.resolve(styleField: "unknown", index: 2).name, "emerald")
    }

    // MARK: - 自定义源自动刷新节流

    func testSourceAutoRefreshStaleness() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // 从未刷新且从未尝试 → 过期，进页自动拉。
        XCTAssertTrue(SourceStore.isStaleForAutoRefresh(
            lastRefreshedAt: nil, lastAttemptAt: nil, now: now))
        // 15 分钟内刚刷过 → 不重复拉。
        XCTAssertFalse(SourceStore.isStaleForAutoRefresh(
            lastRefreshedAt: now.addingTimeInterval(-14 * 60),
            lastAttemptAt: nil, now: now))
        // 恰好满 15 分钟 → 过期。
        XCTAssertTrue(SourceStore.isStaleForAutoRefresh(
            lastRefreshedAt: now.addingTimeInterval(-15 * 60),
            lastAttemptAt: nil, now: now))
        // 上次失败尝试在间隔内（成功时间更旧）→ 靠尝试时间节流，不连环重试坏源。
        XCTAssertFalse(SourceStore.isStaleForAutoRefresh(
            lastRefreshedAt: now.addingTimeInterval(-3600),
            lastAttemptAt: now.addingTimeInterval(-60), now: now))
        // 失败尝试也已过期 → 允许再试。
        XCTAssertTrue(SourceStore.isStaleForAutoRefresh(
            lastRefreshedAt: nil,
            lastAttemptAt: now.addingTimeInterval(-16 * 60), now: now))
        // 时钟偏差（刷新时间在未来）→ 不触发。
        XCTAssertFalse(SourceStore.isStaleForAutoRefresh(
            lastRefreshedAt: now.addingTimeInterval(3600),
            lastAttemptAt: nil, now: now))
    }

    func testFeaturedSourceIconAndStyleDecode() throws {
        let json = """
        {"name":"Laincat 工具箱","url":"https://example.com/apps.json",
         "iconURL":"https://github.com/laincat.png?size=512","style":"emerald"}
        """
        let decoded = try JSONDecoder().decode(
            FeaturedSource.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.iconURL, "https://github.com/laincat.png?size=512")
        XCTAssertEqual(decoded.style, "emerald")
        // 旧数据缺字段不拖垮解码
        let legacy = try JSONDecoder().decode(
            FeaturedSource.self,
            from: Data(#"{"name":"旧源","url":"https://example.com/a.json"}"#.utf8))
        XCTAssertNil(legacy.iconURL)
        XCTAssertNil(legacy.style)
    }

    // MARK: - 分享批次（v1.5.4）

    func testShareExtractLinksDedupeAndPunctuation() {
        let text = "看 https://github.com/owner/repo/releases，好 https://github.com/owner/repo/releases 还有 altstore://source?url=https://example.com/apps.json。"
        let result = ShareTextTools.extractLinks(from: text)
        XCTAssertEqual(result.links.count, 2)
        XCTAssertTrue(result.links[0].contains("github.com/owner/repo"))
        XCTAssertTrue(result.links[1].hasPrefix("altstore://"))
        XCTAssertEqual(result.truncated, 0)
    }

    func testShareSanitizedFileNamePreventsTraversal() {
        XCTAssertEqual(ShareTextTools.sanitizedFileName("../../etc/passwd.ipa"),
                       "passwd.ipa")
        XCTAssertEqual(ShareTextTools.sanitizedFileName("a/b\\c.ipa"), "c.ipa")
    }

    func testShareBatchInlineRoundTrip() {
        let manifest = ShareBatchManifest(items: [
            ShareRawItem(kind: .url, value: "https://github.com/owner/repo"),
            ShareRawItem(kind: .text, value: "关键词"),
        ])
        let url = manifest.inlineRouteURL()
        XCTAssertNotNil(url)
        let data = URLComponents(url: url!, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "data" }?.value
        let decoded = data.flatMap { ShareBatchManifest.decodeInline($0) }
        XCTAssertEqual(decoded?.items.count, 2)
        XCTAssertEqual(decoded?.id, manifest.id)
    }

    func testDownloadedItemOldDataDecodeAndExternalID() throws {
        // 旧版 downloads.json 无 originKind 字段，必须兼容解码。
        let oldJSON = """
        [{"owner":"o","repo":"r","repoFullName":"o/r","tag":"v1",
          "assetName":"a.ipa","fileName":"a.ipa","size":1,"sha256":null,
          "checksumOK":null,"downloadURL":"https://example.com/a.ipa",
          "downloadedAt":"2026-12-19T00:00:00Z","avatarURL":null}]
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let items = try decoder.decode([DownloadedItem].self,
                                       from: Data(oldJSON.utf8))
        XCTAssertNil(items.first?.originKind)
        XCTAssertEqual(items.first?.id, "o/r/v1/a.ipa")

        let sha = String(repeating: "a", count: 64)
        let external = DownloadedItem(
            owner: "external", repo: "import", repoFullName: "外部导入",
            tag: "", assetName: "a.ipa", fileName: "a.ipa", size: 1,
            sha256: sha, checksumOK: nil, downloadURL: "",
            downloadedAt: Date(), avatarURL: nil,
            originKind: DownloadedItem.externalImportOrigin)
        XCTAssertTrue(external.isExternalImport)
        XCTAssertEqual(external.id, "external/aaaaaaaaaaaaaaaa")
    }

    func testShareClassifierMainRules() {
        if case .openRepo(let owner, let repo) =
            ShareClassifierMain.classify(
                urlString: "https://github.com/owner/repo/releases").action {
            XCTAssertEqual(owner, "owner")
            XCTAssertEqual(repo, "repo")
        } else { XCTFail("Release 页应进详情") }
        if case .download = ShareClassifierMain.classify(
            urlString: "https://example.com/app.tipa").action {
        } else { XCTFail("TIPA 直链应转下载") }
        if case .addSource = ShareClassifierMain.classify(
            urlString: "https://example.com/apps.json").action {
        } else { XCTFail("JSON 应预览加源") }
    }

    func testShareGroupRenamedWithLegacyDualScan() {
        XCTAssertEqual(ShareGroup.identifier, "group.8e0bc870a21520b9.1")
        XCTAssertEqual(ShareGroup.legacyIdentifier, "group.com.sngx.getipa")
        XCTAssertTrue(ShareGroup.identifiers.contains(ShareGroup.identifier))
        XCTAssertTrue(ShareGroup.identifiers.contains(ShareGroup.legacyIdentifier))
    }

    func testPasteboardIndexRoundTripAndLegacyDecode() {
        let manifest = ShareBatchManifest(items: [
            ShareRawItem(kind: .file, value: "a.ipa", pasteboardIndex: 0)])
        let decoded = ShareBatchManifest.decode(
            ShareBatchManifest.encode(manifest)!)
        XCTAssertEqual(decoded?.items.first?.pasteboardIndex, 0)
        // 旧清单无 pasteboardIndex 字段仍可解码（历史兼容）。
        let legacy = #"{"createdAt":"2026-12-20T00:00:00Z","id":"\#(manifest.id)","isComplete":true,"items":[{"id":"x","kind":"url","value":"https://example.com"}],"truncatedCount":0}"#
        XCTAssertNotNil(ShareBatchManifest.decode(Data(legacy.utf8)))
    }

    @MainActor
    func testShareResultDestinationsFromActualResults() {
        let manifest = ShareBatchManifest(items: [
            ShareRawItem(kind: .url, value: "https://github.com/o/r")])
        let model = ShareBatchViewModel(
            presentation: ShareBatchPresentation(
                id: manifest.id, manifest: manifest, directory: nil))
        XCTAssertTrue(model.resultDestinations.isEmpty)
        XCTAssertEqual(model.failureCount, 0)
    }

    // MARK: - 备份 v3 / 全覆盖导入 / AltStore 源导出（v1.5.8）

    private func tracked(owner: String = "owner", repo: String,
                         knownTag: String = "v1.0.0",
                         latestTag: String? = nil,
                         latestAssetURL: String? = nil,
                         latestAssetIsStale: Bool = false,
                         isPaused: Bool = false,
                         isMonitoring: Bool = true,
                         sourceURL: String? = nil,
                         sourceAppKey: String? = nil,
                         bundleIdentifier: String? = nil,
                         sourceDownloadURL: String? = nil) -> TrackedItem {
        TrackedItem(owner: owner, repo: repo,
                    repoFullName: "\(owner)/\(repo)", avatarURL: nil,
                    isFavorite: true, knownTag: knownTag,
                    latestTag: latestTag, latestAssetURL: latestAssetURL,
                    latestAssetIsStale: latestAssetIsStale,
                    isPaused: isPaused, isMonitoring: isMonitoring,
                    sourceURL: sourceURL, sourceAppKey: sourceAppKey,
                    bundleIdentifier: bundleIdentifier,
                    sourceDownloadURL: sourceDownloadURL)
    }

    private func storeItem(fullName: String) -> StoreItem {
        let parts = fullName.split(separator: "/").map(String.init)
        return StoreItem(
            repo: GHRepository(
                id: 1, name: parts[1], fullName: fullName,
                owner: GHOwner(login: parts[0], avatarURL: nil),
                description: nil, stargazersCount: 0, language: nil,
                htmlURL: "https://github.com/\(fullName)",
                updatedAt: nil, topics: nil),
            release: GHRelease(
                id: 1, tagName: "v1", name: nil, body: nil, draft: false,
                prerelease: false, publishedAt: nil,
                htmlURL: "https://github.com/\(fullName)/releases",
                assets: []))
    }

    @MainActor
    func testBackupV3RoundTripAndParse() throws {
        var settings = GetipaBackup.Settings()
        settings.mirrorPrefix = "https://m.example.com/"
        settings.displayMirrorEnabled = false
        settings.notifyUpdateEnabled = false
        settings.notifyShortcutCardEnabled = true
        settings.notifyNoUpdateEnabled = false
        settings.appLanguage = "en"
        let backup = GetipaBackup(
            version: GetipaBackup.currentVersion,
            exportedAt: Date(timeIntervalSince1970: 1_800_000_000),
            appVersion: "1.5.8",
            trackedItems: [tracked(
                repo: "app", latestAssetURL: "https://example.com/app.ipa")],
            softwareSources: [],
            blockedRepos: ["a/b": "a/b"],
            searchHistory: [],
            settings: settings)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(backup)
        XCTAssertFalse(String(data: data, encoding: .utf8)!
            .lowercased().contains("token"))
        let parsed = try BackupManager.parse(data: data)
        XCTAssertEqual(parsed.version, 3)
        XCTAssertEqual(parsed.trackedItems.count, 1)
        XCTAssertEqual(parsed.settings.displayMirrorEnabled, false)
        XCTAssertEqual(parsed.settings.notifyUpdateEnabled, false)
        XCTAssertEqual(parsed.settings.notifyShortcutCardEnabled, true)
        XCTAssertEqual(parsed.settings.notifyNoUpdateEnabled, false)
        XCTAssertEqual(parsed.settings.appLanguage, "en")
    }

    @MainActor
    func testBackupParseRejectsInvalidAndFutureVersion() throws {
        XCTAssertThrowsError(
            try BackupManager.parse(data: Data("not json".utf8)))
        XCTAssertThrowsError(
            try BackupManager.parse(data: Data(#"{"version":99}"#.utf8)))
        // v1 备份兼容；误塞的 token 字段一律忽略，永不导入。
        let v1 = #"{"version":1,"token":"secret","trackedItems":[],"blockedRepos":{},"searchHistory":[],"settings":{"mirrorEnabled":true}}"#
        let parsed = try BackupManager.parse(data: Data(v1.utf8))
        XCTAssertEqual(parsed.settings.mirrorEnabled, true)
        XCTAssertNil(parsed.settings.appLanguage)
        XCTAssertTrue(parsed.softwareSources.isEmpty)
    }

    func testBackupTrackedMergeAndOverwrite() {
        let localSelf = tracked(owner: "sngxpro3", repo: "Getipa",
                                knownTag: "v1.5.8")
        let localOnly = tracked(repo: "local-only")
        let localShared = tracked(repo: "shared", knownTag: "v1.0.0")
        let importedShared = tracked(repo: "shared", knownTag: "v2.0.0")
        let importedSelf = tracked(owner: "sngxpro3", repo: "Getipa",
                                   knownTag: "v1.0.0",
                                   isPaused: true, isMonitoring: false)

        let merged = BackupManager.mergedTrackedItems(
            local: [localSelf, localOnly, localShared],
            imported: [importedShared, importedSelf],
            legacyBetaMigration: false)
        XCTAssertEqual(Set(merged.items.map(\.id)),
                       ["sngxpro3/getipa", "owner/local-only", "owner/shared"])
        XCTAssertEqual(merged.items.first { $0.id == "owner/shared" }?.knownTag,
                       "v2.0.0")
        // 本地自身条目不被旧备份覆盖。
        XCTAssertEqual(merged.items.first { $0.isSelf }?.knownTag, "v1.5.8")

        let overwritten = BackupManager.overwrittenTrackedItems(
            local: [localSelf, localOnly, localShared],
            imported: [importedShared],
            legacyBetaMigration: false)
        // 本地独有被清掉，自身条目保留。
        XCTAssertEqual(Set(overwritten.items.map(\.id)),
                       ["owner/shared", "sngxpro3/getipa"])
        let keptSelf = overwritten.items.first { $0.isSelf }
        XCTAssertEqual(keptSelf?.knownTag, "v1.5.8")
        XCTAssertEqual(keptSelf?.isPaused, false)
        XCTAssertEqual(keptSelf?.isMonitoring, true)

        // 本地无自身条目时用备份的，并强制恢复监控。
        let overwrittenNoLocalSelf = BackupManager.overwrittenTrackedItems(
            local: [localOnly], imported: [importedSelf],
            legacyBetaMigration: false)
        XCTAssertEqual(overwrittenNoLocalSelf.items.count, 1)
        XCTAssertEqual(overwrittenNoLocalSelf.items.first?.isPaused, false)
        XCTAssertEqual(overwrittenNoLocalSelf.items.first?.isMonitoring, true)

        // 旧备份通道迁移：GitHub 条目迁 beta，软件源条目不动。
        let legacy = BackupManager.mergedTrackedItems(
            local: [],
            imported: [tracked(repo: "a"),
                       tracked(owner: "source", repo: "x",
                               sourceURL: "https://example.com/s.json",
                               sourceAppKey: "k")],
            legacyBetaMigration: true)
        XCTAssertEqual(legacy.items[0].channel, .beta)
        XCTAssertEqual(legacy.items[1].channel, .stable)
    }

    func testBackupHistoryAndBlockedMergeOverwrite() {
        let a = storeItem(fullName: "o/a")
        let b = storeItem(fullName: "o/b")
        let c = storeItem(fullName: "o/c")
        let merged = BackupManager.mergedSearchHistory(
            local: [b, c], imported: [a, b])
        XCTAssertEqual(merged.items.map(\.id), ["o/a", "o/b", "o/c"])
        XCTAssertEqual(merged.importedCount, 2)
        let overwritten = BackupManager.overwrittenSearchHistory(
            imported: [a, a, b])
        XCTAssertEqual(overwritten.items.map(\.id), ["o/a", "o/b"])

        XCTAssertEqual(
            BackupManager.mergedBlockedRepos(
                local: ["x": "x/old", "y": "y/y"],
                imported: ["x": "x/new", "": "bad"]),
            ["x": "x/new", "y": "y/y"])
        XCTAssertEqual(
            BackupManager.overwrittenBlockedRepos(
                imported: ["x": "x/new", "": "bad", "z": ""]),
            ["x": "x/new"])
        XCTAssertEqual(BackupManager.validatedAppLanguage("zh-Hant"), "zh-Hant")
        XCTAssertNil(BackupManager.validatedAppLanguage("ja"))
        XCTAssertNil(BackupManager.validatedAppLanguage(nil))
    }

    func testAltSourceExportGitHubDerivedAndSkips() {
        let good = tracked(owner: "Owner", repo: "My_App",
                           latestTag: "v2.1.0",
                           latestAssetURL: "https://example.com/MyApp.ipa")
        let stale = tracked(repo: "stale", latestTag: "v1",
                            latestAssetURL: "https://example.com/s.ipa",
                            latestAssetIsStale: true)
        let paused = tracked(repo: "paused",
                             latestAssetURL: "https://example.com/p.ipa",
                             isPaused: true)
        let noLink = tracked(repo: "nolink")
        let duplicate = tracked(
            owner: "owner", repo: "my_app",
            latestAssetURL: "https://example.com/dup.ipa")
        let built = AltSourceExporter.makeExport(
            tracked: [good, stale, paused, noLink, duplicate])
        XCTAssertEqual(built.file.apps.count, 1)
        // 过期、无直链、Bundle ID 重复计跳过；暂停的不导出也不计数。
        XCTAssertEqual(built.skippedCount, 3)
        XCTAssertEqual(built.derivedBundleIDCount, 1)
        let app = built.file.apps[0]
        XCTAssertEqual(app.bundleIdentifier, "com.getipa.owner.my-app")
        XCTAssertEqual(app.version, "2.1.0")
        XCTAssertEqual(app.downloadURL, "https://example.com/MyApp.ipa")
        XCTAssertEqual(app.versions.first?.downloadURL, app.downloadURL)
        XCTAssertEqual(built.file.identifier, "com.getipa.monitored")
        XCTAssertEqual(built.file.featuredApps, [app.bundleIdentifier])
    }

    func testAltSourceExportSourceAppRealBundleID() throws {
        let sourceURL = "https://example.com/apps.json"
        let sourceApp = SourceApp(
            key: "com.example.real", name: "Real App",
            bundleIdentifier: "com.example.real",
            developerName: "Example Dev", subtitle: "Sub",
            descriptionText: "Desc",
            iconURL: "https://example.com/icon.png",
            category: "utilities", tintColor: "#112233",
            screenshotURLs: ["https://example.com/shot.png"],
            versions: [SourceVersion(
                version: "3.0",
                date: Date(timeIntervalSince1970: 1_800_000_000),
                notes: "Notes",
                downloadURL: "https://example.com/real.ipa",
                size: 12_345,
                sha256: String(repeating: "a", count: 64))])
        let item = tracked(owner: "source", repo: "abc123", knownTag: "2.0",
                           sourceURL: sourceURL,
                           sourceAppKey: "com.example.real",
                           bundleIdentifier: "com.example.real",
                           sourceDownloadURL: "https://example.com/old.ipa")
        let built = AltSourceExporter.makeExport(
            tracked: [item],
            sourceAppsByKey: [sourceURL + "|com.example.real": sourceApp],
            sourceNamesByURL: [sourceURL: "Example Source"])
        XCTAssertEqual(built.file.apps.count, 1)
        XCTAssertEqual(built.skippedCount, 0)
        XCTAssertEqual(built.derivedBundleIDCount, 0)
        let app = built.file.apps[0]
        XCTAssertEqual(app.bundleIdentifier, "com.example.real")
        XCTAssertEqual(app.name, "Real App")
        XCTAssertEqual(app.developerName, "Example Dev")
        XCTAssertEqual(app.version, "3.0")
        XCTAssertEqual(app.downloadURL, "https://example.com/real.ipa")
        XCTAssertEqual(app.size, 12_345)
        XCTAssertEqual(app.tintColor, "#112233")
        XCTAssertEqual(app.screenshots, ["https://example.com/shot.png"])
        XCTAssertEqual(app.versions.first?.sha256,
                       String(repeating: "a", count: 64))
        XCTAssertNotNil(app.versionDate)

        // 生成 JSON 结构含 AltStore 标准键，可被自有解析口径读回。
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(built.file)
        let object = try JSONSerialization.jsonObject(with: data)
            as? [String: Any]
        XCTAssertEqual(object?["identifier"] as? String,
                       "com.getipa.monitored")
        let apps = object?["apps"] as? [[String: Any]]
        XCTAssertEqual(apps?.first?["bundleIdentifier"] as? String,
                       "com.example.real")
        let versions = apps?.first?["versions"] as? [[String: Any]]
        XCTAssertEqual(versions?.first?["downloadURL"] as? String,
                       "https://example.com/real.ipa")
    }

    func testDerivedBundleIdentifierSanitizes() {
        XCTAssertEqual(
            AltSourceExporter.derivedBundleIdentifier(
                owner: "3uFPSync", repo: "My.App_2"),
            "com.getipa.a3ufpsync.my-app-2")
        XCTAssertEqual(
            AltSourceExporter.derivedBundleIdentifier(owner: "", repo: ""),
            "com.getipa.app.app")
    }

    // MARK: 在线订阅源（v1.5.9）

    func testOnlineSourceFingerprintStableAndSensitive() {
        let a = OnlineSourceManager.fingerprint(of: Data("{\"a\":1}".utf8))
        let b = OnlineSourceManager.fingerprint(of: Data("{\"a\":1}".utf8))
        let c = OnlineSourceManager.fingerprint(of: Data("{\"a\":2}".utf8))
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
        XCTAssertEqual(a.count, 64)
    }

    func testOnlineSourceGistRawURL() {
        XCTAssertEqual(
            OnlineSourceManager.gistRawURL(owner: "sngxpro3", gistID: "abc123"),
            "https://gist.githubusercontent.com/sngxpro3/abc123/raw/getipa-source.json")
    }

    func testOnlineSourceAnonymousIDParsing() {
        XCTAssertEqual(
            OnlineSourceManager.anonymousID(
                locationHeader: "https://superjsonblob.com/api/jsonBlob/xyz789",
                body: Data()),
            "xyz789")
        XCTAssertEqual(
            OnlineSourceManager.anonymousID(
                locationHeader: nil,
                body: Data("{\"id\":\"id42\"}".utf8)),
            "id42")
        XCTAssertEqual(
            OnlineSourceManager.anonymousID(
                locationHeader: nil,
                body: Data("{\"_id\":123}".utf8)),
            "123")
        XCTAssertNil(OnlineSourceManager.anonymousID(
            locationHeader: "https://superjsonblob.com/api/jsonBlob",
            body: Data("{}".utf8)))
        XCTAssertEqual(
            OnlineSourceManager.anonymousURL(id: "xyz789"),
            "https://superjsonblob.com/api/jsonBlob/xyz789")
    }

    func testOnlineSourceScopesContainGist() {
        XCTAssertTrue(OnlineSourceManager.scopesContainGist("repo, gist"))
        XCTAssertTrue(OnlineSourceManager.scopesContainGist("gist"))
        XCTAssertFalse(OnlineSourceManager.scopesContainGist("repo, read:user"))
        XCTAssertFalse(OnlineSourceManager.scopesContainGist(nil))
        XCTAssertFalse(OnlineSourceManager.scopesContainGist(""))
    }

    func testOnlineSourceStateCodableRoundTrip() throws {
        let state = OnlineSourceState(
            hosting: .gist,
            urlString: "https://gist.githubusercontent.com/o/1/raw/getipa-source.json",
            remoteID: "1", owner: "o", fingerprint: "abc",
            lastSyncAt: Date(timeIntervalSince1970: 1_800_000_000),
            lastError: nil)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(
            OnlineSourceState.self, from: encoder.encode(state))
        XCTAssertEqual(decoded.hosting, .gist)
        XCTAssertEqual(decoded.urlString, state.urlString)
        XCTAssertEqual(decoded.fingerprint, "abc")
        XCTAssertEqual(decoded.lastSyncAt, state.lastSyncAt)
    }
}
