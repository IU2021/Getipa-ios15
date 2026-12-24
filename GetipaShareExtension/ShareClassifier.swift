import Foundation

// MARK: - 分享内容分类（v1.5.2 Share Extension）

/// 分享扩展识别出的动作。扩展本身不执行添加源/下载，
/// 只跳主 App 的 getipa:// 路由，复用 ActionRouter 语义：
/// repo 直达详情，addsource / download 在 App 内弹窗确认后才执行。
enum ShareAction: Equatable, Identifiable {
    /// GitHub 仓库 → getipa://repo?url=
    case repo(urlString: String, fullName: String)
    /// 软件源（AltSource JSON / 网页嗅探源 / 商店包装链接解包后）→ getipa://addsource?url=
    case addSource(urlString: String)
    /// IPA 直链 → getipa://download?url=&name=
    case download(urlString: String, fileName: String)
    /// 纯文本（无链接）→ getipa://search?q=
    case search(query: String)
    /// 分享内容本身就是 getipa:// 链接，原样打开。
    case openLink(urlString: String)

    var id: String { routeURL?.absoluteString ?? title }

    var title: String {
        switch self {
        case .repo(_, let fullName): return "打开项目 \(fullName)"
        case .addSource: return "添加为软件源"
        case .download(_, let fileName): return "下载 \(fileName)"
        case .search(let query): return "在 Getipa 搜索「\(query)」"
        case .openLink: return "在 Getipa 中打开"
        }
    }

    var detail: String {
        switch self {
        case .repo(let urlString, _):
            return urlString
        case .addSource(let urlString):
            return "\(urlString)\n打开 Getipa 后会先弹窗确认，确认后才添加。"
        case .download(let urlString, _):
            return "\(urlString)\n打开 Getipa 后会先弹窗确认，确认后才下载。"
        case .search:
            return "未识别到链接，将按关键词搜索 GitHub 项目。"
        case .openLink(let urlString):
            return urlString
        }
    }

    var systemImage: String {
        switch self {
        case .repo: return "shippingbox"
        case .addSource: return "tray.and.arrow.down"
        case .download: return "arrow.down.circle"
        case .search: return "magnifyingglass"
        case .openLink: return "link"
        }
    }

    /// 跳主 App 的 getipa:// 路由（参数经 URLComponents 编码，
    /// 主 App ActionRouter.handle(url:) 以 queryItems 解码）。
    var routeURL: URL? {
        switch self {
        case .openLink(let urlString):
            return URL(string: urlString)
        case .repo(let urlString, _):
            return Self.route(host: "repo", query: [("url", urlString)])
        case .addSource(let urlString):
            return Self.route(host: "addsource", query: [("url", urlString)])
        case .download(let urlString, let fileName):
            return Self.route(host: "download",
                              query: [("url", urlString), ("name", fileName)])
        case .search(let query):
            return Self.route(host: "search", query: [("q", query)])
        }
    }

    private static func route(host: String, query: [(String, String)]) -> URL? {
        var components = URLComponents()
        components.scheme = "getipa"
        components.host = host
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        return components.url
    }
}

/// 纯逻辑分类（仅 Foundation，便于与主 App 规则对照）。
/// 仓库解析口径与主 App RepoRefParser 一致；商店包装链接解包
/// 口径与主 App SourceLink.unwrap 一致（扩展不能链接主 App 代码，
/// 此处为精简复刻，改主 App 规则时同步此处）。
enum ShareClassifier {

    // MARK: 入口

    static func classify(url: URL) -> ShareAction? {
        classify(urlString: url.absoluteString)
    }

