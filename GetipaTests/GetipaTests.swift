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
}
