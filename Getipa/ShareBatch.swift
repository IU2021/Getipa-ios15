import Foundation

// MARK: - 分享批次模型（v1.5.4，主 App 与分享扩展共用同一文件）
//
// 设计（优化方案三道防线）：
// - 扩展只收集原始条目，不做分类；分类统一在主 App ShareImport 一份实现，
//   避免扩展/主 App 两份规则漂移。
// - 文件经 App Group 容器 ShareInbox/<批次ID>/ 交接，清单 manifest.json
//   最后原子写入且 isComplete=true 才算完整批次；半成品主 App 启动清理。
// - App Group 不可用（签名权限缺失/ID 签剥离等）时 URL/文本批次改走
//   getipa://share-batch?data=<base64url JSON> 降级通道，文件明确提示
//   不支持并给「用 Getipa 打开」兜底，主功能零依赖。

enum ShareBatchLimits {
    static let maxURLs = 20
    static let maxFiles = 20
    static let maxExtractedURLs = 50
    static let maxTextFileBytes = 2 * 1024 * 1024
    static let maxInlineTextChars = 200_000
    /// 无 App Group 时剪贴板转存单文件上限（扩展内存防线）。
    static let maxPasteboardFileBytes: Int64 = 100 * 1024 * 1024
    static let pasteboardName = "com.sngx.getipa.share"
    static let pasteboardFileType = "com.sngx.getipa.share-file"
    static let pasteboardNameType = "com.sngx.getipa.share-filename"
}

enum ShareGroup {
    /// v1.5.5 改用描述文件预置组名（此前 group.com.sngx.getipa 不在
    /// sngx 描述文件内被剥离，文件导入降级）；旧组保留双扫描，
    /// 改组名前点「稍后」的待处理批次不丢失。扩展只写新组。
    static let identifier = "group.8e0bc870a21520b9.1"
    static let legacyIdentifier = "group.com.sngx.getipa"
    /// v1.5.6 动态发现：签名器可能把 App Group 改写为描述文件预置组，
    /// 从 embedded.mobileprovision 解析实际组名，任何证书都优先命中；
    /// 已知组名兜底双扫描。解析失败静默降级。
    static var identifiers: [String] {
        var result: [String] = []
        for id in discoveredIdentifiers + [identifier, legacyIdentifier]
        where !result.contains(id) { result.append(id) }
        return result
    }

    static var discoveredIdentifiers: [String] {
        guard let url = Bundle.main.url(forResource: "embedded",
                                        withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>"),
              let plistData = String(text[start.lowerBound..<end.upperBound])
                .data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(
                from: plistData, format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let groups = entitlements[
                "com.apple.security.application-groups"] as? [String]
        else { return [] }
        return groups.filter { $0.hasPrefix("group.") }
    }

    /// 容器探测全部静默：按发现顺序取第一个可读容器。
    static var containerURL: URL? {
        for id in identifiers {
            if let url = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: id) {
                return url
            }
        }
        return nil
    }

    static var inboxURL: URL? {
        containerURL?.appendingPathComponent("ShareInbox", isDirectory: true)
    }

    /// 新旧两组的收件箱（双扫描用）；无权限的组静默跳过。
    static var inboxURLs: [URL] {
        identifiers.compactMap {
            FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: $0)?
                .appendingPathComponent("ShareInbox", isDirectory: true)
        }
    }

    static func batchDirectory(id: String) -> URL? {
        // batch id 只允许 UUID 形态，防路径穿越。
        guard UUID(uuidString: id) != nil else { return nil }
        // 优先已存在的批次目录（旧组待处理批次也能读到），否则新组。
        for inbox in inboxURLs {
            let dir = inbox.appendingPathComponent(id, isDirectory: true)
            if FileManager.default.fileExists(
                atPath: dir.appendingPathComponent("manifest.json").path) {
                return dir
            }
        }
        return inboxURL?.appendingPathComponent(id, isDirectory: true)
    }
}

/// 扩展收集的原始条目（未分类）。
struct ShareRawItem: Codable, Hashable, Identifiable {
    enum Kind: String, Codable {
        case url
        case text
        case file
        case unsupportedFile
    }

    var id: String
    var kind: Kind
    /// url: 链接字符串；text: 原文；file/unsupportedFile: 原文件名。
    var value: String
    /// file 在批次目录内的相对路径（files/<序号>-<文件名>），其余 nil。
    var relativePath: String?
    var size: Int64?
    /// 扩展侧已知的说明（如不支持原因、超限提示），主 App 原样展示。
    var note: String?
    /// 无 App Group 时剪贴板转存序号（v1.5.6），主 App 物化后清掉。
    var pasteboardIndex: Int?

    init(kind: Kind, value: String, relativePath: String? = nil,
         size: Int64? = nil, note: String? = nil,
         pasteboardIndex: Int? = nil) {
        self.id = UUID().uuidString
        self.kind = kind
        self.value = value
        self.relativePath = relativePath
        self.size = size
        self.note = note
        self.pasteboardIndex = pasteboardIndex
    }

    var fileExtension: String {
        (value as NSString).pathExtension.lowercased()
    }
}

struct ShareBatchManifest: Codable {
    var id: String
    var createdAt: Date
    var items: [ShareRawItem]
    /// 扩展收集完成、文件全部落盘后才置 true；false 为半成品。
    var isComplete: Bool
    /// 超限被截断的条目数（事事有回应，界面明示分批分享）。
    var truncatedCount: Int

