import Foundation
import Combine

// MARK: - 软件源数据层
//
// 支持三类源：
// - json：AltStore / SideStore 兼容的 AltSource JSON（apps 数组）；
// - web：普通网页，嗅探页面里的 .ipa 链接（每条链接一个应用）；
// - direct：单个 .ipa 直链，靠 HEAD 指纹（ETag / Last-Modified / 长度）判断更新。
//
// 本文件只负责数据层：链接解包、预览、刷新、持久化。UI 与更新监控集成另行接入。

enum SourceKind: String, Codable, Hashable {
    case json
    case web
    case direct

    var label: String {
        switch self {
        case .json: return "JSON源"
        case .web: return "网页源"
        case .direct: return "直链"
        }
    }
}

struct SourceVersion: Codable, Hashable, Identifiable {
    /// 版本号，可为空串（无版本号时靠 fingerprint 判断更新）。
    var version: String
    var buildVersion: String?
    var date: Date?
    var notes: String?
    var downloadURL: String
    var size: Int64?
    var sha256: String?
    var minOSVersion: String?
    /// ETag|Last-Modified|Length 组合指纹（网页源 / 直链用）。
    var fingerprint: String?

    var id: String { downloadURL + "|" + version }

    var displayVersion: String {
        version.trimmingCharacters(in: .whitespaces).isEmpty ? "版本未知" : version
    }

    init(version: String = "",
         buildVersion: String? = nil,
         date: Date? = nil,
         notes: String? = nil,
         downloadURL: String,
         size: Int64? = nil,
         sha256: String? = nil,
         minOSVersion: String? = nil,
         fingerprint: String? = nil) {
        self.version = version
        self.buildVersion = buildVersion
        self.date = date
        self.notes = notes
        self.downloadURL = downloadURL
        self.size = size
        self.sha256 = sha256
        self.minOSVersion = minOSVersion
        self.fingerprint = fingerprint
    }
}

struct SourceApp: Codable, Hashable, Identifiable {
    /// 源内稳定键：bundleId 优先，否则首个 downloadURL。
    /// 网页源刷新时 key 保持不变，保证已有的更新监控条目不断链。
    var key: String
    var name: String
    var bundleIdentifier: String?
    var developerName: String?
    var subtitle: String?
    var descriptionText: String?
    var iconURL: String?
    /// 版本列表，新在前。
    var versions: [SourceVersion]

    var id: String { key }
    var latestVersion: SourceVersion? { versions.first }

    init(key: String,
         name: String,
         bundleIdentifier: String? = nil,
         developerName: String? = nil,
         subtitle: String? = nil,
         descriptionText: String? = nil,
         iconURL: String? = nil,
         versions: [SourceVersion] = []) {
        self.key = key
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.developerName = developerName
        self.subtitle = subtitle
        self.descriptionText = descriptionText
        self.iconURL = iconURL
        self.versions = versions
    }
}

struct SoftwareSource: Codable, Hashable, Identifiable {
    /// 规范化后的源地址（SourceLink.unwrap 的结果）。
    var url: String
    var name: String
    var kind: SourceKind
    var iconURL: String?
    var subtitle: String?
    var isEnabled: Bool
    var apps: [SourceApp]
    var lastRefreshedAt: Date?
    var lastError: String?

    var id: String { url.lowercased() }

    init(url: String,
         name: String,
         kind: SourceKind,
         iconURL: String? = nil,
         subtitle: String? = nil,
         isEnabled: Bool = true,
         apps: [SourceApp] = [],
         lastRefreshedAt: Date? = nil,
         lastError: String? = nil) {
        self.url = url
        self.name = name
        self.kind = kind
        self.iconURL = iconURL
        self.subtitle = subtitle
        self.isEnabled = isEnabled
        self.apps = apps
        self.lastRefreshedAt = lastRefreshedAt
        self.lastError = lastError
    }
}

/// 添加源前的预览：source.apps 即预览 / 可选条目，用户选定后再写入 SourceStore。
struct SourcePreview {
    var source: SoftwareSource
}

enum SourceError: LocalizedError {
    case invalidURL
    case httpStatus(Int)
    case responseTooLarge
    case invalidJSON(String)
    case emptySource
    case noIPAFound
    case sourceChanged
    case network(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "链接无效：请粘贴软件源 JSON、含 IPA 下载链接的网页，或 .ipa 直链。"
        case .httpStatus(let code):
            return "请求失败（HTTP \(code)），请检查链接是否有效或稍后再试。"
        case .responseTooLarge:
            return "响应内容过大（超过 5MB），无法作为软件源解析。"
        case .invalidJSON(let detail):
            return "源 JSON 解析失败：\(detail)"
        case .emptySource:
            return "源里没有可用的应用条目（缺少下载链接），无法添加。"
        case .noIPAFound:
            return "页面里没有找到 .ipa 下载链接。页面可能需要登录或由 JS 动态渲染，建议改用源 JSON 地址或 .ipa 直链。"
        case .sourceChanged:
            return "源内容类型已变化，与添加时不一致，已保留本地缓存。"
        case .network(let detail):
            return "网络请求失败：\(detail)"
        }
    }
}

// MARK: - 链接解包

