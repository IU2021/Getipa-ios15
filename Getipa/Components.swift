import SwiftUI
import Compression
import UIKit

/// 宽屏判定（v1.3.4 iPhone Duo / iPad 适配）：宽高双 regular 才算宽屏
/// （Duo 内屏 / iPad）；普通 iPhone 竖屏（compact 宽）与 iPhone 横屏
/// （regular 宽 / compact 高）都不触发，界面与此前完全一致。
enum AdaptiveLayout {
    static func isWide(horizontal: UserInterfaceSizeClass?,
                       vertical: UserInterfaceSizeClass?) -> Bool {
        horizontal == .regular && vertical == .regular
    }
}

extension Array {
    /// 两两分组，供宽屏双列排布（奇数个时最后一组只有一个）。
    func pairs() -> [[Element]] {
        stride(from: 0, to: count, by: 2).map {
            Array(self[$0..<Swift.min($0 + 2, count)])
        }
    }
}

/// 彩色卡片配色：按仓库名稳定取色。
enum CardPalette {
    static let gradients: [[Color]] = [
        [.indigo, .purple],
        [.blue, .cyan],
        [.orange, .pink],
        [.green, .teal],
        [.red, .orange],
        [.purple, .pink],
        [.teal, .blue],
        [.brown, .orange],
    ]