    static func classify(text: String) -> ShareAction? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 整段就是一个链接（含商店包装链接、getipa://、裸域名）。
        if !trimmed.contains(where: { $0.isWhitespace }),
           let action = classify(urlString: trimmed) {
            return action
        }
        // 文案里嵌的第一个链接（Telegram 转发文案等）。
        if let embedded = firstEmbeddedLink(in: trimmed),
           let action = classify(urlString: embedded) {
            return action
        }
        // owner/repo 裸仓库名。
        if let ref = parseRepoRef(trimmed) {
            return .repo(urlString: "https://github.com/\(ref.owner)/\(ref.repo)",
                         fullName: "\(ref.owner)/\(ref.repo)")
        }
        // 其余纯文本按关键词搜索（截断防超长文案塞进 URL）。
        return .search(query: String(trimmed.prefix(100)))
    }

    static func classify(urlString raw: String) -> ShareAction? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.lowercased().hasPrefix("getipa://") {
            return .openLink(urlString: trimmed)
        }
        // git@github.com:owner/repo.git
        if let ref = parseRepoRef(trimmed), trimmed.hasPrefix("git@") {
            return .repo(urlString: "https://github.com/\(ref.owner)/\(ref.repo)",
                         fullName: "\(ref.owner)/\(ref.repo)")
        }
        guard let normalized = unwrap(trimmed),
              let url = URL(string: normalized),
              let host = url.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        let path = url.path
        let lowerPath = path.lowercased()

        // IPA 直链（含 GitHub Release 资产直链）优先于仓库识别。
        if lowerPath.hasSuffix(".ipa") {
            let fileName = url.lastPathComponent.removingPercentEncoding
                ?? url.lastPathComponent
            return .download(urlString: normalized,
                             fileName: fileName.isEmpty ? "download.ipa" : fileName)
        }

        if host == "github.com" || host == "www.github.com" {
            return classifyGitHub(url: url, normalized: normalized)
        }

        // AltSource JSON 源（含 raw.githubusercontent.com 上的源文件）。
        if lowerPath.hasSuffix(".json") {
            return .addSource(urlString: normalized)
        }

        // 其余网页：按软件源交给主 App 网页嗅探（SourceService.preview
        // 支持含 IPA 下载链接的网页），添加前 App 内确认。
        return .addSource(urlString: normalized)
    }

    // MARK: GitHub

    private static func classifyGitHub(url: URL, normalized: String) -> ShareAction? {
        let parts = url.path.split(separator: "/").map(String.init)
        // github.com/settings、/explore 等站内页不是仓库，按关键词搜索末段。
        let reserved: Set<String> = ["settings", "notifications", "explore",
                                     "topics", "search", "login", "join",
                                     "marketplace", "sponsors", "features",
                                     "pricing", "about", "orgs", "users"]
        guard let first = parts.first else { return nil }
        if reserved.contains(first.lowercased()) {
            let keyword = parts.last ?? first
            return .search(query: keyword.removingPercentEncoding ?? keyword)
        }
        guard parts.count >= 2 else {
            // 只有用户名/组织名：搜该作者的项目。
            return .search(query: first.removingPercentEncoding ?? first)
        }
        let owner = parts[0]
        var repo = parts[1]
        if repo.hasSuffix(".git") { repo = String(repo.dropLast(4)) }
        guard isValidRepoComponent(owner), isValidRepoComponent(repo) else {
            return nil
        }

        // 仓库里的源 JSON 文件页 → 转 raw 直链按软件源添加：
        // github.com/<owner>/<repo>/blob/<branch...>/<file>.json
        // github.com/<owner>/<repo>/raw/<branch...>/<file>.json
        if parts.count >= 5,
           parts[2] == "blob" || parts[2] == "raw",
           url.path.lowercased().hasSuffix(".json") {
            let rest = parts[3...].joined(separator: "/")
            return .addSource(
                urlString: "https://raw.githubusercontent.com/\(owner)/\(repo)/\(rest)")
        }

        // 仓库主页 / releases / tree 等子页统一归到仓库详情。
        return .repo(urlString: "https://github.com/\(owner)/\(repo)",
                     fullName: "\(owner)/\(repo)")
    }

    /// 与主 App RepoRefParser.parse 同口径（owner/repo、github.com 地址、
    /// git@ 地址、.git 后缀）。
    private static func parseRepoRef(_ input: String) -> (owner: String, repo: String)? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("git@github.com:") {
            text = String(text.dropFirst("git@github.com:".count))
        } else if let range = text.range(of: "github.com/") {
            text = String(text[range.upperBound...])
        }
        if text.hasSuffix(".git") { text = String(text.dropLast(4)) }
        let parts = text.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        let owner = parts[0]
        var repo = parts[1]
        if repo.hasSuffix(".git") { repo = String(repo.dropLast(4)) }
        guard isValidRepoComponent(owner), isValidRepoComponent(repo) else {
            return nil
        }
        return (owner, repo)
    }

    private static func isValidRepoComponent(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        let valid = CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: "-_."))
        return value.unicodeScalars.allSatisfy { valid.contains($0) }
    }

    // MARK: 商店包装链接解包（同主 App SourceLink.unwrap 口径）

    /// altstore://、sidestore://、feather:// 等包装链接与 altdirect.app
    /// 解包成真实 http(s) 地址；裸域名补 https://；解不出返回 nil。
    private static func unwrap(_ raw: String) -> String? {
        var current = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else { return nil }

        for _ in 0..<6 {
            let lower = current.lowercased()

            if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                if let host = URL(string: current)?.host?.lowercased(),
                   host == "altdirect.app" || host == "www.altdirect.app",
                   let inner = queryValue(of: current, name: "url") {
                    current = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                    continue
                }
                return validatedHTTPURLString(current)
            }

            if lower.hasPrefix("feather://") {
                if let inner = queryValue(of: current, name: "url") {
                    current = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                    continue
                }
                let prefix = "feather://source/"
                if lower.hasPrefix(prefix) {
                    let embedded = String(current.dropFirst(prefix.count))
                    current = (embedded.removingPercentEncoding ?? embedded)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    continue
                }
                return nil
            }

            let wrapperSchemes = ["altstore://", "altstore-classic://",
                                  "sidestore://", "livecontainer://",
                                  "stikstore://", "trollapps://"]
            if wrapperSchemes.contains(where: { lower.hasPrefix($0) }) {
                guard let inner = queryValue(of: current, name: "url") else {
                    return nil
                }
                current = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                continue
            }

            if current.hasPrefix("//") {
                current = "https:" + current
                continue
            }

            if !lower.contains("://"),
               let decoded = current.removingPercentEncoding,
               decoded != current,
               decoded.lowercased().hasPrefix("http://")
                   || decoded.lowercased().hasPrefix("https://") {
                current = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
                continue
            }

            if lower.contains("://") { return nil }

            // 无 scheme：补 https://（要求像域名，避免把普通文字当链接：
            // 主机名须含点、顶级域为至少 2 个字母，v1.5.1 之类不算）。
            let hostPart = current.split(separator: "/").first.map(String.init)
                ?? current
            let labels = hostPart.split(separator: ".").map(String.init)
            guard !current.contains(" "), labels.count >= 2,
                  let tld = labels.last, tld.count >= 2,
                  tld.allSatisfy({ $0.isLetter }),
                  labels.allSatisfy({ label in
                      !label.isEmpty && label.allSatisfy {
                          $0.isLetter || $0.isNumber || $0 == "-"
                      }
                  }) else {
                return nil
            }
            current = "https://" + current
        }
        return validatedHTTPURLString(current)
    }

    private static func validatedHTTPURLString(_ string: String) -> String? {
        guard let url = URL(string: string),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return string
    }

    private static func queryValue(of string: String, name: String) -> String? {
        if let components = URLComponents(string: string),
           let value = components.queryItems?
               .first(where: { $0.name == name })?.value,
           !value.isEmpty {
            return value
        }
        for marker in ["?\(name)=", "&\(name)="] {
            if let range = string.range(of: marker, options: .caseInsensitive) {
                let rest = String(string[range.upperBound...])
                let value = rest.split(separator: "&", maxSplits: 1)
                    .first.map(String.init) ?? rest
                let decoded = value.removingPercentEncoding ?? value
                if !decoded.isEmpty { return decoded }
            }
        }
        return nil
    }

    // MARK: 文案内嵌链接提取

    private static func firstEmbeddedLink(in text: String) -> String? {
        // 商店包装链接 NSDataDetector 认不出，先按 scheme 前缀找。
        let schemes = ["altstore://", "altstore-classic://", "sidestore://",
                       "livecontainer://", "stikstore://", "trollapps://",
                       "feather://", "getipa://"]
        for scheme in schemes {
            if let range = text.range(of: scheme, options: .caseInsensitive) {
                let rest = String(text[range.lowerBound...])
                let token = rest.split(whereSeparator: { $0.isWhitespace })
                    .first.map(String.init) ?? rest
                return trimTrailingPunctuation(token)
            }
        }
        if let detector = try? NSDataDetector(
            types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let range = NSRange(text.startIndex..., in: text)
            if let match = detector.firstMatch(in: text, range: range),
               let url = match.url {
                return url.absoluteString
            }
        }
        // 裸 github.com/owner/repo（无 scheme，NSDataDetector 可能漏）。
        if let range = text.range(of: "github.com/", options: .caseInsensitive) {
            let rest = String(text[range.lowerBound...])
            let token = rest.split(whereSeparator: { $0.isWhitespace })
                .first.map(String.init) ?? rest
            return trimTrailingPunctuation(token)
        }
        return nil
    }

    private static func trimTrailingPunctuation(_ token: String) -> String {
        var result = token
        let trailing: Set<Character> = [")", "]", "}", ">", ",", "。",
                                        "，", "、", "；", ";", "！", "？"]
        while let last = result.last, trailing.contains(last) {
            result.removeLast()
        }
        return result
    }
}