enum SourceLink {
    /// 把各种商店的「添加源」包装链接解包成真实的 http(s) 源地址。
    /// 支持 altdirect.app、altstore://、altstore-classic://、sidestore://、
    /// livecontainer://、stikstore://、trollapps://、feather://source/<内嵌>，
    /// 以及无 scheme 的裸域名。解不出 http(s) 地址时返回 nil。
    static func unwrap(_ raw: String) -> String? {
        var current = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else { return nil }

        // 内嵌地址可能被 percent 编码一层甚至多层，循环解到 http 开头为止（上限防死循环）。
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
                // feather://source/<内嵌地址>：取 source/ 之后全部并解码。
                let prefix = "feather://source/"
                if lower.hasPrefix(prefix) {
                    let embedded = String(current.dropFirst(prefix.count))
                    current = (embedded.removingPercentEncoding ?? embedded)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    continue
                }
                return nil
            }

            let wrapperSchemes = ["altstore://", "altstore-classic://", "sidestore://",
                                  "livecontainer://", "stikstore://", "trollapps://"]
            if wrapperSchemes.contains(where: { lower.hasPrefix($0) }) {
                guard let inner = queryValue(of: current, name: "url") else { return nil }
                current = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                continue
            }

            if current.hasPrefix("//") {
                current = "https:" + current
                continue
            }

            // 整串被 percent 编码（如 https%3A%2F%2F…）：解一层再判断。
            if !lower.contains("://"), let decoded = current.removingPercentEncoding,
               decoded != current,
               decoded.lowercased().hasPrefix("http://") || decoded.lowercased().hasPrefix("https://") {
                current = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
                continue
            }

            if lower.contains("://") {
                // 其它未知 scheme 不处理。
                return nil
            }

            // 无 scheme：补 https://（要求看起来像域名，避免把普通文字当链接）。
            guard !current.contains(" "), current.contains(".") else { return nil }
            current = "https://" + current
        }
        return validatedHTTPURLString(current)
    }

    private static func validatedHTTPURLString(_ string: String) -> String? {
        guard let url = URL(string: string),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return string
    }

    /// 取 query 参数值（URLComponents 已做一层 percent 解码）。
    private static func queryValue(of string: String, name: String) -> String? {
        if let components = URLComponents(string: string),
           let value = components.queryItems?.first(where: { $0.name == name })?.value,
           !value.isEmpty {
            return value
        }
        // URLComponents 解析不了时（内嵌地址未编码等）手工找 url= 之后的部分。
        for marker in ["?\(name)=", "&\(name)="] {
            if let range = string.range(of: marker, options: .caseInsensitive) {
                let rest = String(string[range.upperBound...])
                let value = rest.split(separator: "&", maxSplits: 1).first.map(String.init) ?? rest
                let decoded = value.removingPercentEncoding ?? value
                if !decoded.isEmpty { return decoded }
            }
        }
        return nil
    }
}

// MARK: - 源服务（预览 / 刷新 / 指纹）

enum SourceService {
    private static let userAgent = "Getipa/1.1.0 (iOS)"
    private static let maxResponseBytes = 5 * 1024 * 1024
    private static let maxWebApps = 50
    private static let headConcurrency = 4