    init(id: String = UUID().uuidString, createdAt: Date = Date(),
         items: [ShareRawItem], isComplete: Bool = true,
         truncatedCount: Int = 0) {
        self.id = id
        self.createdAt = createdAt
        self.items = items
        self.isComplete = isComplete
        self.truncatedCount = truncatedCount
    }

    static func encode(_ manifest: ShareBatchManifest) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(manifest)
    }

    static func decode(_ data: Data) -> ShareBatchManifest? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ShareBatchManifest.self, from: data)
    }

    /// 无 App Group 时的降级通道编码（仅 URL/文本批次，文件不走此路）。
    func inlineRouteURL() -> URL? {
        guard let data = Self.encode(self) else { return nil }
        let base64 = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        // URL 长度保险：过长不走降级通道，由扩展提示分批/手动打开。
        guard base64.count <= 24_000 else { return nil }
        var components = URLComponents()
        components.scheme = "getipa"
        components.host = "share-batch"
        components.queryItems = [URLQueryItem(name: "data", value: base64)]
        return components.url
    }

    static func decodeInline(_ base64url: String) -> ShareBatchManifest? {
        var base64 = base64url
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return decode(data)
    }
}

enum ShareTextTools {
    /// 文件名净化：只取 lastPathComponent 并过滤非法字符，防路径穿越。
    static func sanitizedFileName(_ raw: String) -> String {
        let last = (raw as NSString).lastPathComponent
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        var cleaned = last.components(separatedBy: invalid)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.isEmpty { cleaned = "shared-file" }
        return cleaned
    }

    /// 从文本提取全部链接：商店包装 scheme + http(s) + 裸 github.com，
    /// 去重保序，尾随标点截断，上限 maxExtractedURLs。
    static func extractLinks(from text: String,
                             limit: Int = ShareBatchLimits.maxExtractedURLs)
        -> (links: [String], truncated: Int) {
        var found: [String] = []
        var seen = Set<String>()

        func append(_ raw: String) {
            let link = trimTrailingPunctuation(raw)
            guard !link.isEmpty else { return }
            let key = link.lowercased()
            guard seen.insert(key).inserted else { return }
            found.append(link)
        }

        // 包装 scheme（NSDataDetector 认不出）按出现位置收集。
        let schemes = ["altstore://", "altstore-classic://", "sidestore://",
                       "livecontainer://", "stikstore://", "trollapps://",
                       "feather://", "getipa://"]
        var positioned: [(Int, String)] = []
        let lowerText = text.lowercased()
        for scheme in schemes {
            var searchRange = lowerText.startIndex..<lowerText.endIndex
            while let range = lowerText.range(of: scheme, range: searchRange) {
                let rest = String(text[range.lowerBound...])
                let token = rest.split(whereSeparator: { $0.isWhitespace })
                    .first.map(String.init) ?? rest
                positioned.append((text.distance(from: text.startIndex,
                                                 to: range.lowerBound), token))
                searchRange = range.upperBound..<lowerText.endIndex
            }
        }
        // http(s) 链接用 NSDataDetector（能处理裸域名与中文混排）。
        if let detector = try? NSDataDetector(
            types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let nsRange = NSRange(text.startIndex..., in: text)
            detector.enumerateMatches(in: text, range: nsRange) { match, _, _ in
                guard let match, let url = match.url else { return }
                // mailto/tel 等非网页链接不收。
                let scheme = url.scheme?.lowercased() ?? ""
                guard scheme == "http" || scheme == "https" else { return }
                positioned.append((match.range.location, url.absoluteString))
            }
        }
        // 裸 github.com/owner/repo（无 scheme 时 detector 可能漏）。
        var githubRange = lowerText.startIndex..<lowerText.endIndex
        while let range = lowerText.range(of: "github.com/", range: githubRange) {
            let rest = String(text[range.lowerBound...])
            let token = rest.split(whereSeparator: { $0.isWhitespace })
                .first.map(String.init) ?? rest
            // 已被 http(s) 命中覆盖的同位置链接靠去重消除。
            if !token.lowercased().hasPrefix("http") {
                positioned.append((text.distance(from: text.startIndex,
                                                 to: range.lowerBound), token))
            }
            githubRange = range.upperBound..<lowerText.endIndex
        }

        for (_, link) in positioned.sorted(by: { $0.0 < $1.0 }) {
            append(link)
        }
        if found.count > limit {
            return (Array(found.prefix(limit)), found.count - limit)
        }
        return (found, 0)
    }

    static func trimTrailingPunctuation(_ token: String) -> String {
        var result = token
        let trailing: Set<Character> = [")", "]", "}", ">", ",", "。",
                                        "，", "、", "；", ";", "！", "？",
                                        "'", "\"", "」", "』"]
        while let last = result.last, trailing.contains(last) {
            result.removeLast()
        }
        return result
    }

    /// TXT/MD 内容解码：UTF-8 优先，GB18030 兜底（中文分享文案常见）。
    static func decodeTextData(_ data: Data) -> String? {
        if let text = String(data: data, encoding: .utf8) { return text }
        let gb18030 = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return String(data: data, encoding: gb18030)
    }
}