    static func gradient(for key: String) -> LinearGradient {
        var hash = 0
        for scalar in key.unicodeScalars {
            hash = (hash &* 31) &+ Int(scalar.value)
        }
        let colors = gradients[abs(hash) % gradients.count]
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

enum LanguageColor {
    static func color(for language: String?) -> Color {
        switch language?.lowercased() {
        case "swift": return .orange
        case "objective-c", "objective-c++": return .blue
        case "kotlin": return .purple
        case "java": return .brown
        case "c": return .gray
        case "c++": return .pink
        case "python": return .yellow
        case "javascript": return .yellow
        case "typescript": return .blue
        case "go": return .cyan
        case "rust": return .orange
        case "dart": return .teal
        default: return .secondary
        }
    }
}

struct Badge: View {
    let text: String
    var color: Color = .accentColor

    var body: some View {
        // 徽章内部文本保持中文标识（快照/配色靠它），只在显示层翻译。
        Text(L10n.t(text))
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

struct RepoAvatar: View {
    let urlString: String?
    let fallbackKey: String
    var size: CGFloat = 52

    @State private var loadedImage: UIImage?

    var body: some View {
        Group {
            if let loadedImage {
                Image(uiImage: loadedImage).resizable().scaledToFill()
            } else {
                fallback
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        .task(id: urlString) {
            // 展示加速（v1.3.5）：GitHub 图标镜像优先、失败回退直连；
            // 非 GitHub 图标原样加载。全部失败保持渐变兜底。
            loadedImage = nil
            guard let urlString, !urlString.isEmpty else { return }
            for candidate in DisplayMirror.candidates(for: urlString) {
                guard let url = URL(string: candidate) else { continue }
                var request = URLRequest(url: url)
                request.timeoutInterval = 12
                if let (data, response) = try? await URLSession.shared.data(for: request),
                   let http = response as? HTTPURLResponse, http.statusCode == 200,
                   let image = UIImage(data: data) {
                    loadedImage = image
                    return
                }
            }
        }
    }

    private var fallback: some View {
        ZStack {
            CardPalette.gradient(for: fallbackKey)
            Image(systemName: "app.fill")
                .foregroundStyle(.white)
                .font(.system(size: size * 0.42))
        }
    }
}

/// 商店彩色卡片。
struct StoreCard: View {
    let item: StoreItem

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                RepoAvatar(urlString: item.repo.owner.avatarURL, fallbackKey: item.repo.fullName)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.repo.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text(item.repo.fullName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 10) {
                        Label(Format.stars(item.repo.stargazersCount), systemImage: "star.fill")
                            .foregroundStyle(.orange)
                        if let language = item.repo.language {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(LanguageColor.color(for: language))
                                    .frame(width: 8, height: 8)
                                Text(language)
                            }
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if item.isRecommended {
                    Image(systemName: "seal.fill")
                        .foregroundStyle(.orange)
                        .accessibilityLabel(Text(L10n.t("少年歌行pro推荐")))
                }
            }

            if let description = item.repo.description, !description.isEmpty {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if let note = item.recommendationNote {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "quote.opening")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("少年歌行pro推荐"))
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.orange)
                        Text(note)
                            .font(.subheadline)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            HStack(spacing: 6) {
                Badge(text: item.release.tagName, color: .indigo)
                if let asset = item.primaryAsset {
                    Badge(text: Format.fileSize(asset.size), color: .teal)
                }
                if item.ipaAssets.count > 1 {
                    Badge(text: L10n.f("%@ 个 IPA", String(describing: item.ipaAssets.count)), color: .purple)
                }
                if item.release.prerelease {
                    Badge(text: L10n.t("预发布"), color: .orange)
                }
                if let category = item.recommendationCategory {
                    Badge(text: category, color: .pink)
                } else {
                    // 热门/搜索卡片显示推断粗分类（其他不显示，避免误导）。
                    let inferred = HotCategoryClassifier.classify(item: item)
                    if inferred != .other {
                        Badge(text: inferred.rawValue, color: .blue)
                    }
                }
                Spacer()
                if let updated = Format.relativeDate(item.release.publishedAt) {
                    Text(L10n.f("%@更新", String(describing: updated)))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
                .shadow(color: .black.opacity(0.06), radius: 8, y: 3)
        )
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(CardPalette.gradient(for: item.repo.fullName))
                .frame(width: 5)
                .padding(.vertical, 14)
                .padding(.leading, 0)
        }
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}

/// 商店链路说明横幅（放在第一个卡片上方）。
struct TrackBanner: View {
    let icon: String
    let title: String
    let message: String
    let colors: [Color]

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
    }
}

/// 按 owner/repo 加载项目详情的中转视图：
/// 已下载/更新页只有仓库标识，先拉取仓库并验证 IPA，再进入 DetailView。
struct ProjectDetailLoaderView: View {
    let owner: String
    let repo: String
    let fullName: String

    @State private var item: StoreItem?
    @State private var errorMessage: String?
    @State private var isLoading = false

    var body: some View {
        Group {
            if let item {
                DetailView(item: item)
            } else if let errorMessage {
                VStack(spacing: 14) {
                    EmptyStateView(
                        icon: "exclamationmark.triangle",
                        title: L10n.t("无法打开项目详情"),
                        message: errorMessage
                    )
                    Button(L10n.t("重试")) {
                        Task { await load() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
                .navigationTitle(repo)
                .navigationBarTitleDisplayMode(.inline)
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(L10n.f("正在加载 %@…", String(describing: fullName)))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
                .navigationTitle(repo)
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task {
            if item == nil, !isLoading {
                await load()
            }
        }
    }

    @MainActor
    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let repository = try await GitHubAPI.shared.repository(owner: owner, repo: repo)
            if let loaded = try await GitHubAPI.shared.verifiedStoreItem(
                repo: repository,
                includePrerelease: AppSettings.shared.includePrerelease) {
                item = loaded
            } else {
                errorMessage = L10n.f("%@ 的最新 Release 没有 IPA 资产，已按规则过滤，无法打开版本下载详情。", String(describing: fullName))
            }
        } catch is CancellationError {
            // 页面已离开，静默。
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
        }
    }
}

// MARK: - IPA 内部信息解析（v1.0.9）

/// 从已下载 IPA 内部解析出的真实应用信息。任一字段都可能缺失；
/// 图标取不到（图标只在 Assets.car 里、条目加密、PNG 损坏等）时
/// iconData 为 nil，界面回退到原有 RepoAvatar 默认显示。
struct IPAInfo: Equatable {
    var displayName: String?
    var bundleID: String?
    var version: String?
    var minimumOSVersion: String?
    var iconData: Data?

    /// 副标题细节串，如 "com.example.app · v1.2.3 · iOS 16.0+"；全缺失时 nil。
    var detailText: String? {
        var parts: [String] = []
        if let bundleID, !bundleID.isEmpty { parts.append(bundleID) }
        if let version, !version.isEmpty { parts.append("v\(version)") }
        if let minimumOSVersion, !minimumOSVersion.isEmpty {
            parts.append("iOS \(minimumOSVersion)+")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// 自写 ZIP 读取 + Info.plist / 图标提取，无第三方库。
/// 只读文件尾 EOCD 与中央目录定位条目，再按 local header 偏移
/// 用 FileHandle seek 读单个条目的数据片段，大 IPA 不整包读入内存。
/// 所有偏移/长度都做边界校验；任何一步失败返回 nil，绝不崩溃，
/// 调用方静默回退到原有显示。支持 stored(0) 与 deflate(8)，
/// 含 ZIP64 EOCD 与中央目录 ZIP64 extra（>4GB 的 IPA）。
/// 本类型无共享状态，可在后台线程调用。
enum IPAInfoParser {
    /// Info.plist 解压后上限（正常只有几 KB，留足余量防异常条目撑爆内存）。
    private static let maxPlistBytes = 8 * 1024 * 1024
    /// 图标 PNG 解压后上限（1024 图标通常 <2MB）。
    private static let maxIconBytes = 8 * 1024 * 1024

    static func parse(fileURL: URL) -> IPAInfo? {
        guard let reader = ZipEntryReader(fileURL: fileURL),
              let entries = reader.entries() else {
            return nil
        }
        // 主 App 的 Info.plist 恰好三段：Payload/<App>.app/Info.plist。
        // Watch/扩展的 Info.plist 段数更多，自然被排除。
        let plistEntry = entries
            .filter { entry in
                let parts = entry.name.split(separator: "/", omittingEmptySubsequences: false)
                return parts.count == 3
                    && parts[0] == "Payload"
                    && parts[1].hasSuffix(".app")
                    && parts[2] == "Info.plist"
            }
            .sorted { $0.name.count < $1.name.count }
            .first
        guard let plistEntry,
              let plistData = reader.data(for: plistEntry,
                                          maxUncompressedBytes: maxPlistBytes),
              let plist = (try? PropertyListSerialization.propertyList(
                  from: plistData, options: [], format: nil)) as? [String: Any] else {
            return nil
        }

        let appDir = String(plistEntry.name.dropLast("Info.plist".count))
        var info = IPAInfo()
        info.displayName = nonEmptyString(plist["CFBundleDisplayName"])
            ?? nonEmptyString(plist["CFBundleName"])
        info.bundleID = nonEmptyString(plist["CFBundleIdentifier"])
        info.version = stringValue(plist["CFBundleShortVersionString"])
            ?? stringValue(plist["CFBundleVersion"])
        info.minimumOSVersion = stringValue(plist["MinimumOSVersion"])
            ?? stringValue(plist["LSMinimumSystemVersion"])
        info.iconData = iconData(plist: plist, appDir: appDir,
                                 entries: entries, reader: reader)

        // 全部字段都拿不到时视为解析失败，界面保持原样。
        if info.displayName == nil, info.bundleID == nil, info.version == nil,
           info.minimumOSVersion == nil, info.iconData == nil {
            return nil
        }
        return info
    }

    // MARK: 图标定位

    /// 按 Info.plist 声明（CFBundleIcons / CFBundleIconFiles / CFBundleIconFile，
    /// 含 ~iphone / ~ipad 变体键）展开 @1x/@2x/@3x 与 ~iphone/~ipad 文件名变体，
    /// 在 .app 根目录条目中匹配，取像素尺寸最大的一张。
    /// 声明匹配不到时兜底扫描 .app 根目录的 AppIcon*.png
    /// （Xcode 常在 Assets.car 之外仍生成散装图标）；
    /// 仍取不到（图标只在 Assets.car 内或条目加密）返回 nil 回退默认图标。
    private static func iconData(plist: [String: Any], appDir: String,
                                 entries: [ZipEntryReader.Entry],
                                 reader: ZipEntryReader) -> Data? {
        // .app 根目录直属条目按小写全名索引，匹配不分大小写。
        var rootEntries: [String: ZipEntryReader.Entry] = [:]
        for entry in entries where entry.name.hasPrefix(appDir) {
            let rest = entry.name.dropFirst(appDir.count)
            if !rest.isEmpty, !rest.contains("/") {
                rootEntries[entry.name.lowercased()] = entry
            }
        }
        guard !rootEntries.isEmpty else { return nil }

        var candidates: [ZipEntryReader.Entry] = []
        var seen = Set<String>()
        for base in declaredIconBaseNames(plist: plist) {
            for variant in iconFileNameVariants(base: base) {
                let key = (appDir + variant).lowercased()
                if let entry = rootEntries[key], seen.insert(key).inserted {
                    candidates.append(entry)
                }
            }
        }
        if candidates.isEmpty {
            candidates = rootEntries.values.filter { entry in
                let name = (entry.name as NSString).lastPathComponent.lowercased()
                return name.hasPrefix("appicon") && name.hasSuffix(".png")
            }
        }
        // 像素尺寸大者优先；同尺寸取文件大者，再优先非 ~ipad 变体。
        let ranked = candidates.sorted { lhs, rhs in
            let l = iconRank(lhs), r = iconRank(rhs)
            if l.pixels != r.pixels { return l.pixels > r.pixels }
            if lhs.uncompressedSize != rhs.uncompressedSize {
                return lhs.uncompressedSize > rhs.uncompressedSize
            }
            return l.isPad == false && r.isPad == true
        }
        for entry in ranked {
            if let data = reader.data(for: entry, maxUncompressedBytes: maxIconBytes),
               isPNG(data) {
                return data
            }
        }
        return nil
    }

    private static func declaredIconBaseNames(plist: [String: Any]) -> [String] {
        var names: [String] = []
        func addFiles(_ value: Any?) {
            if let files = value as? [String] {
                names.append(contentsOf: files)
            } else if let file = value as? String {
                names.append(file)
            }
        }
        for iconsKey in ["CFBundleIcons", "CFBundleIcons~iphone", "CFBundleIcons~ipad"] {
            if let icons = plist[iconsKey] as? [String: Any],
               let primary = icons["CFBundlePrimaryIcon"] as? [String: Any] {
                addFiles(primary["CFBundleIconFiles"])
            }
        }
        addFiles(plist["CFBundleIconFiles"])
        addFiles(plist["CFBundleIconFile"])
        // 去重并去掉可能的路径前缀/扩展名，只留基名。
        var seen = Set<String>()
        return names.compactMap { raw in
            var base = (raw as NSString).lastPathComponent
            if base.lowercased().hasSuffix(".png") { base = String(base.dropLast(4)) }
            guard !base.isEmpty, seen.insert(base.lowercased()).inserted else { return nil }
            return base
        }
    }

    private static func iconFileNameVariants(base: String) -> [String] {
        // 基名本身可能已带 @2x / ~iphone 后缀；先剥掉再统一展开，
        // 避免拼出 AppIcon60x60@2x@3x.png 这类不存在的名字（拼了也只是匹配不到）。
        var stem = base
        for suffix in ["~iphone", "~ipad"] where stem.lowercased().hasSuffix(suffix) {
            stem = String(stem.dropLast(suffix.count))
        }
        for suffix in ["@1x", "@2x", "@3x"] where stem.lowercased().hasSuffix(suffix) {
            stem = String(stem.dropLast(suffix.count))
        }
        var variants: [String] = []
        for scale in ["", "@1x", "@2x", "@3x"] {
            for device in ["", "~iphone", "~ipad"] {
                variants.append("\(stem)\(scale)\(device).png")
            }
        }
        variants.append("\(base).png")
        return variants
    }

    /// 从文件名估像素边长：AppIcon60x60@2x -> 120，AppIcon76x76@2x~ipad -> 152。
    private static func iconRank(_ entry: ZipEntryReader.Entry)
        -> (pixels: Int, isPad: Bool) {
        let name = (entry.name as NSString).lastPathComponent.lowercased()
        let scale = name.contains("@3x") ? 3 : (name.contains("@2x") ? 2 : 1)
        var firstNumber: Int?
        var current = ""
        for ch in name {
            if ch.isNumber {
                current.append(ch)
            } else if !current.isEmpty {
                firstNumber = Int(current)
                break
            }
        }
        if firstNumber == nil, !current.isEmpty { firstNumber = Int(current) }
        return ((firstNumber ?? 0) * scale, name.contains("~ipad"))
    }

    private static func isPNG(_ data: Data) -> Bool {
        // 标准 PNG 与 Apple CgBI 优化 PNG 都以此签名开头，UIImage 均可解。
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        return data.count >= signature.count
            && Array(data.prefix(signature.count)) == signature
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let text = nonEmptyString(value) { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }
}

/// 最小 ZIP 条目读取器：EOCD（含 ZIP64）-> 中央目录 -> 按偏移读条目数据。
/// 全程 FileHandle seek 读片段；任一偏移/长度越界即返回 nil。
final class ZipEntryReader {
    struct Entry {
        let name: String
        let method: UInt16
        let flags: UInt16
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
    }

    private let handle: FileHandle
    private let fileSize: UInt64

    /// 中央目录读取上限：防损坏文件声明天文数字把内存撑爆。
    private static let maxCentralDirectoryBytes: UInt64 = 128 * 1024 * 1024
    private static let maxEntryCount: UInt64 = 500_000

    init?(fileURL: URL) {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        let end = (try? handle.seekToEnd()) ?? 0
        guard end > 0 else {
            try? handle.close()
            return nil
        }
        self.handle = handle
        self.fileSize = end
    }

    deinit { try? handle.close() }

    // MARK: 中央目录

    func entries() -> [Entry]? {
        guard let directory = centralDirectoryLocation(),
              directory.size <= Self.maxCentralDirectoryBytes,
              directory.count <= Self.maxEntryCount,
              let data = read(offset: directory.offset, length: Int(directory.size))
        else { return nil }

        var result: [Entry] = []
        result.reserveCapacity(Int(min(directory.count, 4096)))
        var pos = 0
        while pos < data.count {
            // 中央目录固定头 46 字节，签名 PK\x01\x02。
            guard data.count - pos >= 46,
                  u32(data, pos) == 0x0201_4B50,
                  let flags = u16(data, pos + 8),
                  let method = u16(data, pos + 10),
                  let compressed32 = u32(data, pos + 20),
                  let uncompressed32 = u32(data, pos + 24),
                  let nameLength = u16(data, pos + 28),
                  let extraLength = u16(data, pos + 30),
                  let commentLength = u16(data, pos + 32),
                  let localOffset32 = u32(data, pos + 42)
            else { return nil }
            let recordLength = 46 + Int(nameLength) + Int(extraLength) + Int(commentLength)
            guard recordLength <= data.count - pos else { return nil }
            let nameData = data.subdata(in: (pos + 46)..<(pos + 46 + Int(nameLength)))
            let extraData = data.subdata(
                in: (pos + 46 + Int(nameLength))..<(pos + 46 + Int(nameLength) + Int(extraLength)))

            var compressed = UInt64(compressed32)
            var uncompressed = UInt64(uncompressed32)
            var localOffset = UInt64(localOffset32)
            // ZIP64 extra（ID 0x0001）：仅当对应 32 位字段为 0xFFFFFFFF
            // 时依次出现 8 字节的 uncompressed / compressed / localOffset。
            if compressed32 == 0xFFFF_FFFF || uncompressed32 == 0xFFFF_FFFF
                || localOffset32 == 0xFFFF_FFFF {
                guard let zip64 = zip64ExtraValues(extraData) else { return nil }
                var index = 0
                if uncompressed32 == 0xFFFF_FFFF {
                    guard index < zip64.count else { return nil }
                    uncompressed = zip64[index]; index += 1
                }
                if compressed32 == 0xFFFF_FFFF {
                    guard index < zip64.count else { return nil }
                    compressed = zip64[index]; index += 1
                }
                if localOffset32 == 0xFFFF_FFFF {
                    guard index < zip64.count else { return nil }
                    localOffset = zip64[index]
                }
            }

            result.append(Entry(
                name: String(decoding: nameData, as: UTF8.self),
                method: method, flags: flags,
                compressedSize: compressed, uncompressedSize: uncompressed,
                localHeaderOffset: localOffset))
            pos += recordLength
        }
        return result.isEmpty ? nil : result
    }

    /// 定位中央目录：读文件尾（EOCD 22 字节 + 最长 65535 字节注释），
    /// 从后往前找签名 PK\x05\x06 且注释长度与剩余字节吻合的一处；
    /// 字段为 ZIP64 哨兵值时再经 locator 读 ZIP64 EOCD。
    private func centralDirectoryLocation()
        -> (offset: UInt64, size: UInt64, count: UInt64)? {
        let tailLength = Int(min(fileSize, UInt64(22 + 65_535)))
        let tailOffset = fileSize - UInt64(tailLength)
        guard tailLength >= 22,
              let tail = read(offset: tailOffset, length: tailLength) else { return nil }

        var eocdPos: Int?
        var i = tail.count - 22
        while i >= 0 {
            if u32(tail, i) == 0x0605_4B50,
               let commentLength = u16(tail, i + 20),
               i + 22 + Int(commentLength) == tail.count {
                eocdPos = i
                break
            }
            i -= 1
        }
        guard let eocdPos,
              let disk = u16(tail, eocdPos + 4),
              let directoryDisk = u16(tail, eocdPos + 6),
              let count16 = u16(tail, eocdPos + 10),
              let size32 = u32(tail, eocdPos + 12),
              let offset32 = u32(tail, eocdPos + 16),
              disk == 0, directoryDisk == 0  // 多卷 ZIP 不支持，静默回退
        else { return nil }

        if count16 != 0xFFFF, size32 != 0xFFFF_FFFF, offset32 != 0xFFFF_FFFF {
            return (UInt64(offset32), UInt64(size32), UInt64(count16))
        }
        // ZIP64：locator（20 字节，签名 PK\x06\x07）紧贴在 EOCD 之前，
        // 指向 ZIP64 EOCD 记录（签名 PK\x06\x06，固定部分 56 字节）。
        let eocdFileOffset = tailOffset + UInt64(eocdPos)
        guard eocdFileOffset >= 20,
              let locator = read(offset: eocdFileOffset - 20, length: 20),
              u32(locator, 0) == 0x0706_4B50,
              let zip64Offset = u64(locator, 8),
              let record = read(offset: zip64Offset, length: 56),
              u32(record, 0) == 0x0606_4B50,
              let count = u64(record, 32),
              let size = u64(record, 40),
              let offset = u64(record, 48)
        else { return nil }
        return (offset, size, count)
    }

    private func zip64ExtraValues(_ extra: Data) -> [UInt64]? {
        var pos = 0
        while pos + 4 <= extra.count {
            guard let fieldID = u16(extra, pos),
                  let fieldSize = u16(extra, pos + 2) else { return nil }
            let valueStart = pos + 4
            guard valueStart + Int(fieldSize) <= extra.count else { return nil }
            if fieldID == 0x0001 {
                var values: [UInt64] = []
                var p = valueStart
                while p + 8 <= valueStart + Int(fieldSize) {
                    guard let value = u64(extra, p) else { return nil }
                    values.append(value)
                    p += 8
                }
                return values
            }
            pos = valueStart + Int(fieldSize)
        }
        return nil
    }

    // MARK: 条目数据

    /// 读取并解压单个条目。加密条目（flags bit0）、不支持的压缩方式、
    /// 解压后超过上限、偏移越界，一律返回 nil。
    /// local header 的尺寸字段在带 data descriptor 时可为 0，
    /// 故压缩长度一律以中央目录为准。
    func data(for entry: Entry, maxUncompressedBytes: Int) -> Data? {
        guard entry.flags & 0x0001 == 0,
              entry.method == 0 || entry.method == 8,
              entry.uncompressedSize <= UInt64(maxUncompressedBytes),
              // 压缩数据本身也设上限（deflate 至多略大于原文），防异常条目。
              entry.compressedSize
                  <= UInt64(maxUncompressedBytes) + UInt64(maxUncompressedBytes) / 2 + 65_536,
              let header = read(offset: entry.localHeaderOffset, length: 30),
              u32(header, 0) == 0x0403_4B50,
              let nameLength = u16(header, 26),
              let extraLength = u16(header, 28)
        else { return nil }

        let dataOffset = entry.localHeaderOffset + 30
            + UInt64(nameLength) + UInt64(extraLength)
        guard let raw = read(offset: dataOffset, length: Int(entry.compressedSize))
        else { return nil }

        switch entry.method {
        case 0:
            guard entry.compressedSize == entry.uncompressedSize else { return nil }
            return raw
        default:
            return Self.inflateRawDeflate(raw,
                                          expectedSize: Int(entry.uncompressedSize))
        }
    }

    /// Compression 框架的 COMPRESSION_ZLIB 实际处理的是 raw deflate
    /// （无 zlib 头尾），正好对应 ZIP 的 deflate 条目，可直接解压。
    private static func inflateRawDeflate(_ input: Data, expectedSize: Int) -> Data? {
        if expectedSize == 0 { return Data() }
        guard !input.isEmpty else { return nil }
        var output = [UInt8](repeating: 0, count: expectedSize)
        let written = output.withUnsafeMutableBufferPointer { dst -> Int in
            input.withUnsafeBytes { src -> Int in
                guard let dstBase = dst.baseAddress,
                      let srcBase = src.baseAddress?.assumingMemoryBound(to: UInt8.self)
                else { return 0 }
                return compression_decode_buffer(
                    dstBase, expectedSize, srcBase, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expectedSize else { return nil }
        return Data(output)
    }

    // MARK: 底层读取与小端解析（全部边界校验）

    private func read(offset: UInt64, length: Int) -> Data? {
        guard length >= 0, offset <= fileSize,
              UInt64(length) <= fileSize - offset else { return nil }
        if length == 0 { return Data() }
        do {
            try handle.seek(toOffset: offset)
            let data = try handle.read(upToCount: length) ?? Data()
            return data.count == length ? data : nil
        } catch {
            return nil
        }
    }

    private func u16(_ data: Data, _ offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        let base = data.startIndex + offset
        return UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
    }

    private func u32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }

    private func u64(_ data: Data, _ offset: Int) -> UInt64? {
        guard offset >= 0, offset + 8 <= data.count else { return nil }
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(data[data.startIndex + offset + i]) << (8 * i)
        }
        return value
    }
}

/// IPA 信息内存缓存：按「文件路径 + 记录大小」缓存解析结果（含图标 Data），
/// 另缓存解码好的 UIImage 避免滚动时反复解码。
/// 解析在后台任务执行，不阻塞列表滚动；失败也记入 attempted，
/// 同一文件不反复重试（删除文件时由 forget 清除，再下载会重新解析）。
@MainActor
final class IPAInfoStore: ObservableObject {
    @Published private(set) var infos: [String: IPAInfo] = [:]
    @Published private(set) var icons: [String: UIImage] = [:]

    private var attempted: Set<String> = []
    private var inFlight: Set<String> = []
    /// 缓存条目上限，超限时淘汰任意旧条目（图标 Data 占内存）。
    private static let maxCachedEntries = 200

    static func cacheKey(fileURL: URL, size: Int64) -> String {
        "\(fileURL.path)|\(size)"
    }

    func info(for item: DownloadedItem, fileURL: URL) -> IPAInfo? {
        infos[Self.cacheKey(fileURL: fileURL, size: item.size)]
    }

    func icon(for item: DownloadedItem, fileURL: URL) -> UIImage? {
        icons[Self.cacheKey(fileURL: fileURL, size: item.size)]
    }

    func loadIfNeeded(item: DownloadedItem, fileURL: URL) {
        let key = Self.cacheKey(fileURL: fileURL, size: item.size)
        guard infos[key] == nil, !attempted.contains(key), !inFlight.contains(key)
        else { return }
        inFlight.insert(key)
        Task.detached(priority: .utility) { [weak self] in
            let parsed = IPAInfoParser.parse(fileURL: fileURL)
            await self?.finish(key: key, parsed: parsed)
        }
    }

    /// 文件被删除后清掉对应缓存，避免同路径再下载时读到旧信息。
    func forget(item: DownloadedItem, fileURL: URL) {
        let key = Self.cacheKey(fileURL: fileURL, size: item.size)
        infos[key] = nil
        icons[key] = nil
        attempted.remove(key)
    }

    private func finish(key: String, parsed: IPAInfo?) {
        inFlight.remove(key)
        attempted.insert(key)
        guard let parsed else { return }
        infos[key] = parsed
        if let iconData = parsed.iconData, let image = UIImage(data: iconData) {
            icons[key] = image
        }
        if infos.count > Self.maxCachedEntries {
            for staleKey in infos.keys where staleKey != key {
                infos[staleKey] = nil
                icons[staleKey] = nil
                attempted.remove(staleKey)
                if infos.count <= Self.maxCachedEntries { break }
            }
        }
    }
}
// MARK: - iOS 15 兼容垫片（v1.5.9 同步改造）
// 上游以 iOS 16 为部署目标；以下垫片在 iOS 15 上提供等价/降级行为：
// NavigationStack->NavigationView(stack)，宽屏分栏->左右并排，
// ShareLink->系统分享面板，LabeledContent->左右行，
// toolbarBackground/scrollContentBackground/presentationDetents 等视觉修饰降级为无操作。

struct NavigationStack<Content: View>: View {
    private let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        NavigationView { content }
            .navigationViewStyle(.stack)
    }
}

struct NavigationSplitView<Sidebar: View, Detail: View>: View {
    private let sidebar: Sidebar
    private let detail: Detail
    init(@ViewBuilder sidebar: () -> Sidebar,
         @ViewBuilder detail: () -> Detail) {
        self.sidebar = sidebar()
        self.detail = detail()
    }
    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 320)
            Divider()
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct CompatSplitStyle {
    static let balanced = CompatSplitStyle()
    static let prominentDetail = CompatSplitStyle()
    static let automatic = CompatSplitStyle()
}

struct CompatToolbarPlacement {
    static let tabBar = CompatToolbarPlacement()
    static let navigationBar = CompatToolbarPlacement()
    static let bottomBar = CompatToolbarPlacement()
}

struct CompatDetent: Hashable {
    static let medium = CompatDetent()
    static let large = CompatDetent()
}

extension View {
    func navigationSplitViewStyle(_ style: CompatSplitStyle) -> some View { self }
    func toolbarBackground(_ style: Material, for placement: CompatToolbarPlacement) -> some View { self }
    func toolbarBackground(_ visibility: Visibility, for placement: CompatToolbarPlacement) -> some View { self }
    func scrollContentBackground(_ visibility: Visibility) -> some View { self }
    func presentationDetents(_ detents: Set<CompatDetent>) -> some View { self }
    func presentationDragIndicator(_ visibility: Visibility) -> some View { self }
}

struct LabeledContent: View {
    private let title: String
    private let value: String
    init(_ title: String, value: String) {
        self.title = title
        self.value = value
    }
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
    }
}

struct ShareLink<Label: View>: View {
    private let item: String
    private let label: Label
    @State private var showShare = false
    init(item: String, @ViewBuilder label: () -> Label) {
        self.item = item
        self.label = label()
    }
    init(item: URL, @ViewBuilder label: () -> Label) {
        self.item = item.absoluteString
        self.label = label()
    }
    var body: some View {
        Button { showShare = true } label: { label }
            .sheet(isPresented: $showShare) {
                ShareSheet(items: [item])
            }
    }
}