    /// 预览一个源地址（可传包装链接或裸域名，内部先 unwrap）。
    /// .ipa 结尾 → 直链；含 apps 数组的 JSON → JSON源；否则按网页嗅探 .ipa 链接。
    static func preview(urlString: String) async throws -> SourcePreview {
        guard let normalized = SourceLink.unwrap(urlString),
              let url = URL(string: normalized) else {
            throw SourceError.invalidURL
        }

        if url.path.lowercased().hasSuffix(".ipa") {
            return SourcePreview(source: try await directPreview(url: url, normalized: normalized))
        }

        let data = try await fetch(url: url)

        if let object = try? JSONSerialization.jsonObject(with: data),
           let dict = object as? [String: Any],
           let rawApps = dict["apps"] as? [Any] {
            let source = try parseAltSource(dict: dict, rawApps: rawApps, sourceURL: url, normalized: normalized)
            return SourcePreview(source: source)
        }

        if url.path.lowercased().hasSuffix(".json") {
            throw SourceError.invalidJSON("内容不是含 apps 数组的 AltSource JSON，请确认链接指向源文件本身。")
        }

        guard let html = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1) else {
            throw SourceError.noIPAFound
        }
        let source = try await webPreview(html: html, pageURL: url, normalized: normalized)
        return SourcePreview(source: source)
    }

    /// 重新拉取并与旧源对齐，返回更新后的源（保留 isEnabled 与 url）。
    /// 失败抛错，由 SourceStore 保留缓存并记录 lastError。
    static func refreshed(_ source: SoftwareSource) async throws -> SoftwareSource {
        switch source.kind {
        case .json:
            let preview = try await preview(urlString: source.url)
            guard preview.source.kind == .json else { throw SourceError.sourceChanged }
            var result = source
            result.name = preview.source.name
            result.iconURL = preview.source.iconURL
            result.subtitle = preview.source.subtitle
            result.apps = preview.source.apps
            result.lastRefreshedAt = Date()
            result.lastError = nil
            return result

        case .web:
            let preview = try await preview(urlString: source.url)
            guard preview.source.kind == .web else { throw SourceError.sourceChanged }
            var result = source
            result.name = preview.source.name
            result.iconURL = preview.source.iconURL ?? source.iconURL
            result.subtitle = preview.source.subtitle
            result.apps = alignWebApps(old: source.apps, fresh: preview.source.apps)
            result.lastRefreshedAt = Date()
            result.lastError = nil
            return result

        case .direct:
            guard let url = URL(string: source.url) else { throw SourceError.invalidURL }
            let info = try await headInfo(url: url)
            if let status = info.status, status == 404 || status == 410 {
                throw SourceError.httpStatus(status)
            }
            if let status = info.status, !(200..<300).contains(status), status != 405, status != 501 {
                throw SourceError.httpStatus(status)
            }
            var result = source
            if result.apps.isEmpty {
                result.apps = try await directPreview(url: url, normalized: source.url).apps
            } else {
                var app = result.apps[0]
                var version = app.latestVersion ?? SourceVersion(downloadURL: source.url)
                version.downloadURL = source.url
                version.version = versionFromURL(source.url) ?? version.version
                // HEAD 偶尔不回指纹头时保留旧指纹，避免误报更新。
                version.fingerprint = info.fingerprint ?? version.fingerprint
                version.size = info.size ?? version.size
                app.versions = [version]
                result.apps = [app]
            }
            result.lastRefreshedAt = Date()
            result.lastError = nil
            return result
        }
    }

    /// HEAD 指纹：ETag / Last-Modified / Content-Length 任一存在即拼串，全无或失败返回 nil。
    static func fingerprint(for urlString: String) async -> String? {
        guard let url = URL(string: urlString) else { return nil }
        return (try? await headInfo(url: url))?.fingerprint
    }

    /// 从 URL 路径段 / 文件名提取版本号，如 /2.2.0-30/ → 2.2.0、App-1.2.3.ipa → 1.2.3。
    /// 段须含点（纯日期 / 长数字不误判）；latest 等无版本返回 nil。
    static func versionFromURL(_ urlString: String) -> String? {
        guard let url = URL(string: urlString) else { return nil }
        let segments = url.pathComponents
            .map { $0.removingPercentEncoding ?? $0 }
            .filter { $0 != "/" && !$0.isEmpty }
        // 文件名离应用最近，优先从后往前找。
        for segment in segments.reversed() {
            if let version = firstVersion(in: segment) {
                return version
            }
        }
        return nil
    }

    // MARK: 直链预览

    private static func directPreview(url: URL, normalized: String) async throws -> SoftwareSource {
        let info = (try? await headInfo(url: url)) ?? HeadInfo(fingerprint: nil, size: nil, status: nil)
        if let status = info.status, status == 404 || status == 410 {
            throw SourceError.httpStatus(status)
        }
        let name = inferredAppName(fromURLString: normalized)
        let version = SourceVersion(version: versionFromURL(normalized) ?? "",
                                    downloadURL: normalized,
                                    size: info.size,
                                    fingerprint: info.fingerprint)
        let app = SourceApp(key: normalized, name: name, versions: [version])
        return SoftwareSource(url: normalized,
                              name: name,
                              kind: .direct,
                              subtitle: "IPA 直链",
                              apps: [app],
                              lastRefreshedAt: Date())
    }

    // MARK: 网页源对齐

    /// 旧 app 按 key / 下载链接 / 文件名匹配新嗅探条目并更新版本信息；
    /// 新出现的链接不自动加入（以用户添加时选定的集合为准）；
    /// 旧集合为空时全收。匹配不到的旧 app 保留，避免监控断链。
    private static func alignWebApps(old: [SourceApp], fresh: [SourceApp]) -> [SourceApp] {
        guard !old.isEmpty else { return fresh }
        var usedFreshIndices = Set<Int>()
        var result: [SourceApp] = []

        for oldApp in old {
            let oldDownload = oldApp.latestVersion?.downloadURL
            let oldFileName = oldDownload.map { fileName(of: $0) }
            var matchIndex: Int?
            for (index, freshApp) in fresh.enumerated() where !usedFreshIndices.contains(index) {
                let freshDownload = freshApp.latestVersion?.downloadURL
                if freshApp.key == oldApp.key
                    || (oldDownload != nil && freshDownload == oldDownload)
                    || (oldFileName != nil && freshDownload.map { fileName(of: $0) } == oldFileName) {
                    matchIndex = index
                    break
                }
            }
            // 旧源只有 1 个 app、新嗅探只有 1 条时直接更新该 app（key 保持旧 key）。
            if matchIndex == nil, old.count == 1, fresh.count == 1 {
                matchIndex = 0
            }

            guard let index = matchIndex, let freshVersion = fresh[index].latestVersion else {
                result.append(oldApp)
                continue
            }
            usedFreshIndices.insert(index)
            var updated = oldApp
            let oldVersion = oldApp.latestVersion
            var merged = freshVersion
            if merged.version.isEmpty { merged.version = oldVersion?.version ?? "" }
            merged.fingerprint = merged.fingerprint ?? oldVersion?.fingerprint
            merged.size = merged.size ?? oldVersion?.size
            merged.date = merged.date ?? oldVersion?.date
            merged.notes = merged.notes ?? oldVersion?.notes
            merged.sha256 = merged.sha256 ?? oldVersion?.sha256
            merged.minOSVersion = merged.minOSVersion ?? oldVersion?.minOSVersion
            updated.versions = [merged]
            result.append(updated)
        }
        return result
    }

    private static func fileName(of urlString: String) -> String {
        let path = URL(string: urlString)?.path ?? urlString
        let last = (path as NSString).lastPathComponent
        return (last.removingPercentEncoding ?? last).lowercased()
    }

    // MARK: 网络

    private struct HeadInfo {
        var fingerprint: String?
        var size: Int64?
        var status: Int?
    }

    private static func makeRequest(url: URL, method: String, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, text/html, */*", forHTTPHeaderField: "Accept")
        return request
    }

    private static func fetch(url: URL) async throws -> Data {
        let request = makeRequest(url: url, method: "GET", timeout: 30)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw SourceError.network(networkMessage(for: error))
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw SourceError.httpStatus(http.statusCode)
        }
        guard data.count <= maxResponseBytes else { throw SourceError.responseTooLarge }
        return data
    }

    private static func headInfo(url: URL) async throws -> HeadInfo {
        let request = makeRequest(url: url, method: "HEAD", timeout: 20)
        let response: URLResponse
        do {
            (_, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw SourceError.network(networkMessage(for: error))
        }
        guard let http = response as? HTTPURLResponse else {
            return HeadInfo(fingerprint: nil, size: nil, status: nil)
        }
        guard (200..<300).contains(http.statusCode) else {
            return HeadInfo(fingerprint: nil, size: nil, status: http.statusCode)
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String, let value = value as? String {
                headers[key.lowercased()] = value
            }
        }
        let etag = headers["etag"]?.trimmingCharacters(in: .whitespaces)
        let modified = headers["last-modified"]?.trimmingCharacters(in: .whitespaces)
        var length: Int64?
        if let raw = headers["content-length"], let value = Int64(raw.trimmingCharacters(in: .whitespaces)), value > 0 {
            length = value
        } else if http.expectedContentLength > 0 {
            length = http.expectedContentLength
        }
        var parts: [String] = []
        if let etag, !etag.isEmpty { parts.append("etag:\(etag)") }
        if let modified, !modified.isEmpty { parts.append("modified:\(modified)") }
        if let length { parts.append("length:\(length)") }
        return HeadInfo(fingerprint: parts.isEmpty ? nil : parts.joined(separator: "|"),
                        size: length,
                        status: http.statusCode)
    }

    private static func networkMessage(for error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return "请求超时，请稍后再试。"
            case .notConnectedToInternet: return "当前无网络连接。"
            case .cannotFindHost, .dnsLookupFailed: return "无法解析服务器地址，请检查链接。"
            case .cannotConnectToHost: return "无法连接到服务器。"
            case .secureConnectionFailed: return "安全连接失败（证书或 TLS 问题）。"
            default: break
            }
        }
        return error.localizedDescription
    }
}

// MARK: - AltSource JSON 解析（手工容错解析，单个 app 坏不拖垮整源）

private extension SourceService {
    static func parseAltSource(dict: [String: Any], rawApps: [Any],
                               sourceURL: URL, normalized: String) throws -> SoftwareSource {
        var apps: [SourceApp] = []
        var seenKeys = Set<String>()
        for rawApp in rawApps {
            guard let appDict = rawApp as? [String: Any],
                  let app = parseAltApp(appDict, baseURL: sourceURL),
                  !seenKeys.contains(app.key) else { continue }
            seenKeys.insert(app.key)
            apps.append(app)
        }
        guard !apps.isEmpty else { throw SourceError.emptySource }

        let name = stringValue(dict, ["name"]) ?? sourceURL.host ?? "未命名源"
        let subtitle = stringValue(dict, ["subtitle"])
            ?? stringValue(dict, ["description"]).map { firstLine(of: $0) }
        return SoftwareSource(url: normalized,
                              name: name,
                              kind: .json,
                              iconURL: resolvedURLString(stringValue(dict, ["iconURL", "icon"]), base: sourceURL),
                              subtitle: subtitle,
                              apps: apps,
                              lastRefreshedAt: Date())
    }

    static func parseAltApp(_ dict: [String: Any], baseURL: URL) -> SourceApp? {
        var versions: [SourceVersion] = []
        if let rawVersions = dict["versions"] as? [Any] {
            for rawVersion in rawVersions {
                guard let versionDict = rawVersion as? [String: Any],
                      let version = parseAltVersion(versionDict, baseURL: baseURL) else { continue }
                if !versions.contains(where: { $0.id == version.id }) {
                    versions.append(version)
                }
            }
        }
        // 老格式：版本信息直接挂在 app 级字段上。
        if versions.isEmpty,
           let download = resolvedURLString(stringValue(dict, ["downloadURL", "downloadUrl", "url"]), base: baseURL) {
            versions.append(SourceVersion(
                version: stringValue(dict, ["version"]) ?? "",
                buildVersion: stringValue(dict, ["buildVersion"]),
                date: dateValue(dict, ["versionDate", "date"]),
                notes: stringValue(dict, ["versionDescription", "localizedDescription", "notes", "description"]),
                downloadURL: download,
                size: sizeValue(dict, ["size"]),
                sha256: stringValue(dict, ["sha256"]),
                minOSVersion: stringValue(dict, ["minOSVersion", "minOS", "minimumOSVersion"])))
        }
        guard let first = versions.first else { return nil }

        // 保持源顺序（新在前为惯例）；仅当全部版本都有日期时才按日期降序纠正乱序。
        if versions.count > 1, versions.allSatisfy({ $0.date != nil }) {
            versions.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        }

        let bundleID = stringValue(dict, ["bundleIdentifier", "bundleID", "bundleId"])
        let name = stringValue(dict, ["name"])
            ?? inferredAppName(fromURLString: first.downloadURL)
        return SourceApp(key: bundleID ?? first.downloadURL,
                         name: name,
                         bundleIdentifier: bundleID,
                         developerName: stringValue(dict, ["developerName", "developer"]),
                         subtitle: stringValue(dict, ["subtitle"]),
                         descriptionText: stringValue(dict, ["localizedDescription", "description"]),
                         iconURL: resolvedURLString(stringValue(dict, ["iconURL", "icon"]), base: baseURL),
                         versions: versions)
    }

    static func parseAltVersion(_ dict: [String: Any], baseURL: URL) -> SourceVersion? {
        guard let download = resolvedURLString(
            stringValue(dict, ["downloadURL", "downloadUrl", "url"]), base: baseURL) else {
            return nil
        }
        return SourceVersion(
            version: stringValue(dict, ["version"]) ?? "",
            buildVersion: stringValue(dict, ["buildVersion"]),
            date: dateValue(dict, ["date", "versionDate"]),
            notes: stringValue(dict, ["localizedDescription", "notes", "versionDescription", "description"]),
            downloadURL: download,
            size: sizeValue(dict, ["size"]),
            sha256: stringValue(dict, ["sha256"]),
            minOSVersion: stringValue(dict, ["minOSVersion", "minOS", "minimumOSVersion"]))
    }

    // MARK: 字段容错取值

    static func stringValue(_ dict: [String: Any], _ keys: [String]) -> String? {
        for key in keys {
            guard let raw = dict[key] else { continue }
            if let string = raw as? String {
                let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            } else if let number = raw as? NSNumber {
                // 版本号 / build 号偶尔被写成数字。
                let double = number.doubleValue
                if double == double.rounded() {
                    return String(number.int64Value)
                }
                return String(double)
            }
        }
        return nil
    }

    static func sizeValue(_ dict: [String: Any], _ keys: [String]) -> Int64? {
        for key in keys {
            guard let raw = dict[key] else { continue }
            if let number = raw as? NSNumber, number.int64Value > 0 {
                return number.int64Value
            }
            if let string = raw as? String {
                let digits = string.filter { $0.isNumber }
                if let value = Int64(digits), value > 0 { return value }
            }
        }
        return nil
    }

    static func dateValue(_ dict: [String: Any], _ keys: [String]) -> Date? {
        for key in keys {
            guard let raw = dict[key] else { continue }
            if let string = raw as? String, let date = parseDate(string) {
                return date
            }
            if let number = raw as? NSNumber, number.doubleValue > 0 {
                // 秒级时间戳；毫秒级自动折算。
                let value = number.doubleValue
                return Date(timeIntervalSince1970: value > 10_000_000_000 ? value / 1000 : value)
            }
        }
        return nil
    }

    static func parseDate(_ raw: String) -> Date? {
        let string = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !string.isEmpty else { return nil }

        let isoFractional = ISO8601DateFormatter()
        isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = isoFractional.date(from: string) { return date }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: string) { return date }

        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss",
                       "yyyy-MM-dd", "yyyy/MM/dd", "yyyy.MM.dd"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: string) { return date }
        }
        return nil
    }

    static func firstLine(of string: String) -> String {
        let line = string.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? string
        return line.trimmingCharacters(in: .whitespaces)
    }

    /// 相对 URL 按源地址补全；只接受 http(s)。
    static func resolvedURLString(_ raw: String?, base: URL) -> String? {
        guard var string = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty else {
            return nil
        }
        if string.hasPrefix("//") {
            string = (base.scheme ?? "https") + ":" + string
        }
        var url = URL(string: string, relativeTo: base)?.absoluteURL
        if url == nil, let encoded = string.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            url = URL(string: encoded, relativeTo: base)?.absoluteURL
        }
        guard let url, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else {
            return nil
        }
        return url.absoluteString
    }
}

// MARK: - 网页嗅探

private extension SourceService {
    struct WebCandidate {
        var downloadURL: String
        /// 链接在 HTML 中的位置（NSString 偏移），用于邻近版本号查找。
        var location: Int
        var length: Int
    }

    static func webPreview(html: String, pageURL: URL, normalized: String) async throws -> SoftwareSource {
        let candidates = extractIPACandidates(html: html, baseURL: pageURL)
        guard !candidates.isEmpty else { throw SourceError.noIPAFound }

        var apps: [SourceApp] = candidates.map { candidate in
            let version = versionFromURL(candidate.downloadURL)
                ?? nearbyVersion(in: html, around: candidate)
                ?? ""
            return SourceApp(key: candidate.downloadURL,
                             name: inferredAppName(fromURLString: candidate.downloadURL),
                             versions: [SourceVersion(version: version,
                                                      downloadURL: candidate.downloadURL)])
        }

        // HEAD 补指纹 / 大小（限并发，失败留空）。
        let headResults = await headInfoBatch(urlStrings: apps.map { $0.key })
        for index in apps.indices {
            guard let info = headResults[index], !apps[index].versions.isEmpty else { continue }
            apps[index].versions[0].fingerprint = info.fingerprint
            apps[index].versions[0].size = info.size
        }

        let host = pageURL.host ?? "网页源"
        return SoftwareSource(url: normalized,
                              name: pageTitle(in: html) ?? host,
                              kind: .web,
                              iconURL: pageIconURL(in: html, baseURL: pageURL),
                              subtitle: "网页嗅探 · \(host)",
                              apps: apps,
                              lastRefreshedAt: Date())
    }

    /// 从 HTML 提取 .ipa 链接：href/src 属性、裸 URL、引号内字符串；
    /// 解 loadcontroller://import?url= 内嵌、HTML entity、相对地址；按规范化地址去重。
    static func extractIPACandidates(html: String, baseURL: URL) -> [WebCandidate] {
        let nsHTML = html as NSString
        let fullRange = NSRange(location: 0, length: nsHTML.length)
        var rawCandidates: [(value: String, location: Int, length: Int)] = []

        func collect(pattern: String, options: NSRegularExpression.Options = [.caseInsensitive]) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return }
            for match in regex.matches(in: html, range: fullRange) {
                for group in 1..<match.numberOfRanges {
                    let range = match.range(at: group)
                    guard range.location != NSNotFound, range.length > 0 else { continue }
                    rawCandidates.append((nsHTML.substring(with: range), range.location, range.length))
                    break
                }
            }
        }

        // href / src 属性（双引号、单引号、无引号）。
        collect(pattern: #"(?:href|src)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#)
        // 裸 URL 与 loadcontroller 链接。
        collect(pattern: #"((?:https?:)?//[^\s"'<>\\)\]]+|loadcontroller://[^\s"'<>\\)\]]+)"#)
        // 引号内含 .ipa 的字符串（JS 里拼的下载地址等）。
        collect(pattern: #"["']([^"']*\.ipa(?:\?[^"']*)?)["']"#)

        // 按出现位置排序，保证条目顺序与页面一致、去重保留首次出现。
        rawCandidates.sort { $0.location < $1.location }

        var seen = Set<String>()
        var candidates: [WebCandidate] = []
        for raw in rawCandidates {
            guard candidates.count < maxWebApps else { break }
            guard let downloadURL = normalizedIPAURL(from: raw.value, baseURL: baseURL) else { continue }
            let dedupeKey = dedupeKey(for: downloadURL)
            guard !seen.contains(dedupeKey) else { continue }
            seen.insert(dedupeKey)
            candidates.append(WebCandidate(downloadURL: downloadURL,
                                           location: raw.location,
                                           length: raw.length))
        }
        return candidates
    }

    /// 把一个候选字符串规范化成 .ipa 的 http(s) 地址，不是则返回 nil。
    static func normalizedIPAURL(from rawValue: String, baseURL: URL) -> String? {
        var value = decodeHTMLEntities(rawValue)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // 裸 URL 尾部常粘着标点。
        while let last = value.last, ".,;:!?)".contains(last), !value.lowercased().hasSuffix(".ipa") {
            value.removeLast()
        }
        guard !value.isEmpty else { return nil }

        let lower = value.lowercased()
        if lower.hasPrefix("loadcontroller://") {
            // loadcontroller://import?url=<内嵌>&name=…：解出内嵌地址。
            guard let components = URLComponents(string: value),
                  let inner = components.queryItems?.first(where: { $0.name == "url" })?.value,
                  !inner.isEmpty else { return nil }
            value = inner
        } else if lower.contains("://"), !lower.hasPrefix("http://"), !lower.hasPrefix("https://") {
            // 其它商店包装链接（如 altstore://…?url=….ipa）尝试解包。
            guard let unwrapped = SourceLink.unwrap(value) else { return nil }
            value = unwrapped
        } else if lower.hasPrefix("https://altdirect.app/") || lower.hasPrefix("http://altdirect.app/") {
            guard let unwrapped = SourceLink.unwrap(value) else { return nil }
            value = unwrapped
        }

        guard let resolved = resolvedURLString(value, base: baseURL),
              let url = URL(string: resolved) else { return nil }
        // percent 解码后判定后缀（如 file%2Eipa）。
        let decodedPath = url.path.removingPercentEncoding ?? url.path
        guard decodedPath.lowercased().hasSuffix(".ipa") else { return nil }
        // 文件名主体不能为空（过滤 JS 里 ".ipa" 这类拼接碎片）。
        let fileStem = String((decodedPath as NSString).lastPathComponent.dropLast(4))
        guard fileStem.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        return resolved
    }

    static func dedupeKey(for urlString: String) -> String {
        guard let components = URLComponents(string: urlString) else {
            return urlString.lowercased()
        }
        var key = (components.scheme?.lowercased() ?? "") + "://"
            + (components.host?.lowercased() ?? "")
        if let port = components.port { key += ":\(port)" }
        key += components.percentEncodedPath
        if let query = components.percentEncodedQuery { key += "?" + query }
        return key
    }

    static func decodeHTMLEntities(_ string: String) -> String {
        var result = string
        // 数字实体 &#123; / &#x1F600;
        if let regex = try? NSRegularExpression(pattern: #"&#(x[0-9a-fA-F]+|\d+);"#) {
            let nsResult = result as NSString
            var rebuilt = ""
            var cursor = 0
            for match in regex.matches(in: result, range: NSRange(location: 0, length: nsResult.length)) {
                rebuilt += nsResult.substring(with: NSRange(location: cursor,
                                                            length: match.range.location - cursor))
                let body = nsResult.substring(with: match.range(at: 1))
                let code: UInt32?
                if body.hasPrefix("x") || body.hasPrefix("X") {
                    code = UInt32(body.dropFirst(), radix: 16)
                } else {
                    code = UInt32(body)
                }
                if let code, let scalar = Unicode.Scalar(code) {
                    rebuilt += String(Character(scalar))
                }
                cursor = match.range.location + match.range.length
            }
            rebuilt += nsResult.substring(from: cursor)
            result = rebuilt
        }
        let named: [(String, String)] = [
            ("&quot;", "\""), ("&apos;", "'"), ("&#39;", "'"),
            ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "),
            ("&amp;", "&"), // &amp; 最后解，避免二次展开
        ]
        for (entity, replacement) in named {
            result = result.replacingOccurrences(of: entity, with: replacement)
        }
        return result
    }

    /// 在链接出现位置前后 500 字符内找版本号，取最接近链接的一个。
    static func nearbyVersion(in html: String, around candidate: WebCandidate) -> String? {
        let nsHTML = html as NSString
        let start = max(0, candidate.location - 500)
        let end = min(nsHTML.length, candidate.location + candidate.length + 500)
        guard end > start else { return nil }
        let window = nsHTML.substring(with: NSRange(location: start, length: end - start))
        guard let regex = try? NSRegularExpression(
            pattern: #"(?<![\d.])v?(\d{1,4}\.\d{1,4}(?:\.\d{1,4})?)(?!\d)(?!\.\d)"#,
            options: [.caseInsensitive]) else { return nil }

        let candidateStart = candidate.location - start
        let candidateEnd = candidateStart + candidate.length
        var best: (version: String, distance: Int)?
        let nsWindow = window as NSString
        for match in regex.matches(in: window, range: NSRange(location: 0, length: nsWindow.length)) {
            let version = nsWindow.substring(with: match.range(at: 1))
            guard !isDateLikeVersion(version) else { continue }
            let matchStart = match.range.location
            let matchEnd = match.range.location + match.range.length
            let distance: Int
            if matchEnd <= candidateStart {
                distance = candidateStart - matchEnd
            } else if matchStart >= candidateEnd {
                distance = matchStart - candidateEnd
            } else {
                distance = 0
            }
            if best == nil || distance < best!.distance {
                best = (version, distance)
            }
        }
        return best?.version
    }

    static func pageTitle(in html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"<title[^>]*>(.*?)</title>"#,
                                                   options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: (html as NSString).length)),
              match.range(at: 1).location != NSNotFound else { return nil }
        var title = (html as NSString).substring(with: match.range(at: 1))
        title = title.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        title = decodeHTMLEntities(title)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return title.isEmpty ? nil : title
    }

    static func pageIconURL(in html: String, baseURL: URL) -> String? {
        let patterns = [
            #"<meta[^>]+property\s*=\s*["']og:image["'][^>]+content\s*=\s*["']([^"']+)["']"#,
            #"<meta[^>]+content\s*=\s*["']([^"']+)["'][^>]+property\s*=\s*["']og:image["']"#,
            #"<link[^>]+rel\s*=\s*["'][^"']*icon[^"']*["'][^>]+href\s*=\s*["']([^"']+)["']"#,
            #"<link[^>]+href\s*=\s*["']([^"']+)["'][^>]+rel\s*=\s*["'][^"']*icon[^"']*["']"#,
        ]
        let nsHTML = html as NSString
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: nsHTML.length)),
                  match.range(at: 1).location != NSNotFound else { continue }
            let raw = decodeHTMLEntities(nsHTML.substring(with: match.range(at: 1)))
            if let resolved = resolvedURLString(raw, base: baseURL) {
                return resolved
            }
        }
        return nil
    }

    /// 串行 HEAD（iOS 15.4 task group 运行时会 trap，降级串行），结果与入参同序，失败为 nil。
    private static func headInfoBatch(urlStrings: [String]) async -> [HeadInfo?] {
        var results = [HeadInfo?](repeating: nil, count: urlStrings.count)
        for (index, urlString) in urlStrings.enumerated() {
            guard let url = URL(string: urlString) else { continue }
            results[index] = try? await headInfo(url: url)
        }
        return results
    }
}

// MARK: - 名称 / 版本推断

private extension SourceService {
    /// 从文件名推断应用名：去 .ipa、-unsigned、版本号等后缀，-/_ 转空格。
    /// 如 One-unsigned.ipa → One，My-App-1.2.3.ipa → My App。
    static func inferredAppName(fromURLString urlString: String) -> String {
        let path = URL(string: urlString)?.path ?? urlString
        var name = (path as NSString).lastPathComponent
        name = name.removingPercentEncoding ?? name
        if name.lowercased().hasSuffix(".ipa") {
            name = String(name.dropLast(4))
        }
        // 迭代剥掉尾部修饰：-unsigned / _signed / -v1.2.3 / -1.2.3-30 / (1) 等。
        let suffixPatterns = [
            #"[-_ ]?(?:unsigned|signed|release|final|ipa)$"#,
            #"[-_ ]?v?\d{1,4}\.\d{1,4}(?:\.\d{1,4})?(?:[-_+]\d+)?$"#,
            #"[-_ ]?\(\d+\)$"#,
            #"[-_ ]?build[-_ ]?\d+$"#,
        ]
        for _ in 0..<4 {
            var changed = false
            for pattern in suffixPatterns {
                let stripped = name.replacingOccurrences(
                    of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
                if stripped != name, !stripped.trimmingCharacters(in: CharacterSet(charactersIn: "-_ ")).isEmpty {
                    name = stripped
                    changed = true
                }
            }
            if !changed { break }
        }
        name = name.replacingOccurrences(of: "[-_]+", with: " ", options: .regularExpression)
        name = name.components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return name.isEmpty ? "未命名应用" : name
    }

    /// 段内第一个版本号；跳过日期型（2026.12.15 / 2026.12）。
    static func firstVersion(in segment: String) -> String? {
        guard segment.contains("."),
              let regex = try? NSRegularExpression(
                pattern: #"(?<!\d)(?<!\d\.)v?(\d{1,4}\.\d{1,4}(?:\.\d{1,4})?)(?!\d)(?!\.\d)"#,
                options: [.caseInsensitive]) else { return nil }
        let nsSegment = segment as NSString
        for match in regex.matches(in: segment, range: NSRange(location: 0, length: nsSegment.length)) {
            let version = nsSegment.substring(with: match.range(at: 1))
            if !isDateLikeVersion(version) {
                return version
            }
        }
        return nil
    }

    static func isDateLikeVersion(_ version: String) -> Bool {
        let parts = version.split(separator: ".").compactMap { Int($0) }
        guard let first = parts.first else { return false }
        // 四位年份开头（2026.12.15、2026.12）视为日期而非版本。
        return first >= 1900 && first <= 2099 && version.split(separator: ".").first?.count == 4
    }
}

// MARK: - 源存储（持久化 Documents/sources.json）

@MainActor
final class SourceStore: ObservableObject {
    static let shared = SourceStore()

    @Published private(set) var sources: [SoftwareSource] = []

    private init() {
        sources = Self.load()
    }

    func source(url: String) -> SoftwareSource? {
        let targetID = (SourceLink.unwrap(url) ?? url).lowercased()
        return sources.first { $0.id == targetID }
    }

    func app(sourceURL: String, key: String) -> SourceApp? {
        source(url: sourceURL)?.apps.first { $0.key == key }
    }

    func contains(url: String) -> Bool {
        source(url: url) != nil
    }

    /// 添加源；同 id（同地址）覆盖已有条目。
    func add(_ source: SoftwareSource) {
        if let index = sources.firstIndex(where: { $0.id == source.id }) {
            sources[index] = source
        } else {
            sources.append(source)
        }
        persist()
    }

    func remove(_ source: SoftwareSource) {
        sources.removeAll { $0.id == source.id }
        persist()
    }

    func setEnabled(_ source: SoftwareSource, _ enabled: Bool) {
        guard let index = sources.firstIndex(where: { $0.id == source.id }) else { return }
        sources[index].isEnabled = enabled
        persist()
    }

    /// 刷新单个源；失败保留缓存 apps，仅写 lastError 并落盘。
    func refresh(_ source: SoftwareSource) async {
        let current = sources.first { $0.id == source.id } ?? source
        do {
            let updated = try await SourceService.refreshed(current)
            if let index = sources.firstIndex(where: { $0.id == updated.id }) {
                sources[index] = updated
            } else {
                sources.append(updated)
            }
        } catch {
            var failed = current
            failed.lastError = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
            if let index = sources.firstIndex(where: { $0.id == failed.id }) {
                sources[index] = failed
            } else {
                sources.append(failed)
            }
        }
        persist()
    }

    /// 顺序刷新全部启用源。
    func refreshAllEnabled() async {
        let enabled = sources.filter { $0.isEnabled }
        for source in enabled {
            await refresh(source)
        }
    }

    func exportSources() -> [SoftwareSource] {
        sources
    }

    /// 按 id 合并导入，同 id 覆盖。
    func importSources(_ incoming: [SoftwareSource]) {
        for source in incoming {
            if let index = sources.firstIndex(where: { $0.id == source.id }) {
                sources[index] = source
            } else {
                sources.append(source)
            }
        }
        persist()
    }

    // MARK: 持久化

    private static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sources.json")
    }

    private static func load() -> [SoftwareSource] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([SoftwareSource].self, from: data) else {
            return []
        }
        var seen = Set<String>()
        return decoded.filter { seen.insert($0.id).inserted }
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(sources) else { return }
        try? data.write(to: Self.fileURL, options: [.atomic])
    }
}
