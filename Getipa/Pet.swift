import SwiftUI
import UIKit
import ImageIO
import CryptoKit

// MARK: - 桌宠（v1.3.10 窗口层穿透修复）
// 素材不内置 IPA：远程清单 pets.json + preview 免下载预览，
// 选择才下载素材包解压到 Application Support/pets/<id>/。
// 新增形象只加清单条目，不用发 App 新版。

struct PetManifestEntry: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var persona: String?
    var description: String?
    var version: String
    var size: Int64?
    var preview: String
    var download: String
    var credit: String?
    var type: String?
    // 清单 v2 商店元数据（全部可选，旧清单条目自动兜底）。
    var englishName: String?
    var category: String?
    var work: String?
    var vendor: String?
    var tags: [String]?
    var license: String?
    var author: String?
    var spriteVersion: Int?
    var recommended: Int?
    // 直连条目（v1.5.1）：图集从上游仓库 raw 拉取，App 本地组装素材包，
    // 不在本仓库搬运素材。preview/download 字段保留给旧版 App 兜底。
    var directSpritesheet: String?

    var isDirect: Bool { directSpritesheet != nil }
    var previewURL: String { directSpritesheet ?? (PetManager.baseURL + preview) }
    var downloadURL: String { directSpritesheet ?? (PetManager.baseURL + download) }
    var categoryName: String { category ?? "原创" }
    var workName: String { work ?? "原创" }
    var vendorName: String { vendor ?? "社区" }
    var licenseName: String { license ?? "见署名" }
    var recommendedWeight: Int { recommended ?? 0 }
    var searchText: String {
        ([name, englishName, persona, description, categoryName,
          workName, vendorName, licenseName, author, credit]
            .compactMap { $0 } + (tags ?? []))
            .joined(separator: " ").lowercased()
    }
}

private struct PetManifest: Decodable {
    var version: Int?
    var pets: [PetManifestEntry]
}

private struct PetPackMeta: Decodable {
    struct Action: Decodable {
        var frames: Int
        var fps: Double
    }
    var id: String
    var name: String?
    var version: String?
    var actions: [String: Action]?
    var tempo: Double?
    // Codex Pets 图集包（type:"atlas"）：192×208 单元格，8 列，
    // v1 9 行 / v2 11 行（多 16 方向看向行）。
    var type: String?
    var spriteVersion: Int?
    var spritesheet: String?
    var cellWidth: Int?
    var cellHeight: Int?
}

@MainActor
final class PetManager: ObservableObject {
    static let shared = PetManager()
    nonisolated static let baseURL =
        "https://raw.githubusercontent.com/sngxpro3/Getipa/main/pets/"
    nonisolated static let defaultPetID = "atlas-whalechan"

    /// 人设 tempo（pet.json 未带时按 id 兜底）。
    private nonisolated static let tempos: [String: Double] = [
        "atlas-whalechan": 1.0, "atlas-bella": 1.0, "atlas-calian": 0.9,
    ]

    @Published private(set) var manifest: [PetManifestEntry] = []
    @Published private(set) var manifestError: String?
    @Published private(set) var installedVersions: [String: String] = [:]
    @Published private(set) var downloadingID: String?
    @Published private(set) var downloadError: String?
    /// 当前形象当前动作帧（只预解码当前动作，≤16 帧）。
    @Published private(set) var frames: [UIImage] = []
    @Published private(set) var currentAction = "idle"
    @Published private(set) var currentFPS: Double = 6
    @Published var bubbleText: String?

    @Published var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: "petEnabled") }
    }
    @Published var selectedID: String {
        didSet { UserDefaults.standard.set(selectedID, forKey: "petSelectedID") }
    }
    private var bubbleShown: Bool {
        get { UserDefaults.standard.bool(forKey: "petBubbleShown") }
        set { UserDefaults.standard.set(newValue, forKey: "petBubbleShown") }
    }
    private var userDisabled: Bool {
        get { UserDefaults.standard.bool(forKey: "petUserDisabled") }
        set { UserDefaults.standard.set(newValue, forKey: "petUserDisabled") }
    }

    private var meta: PetPackMeta?
    private var retryTask: Task<Void, Never>?
    private var started = false

    private init() {
        isEnabled = UserDefaults.standard.object(forKey: "petEnabled") as? Bool ?? true
        selectedID = UserDefaults.standard.string(forKey: "petSelectedID")
            ?? Self.defaultPetID
        refreshInstalled()
    }

    var selectedEntry: PetManifestEntry? {
        manifest.first { $0.id == selectedID }
    }

    var selectedName: String {
        selectedEntry?.name ?? meta?.name ?? "鲸鱼娘"
    }

    var isSelectedInstalled: Bool {
        installedVersions[selectedID] != nil
    }

    nonisolated static var petsDirectory: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("pets", isDirectory: true)
    }

    nonisolated static func directory(for id: String) -> URL {
        petsDirectory.appendingPathComponent(id, isDirectory: true)
    }

    /// 已下载且版本与清单一致时，预览直接用本地素材包里的 preview.png，
    /// 零联网；版本不一致（有更新）返回 nil，走远程预览看新版形象。
    func localPreviewURL(for entry: PetManifestEntry) -> URL? {
        guard installedVersions[entry.id] == entry.version else { return nil }
        let url = Self.directory(for: entry.id)
            .appendingPathComponent("preview.png")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func installedSize(_ id: String) -> Int64 {
        let dir = Self.directory(for: id)
        guard let enumerator = FileManager.default.enumerator(
            at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(
                forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    /// 首启：默认开启鲸鱼娘 并自动下载（失败静默退避重试）；
    /// 用户关闭过则永不自动开启。
    func startIfNeeded() {
        guard !started else { return }
        started = true
        if userDisabled { isEnabled = false }
        Task {
            await loadManifest()
            // 形象下架迁移：已选形象不在清单中（如旧龙女/鲸鱼娘）时切到默认鲸鱼娘；
            // 本地旧素材包保留不强制删除，只是不再提供下载/切换。
            if !manifest.isEmpty, selectedEntry == nil {
                selectedID = Self.defaultPetID
            }
            guard isEnabled else { return }
            if isSelectedInstalled {
                loadMetaAndFrames(action: "idle")
                showBubbleIfNeeded()
                if let entry = selectedEntry, hasUpdate(entry) {
                    await download(entry, silent: true)
                }
            } else if let entry = selectedEntry
                        ?? manifest.first(where: { $0.id == Self.defaultPetID }) {
                await download(entry, silent: true)
            }
        }
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        userDisabled = !enabled
        if enabled {
            Task {
                await loadManifest()
                if isSelectedInstalled {
                    loadMetaAndFrames(action: "idle")
                } else if let entry = selectedEntry {
                    await download(entry, silent: false)
                }
            }
        }
    }

    func loadManifest() async {
        do {
            let data = try await DisplayMirror.data(
                from: Self.baseURL + "pets.json", timeout: 15, cacheBust: true)
            manifest = try JSONDecoder().decode(PetManifest.self, from: data).pets
            manifestError = nil
        } catch {
            if manifest.isEmpty {
                manifestError = "桌宠清单加载失败，下拉重试。"
            }
        }
        refreshInstalled()
    }

    func refreshInstalled() {
        var result: [String: String] = [:]
        let fm = FileManager.default
        let ids = (try? fm.contentsOfDirectory(
            atPath: Self.petsDirectory.path)) ?? []
        for id in ids {
            let metaURL = Self.directory(for: id)
                .appendingPathComponent("pet.json")
            if let data = try? Data(contentsOf: metaURL),
               let decoded = try? JSONDecoder().decode(
                   PetPackMeta.self, from: data) {
                result[id] = decoded.version ?? "1.0.0"
            }
        }
        installedVersions = result
    }

    /// 选择形象：已下载直接切换；未下载先下载再切换。
    func select(_ entry: PetManifestEntry) async {
        selectedID = entry.id
        if installedVersions[entry.id] != nil {
            loadMetaAndFrames(action: "idle")
        } else {
            await download(entry, silent: false)
        }
    }

    func download(_ entry: PetManifestEntry, silent: Bool) async {
        guard downloadingID == nil else { return }
        downloadingID = entry.id
        downloadError = nil
        defer { downloadingID = nil }
        do {
            if entry.isDirect {
                try await downloadDirect(entry)
                refreshInstalled()
                if selectedID == entry.id {
                    loadMetaAndFrames(action: "idle")
                    showBubbleIfNeeded()
                }
                return
            }
            // 素材包走展示镜像候选（镜像优先、直连兜底），不占下载模块。
            var zipData: Data?
            var lastError: Error = URLError(.badServerResponse)
            for candidate in DisplayMirror.candidates(for: entry.downloadURL) {
                guard let url = URL(string: candidate) else { continue }
                var request = URLRequest(url: url)
                request.timeoutInterval = 60
                request.cachePolicy = .reloadIgnoringLocalCacheData
                do {
                    let (data, response) = try await URLSession.shared
                        .data(for: request)
                    if let http = response as? HTTPURLResponse,
                       http.statusCode == 200, data.count > 10_000 {
                        zipData = data
                        break
                    }
                    lastError = URLError(.badServerResponse)
                } catch {
                    lastError = error
                }
            }
            guard let zipData else { throw lastError }
            try await Self.install(zipData: zipData, id: entry.id)
            refreshInstalled()
            if selectedID == entry.id {
                loadMetaAndFrames(action: "idle")
                showBubbleIfNeeded()
            }
        } catch {
            if silent {
                scheduleSilentRetry(entry)
            } else {
                downloadError = "「\(entry.name)」下载失败，请检查网络后重试。"
            }
        }
    }

    /// 直连条目：从上游 raw 拉 spritesheet（镜像候选），本地组装素材包。
    private func downloadDirect(_ entry: PetManifestEntry) async throws {
        guard let sheetURL = entry.directSpritesheet else {
            throw URLError(.badURL)
        }
        var sheetData: Data?
        var lastError: Error = URLError(.badServerResponse)
        for candidate in DisplayMirror.candidates(for: sheetURL) {
            guard let url = URL(string: candidate) else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 60
            request.cachePolicy = .reloadIgnoringLocalCacheData
            do {
                let (data, response) = try await URLSession.shared
                    .data(for: request)
                if let http = response as? HTTPURLResponse,
                   http.statusCode == 200, data.count > 10_000,
                   UIImage(data: data) != nil {
                    sheetData = data
                    break
                }
                lastError = URLError(.badServerResponse)
            } catch {
                lastError = error
            }
        }
        guard let sheetData else { throw lastError }
        try await Self.installDirect(entry: entry, sheetData: sheetData)
    }

    /// 本地组装直连素材包：spritesheet + 生成 pet.json/preview.png/LICENSE.txt。
    private nonisolated static func installDirect(
        entry: PetManifestEntry, sheetData: Data) async throws {
        try await Task.detached(priority: .utility) {
            guard let sheet = UIImage(data: sheetData),
                  let cg = sheet.cgImage,
                  cg.width == 1536,
                  cg.height == 1872 || cg.height == 2288 else {
                throw URLError(.cannotDecodeContentData)
            }
            let fm = FileManager.default
            let dest = directory(for: entry.id)
            let staging = petsDirectory.appendingPathComponent(
                ".\(entry.id)-staging", isDirectory: true)
            try? fm.removeItem(at: staging)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            let isPNG = (entry.directSpritesheet ?? "").hasSuffix(".png")
            let sheetName = isPNG ? "spritesheet.png" : "spritesheet.webp"
            try sheetData.write(
                to: staging.appendingPathComponent(sheetName),
                options: [.atomic])
            let meta: [String: Any] = [
                "id": entry.id, "name": entry.name,
                "version": entry.version, "type": "atlas",
                "spriteVersion": entry.spriteVersion ?? (cg.height == 2288 ? 2 : 1),
                "spritesheet": sheetName,
                "cellWidth": 192, "cellHeight": 208,
                "credit": entry.credit ?? "",
            ]
            let metaData = try JSONSerialization.data(
                withJSONObject: meta, options: [.prettyPrinted, .sortedKeys])
            try metaData.write(
                to: staging.appendingPathComponent("pet.json"),
                options: [.atomic])
            // preview：裁 idle 首格放大到 384×416。
            if let cell = cg.cropping(to: CGRect(
                    x: 0, y: 0, width: 192, height: 208)) {
                let renderer = UIGraphicsImageRenderer(
                    size: CGSize(width: 384, height: 416))
                let preview = renderer.image { _ in
                    UIImage(cgImage: cell).draw(
                        in: CGRect(x: 0, y: 0, width: 384, height: 416))
                }
                if let png = preview.pngData() {
                    try png.write(
                        to: staging.appendingPathComponent("preview.png"),
                        options: [.atomic])
                }
            }
            let license = (entry.credit ?? "")
                + "\n来源：\(entry.directSpritesheet ?? "")\n"
            try license.write(
                to: staging.appendingPathComponent("LICENSE.txt"),
                atomically: true, encoding: .utf8)
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: staging, to: dest)
        }.value
    }

    /// 默认形象首启下载失败：1/5/15 分钟静默退避，不弹窗。
    private func scheduleSilentRetry(_ entry: PetManifestEntry) {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            for minutes in [1.0, 5.0, 15.0] {
                try? await Task.sleep(
                    nanoseconds: UInt64(minutes * 60 * 1_000_000_000))
                guard let self, !Task.isCancelled, self.isEnabled,
                      !self.isSelectedInstalled else { return }
                await self.download(entry, silent: false)
                if self.isSelectedInstalled { return }
            }
        }
    }

    /// 解压素材包（复用 IPA 的 ZipEntryReader），防路径穿越。
    private nonisolated static func install(zipData: Data, id: String) async throws {
        try await Task.detached(priority: .utility) {
            let fm = FileManager.default
            let tmpZip = fm.temporaryDirectory
                .appendingPathComponent("pet-\(id)-\(UUID().uuidString).zip")
            try zipData.write(to: tmpZip, options: [.atomic])
            defer { try? fm.removeItem(at: tmpZip) }
            guard let reader = ZipEntryReader(fileURL: tmpZip),
                  let entries = reader.entries(), !entries.isEmpty else {
                throw URLError(.cannotDecodeContentData)
            }
            let dest = directory(for: id)
            let staging = petsDirectory.appendingPathComponent(
                ".\(id)-staging", isDirectory: true)
            try? fm.removeItem(at: staging)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            for entry in entries where !entry.name.hasSuffix("/") {
                // 只接受 pet.json / preview.png / frames/<动作>/<帧>.png
                let parts = entry.name.split(separator: "/").map(String.init)
                let valid = entry.name == "pet.json"
                    || entry.name == "preview.png"
                    || entry.name == "spritesheet.webp"
                    || entry.name == "spritesheet.png"
                    || entry.name == "LICENSE.txt"
                    || (parts.count == 3 && parts[0] == "frames"
                        && parts[2].hasSuffix(".png"))
                guard valid, !entry.name.contains("..") else { continue }
                guard let data = reader.data(
                    for: entry, maxUncompressedBytes: 8 * 1024 * 1024) else {
                    throw URLError(.cannotDecodeContentData)
                }
                let target = staging.appendingPathComponent(entry.name)
                try fm.createDirectory(
                    at: target.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                try data.write(to: target, options: [.atomic])
            }
            guard fm.fileExists(atPath: staging
                .appendingPathComponent("pet.json").path) else {
                throw URLError(.cannotDecodeContentData)
            }
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: staging, to: dest)
        }.value
    }

    func deleteInstalled(_ entry: PetManifestEntry) {
        try? FileManager.default.removeItem(
            at: Self.directory(for: entry.id))
        refreshInstalled()
        if selectedID == entry.id {
            frames = []
            meta = nil
        }
    }

    func hasUpdate(_ entry: PetManifestEntry) -> Bool {
        guard let installed = installedVersions[entry.id] else { return false }
        return installed != entry.version
    }

    /// 外部提醒气泡（快捷指令中心新卡片等），显示数秒自动消失。
    func showBubble(_ text: String) {
        guard isEnabled, isSelectedInstalled else { return }
        bubbleText = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            if self?.bubbleText == text { self?.bubbleText = nil }
        }
    }

    private func showBubbleIfNeeded() {
        guard !bubbleShown, isEnabled, isSelectedInstalled else { return }
        bubbleShown = true
        bubbleText = "我是鲸鱼娘～不喜欢可以在设置里换形象或关闭我哦"
        Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if bubbleText != nil { bubbleText = nil }
        }
    }

    /// 设置页动作预览：读当前形象指定动作帧（不切换悬浮层状态）。
    func previewFrames(action: String) -> (frames: [UIImage], fps: Double) {
        previewFrames(entryID: selectedID, action: action)
    }

    func previewFrames(entryID: String, action: String)
        -> (frames: [UIImage], fps: Double) {
        let dir = Self.directory(for: entryID)
        let metaURL = dir.appendingPathComponent("pet.json")
        guard let data = try? Data(contentsOf: metaURL),
              let decoded = try? JSONDecoder().decode(PetPackMeta.self, from: data)
        else { return ([], 6) }
        if decoded.type == "atlas" {
            return Self.atlasFrames(dir: dir, meta: decoded, action: action)
        }
        guard let spec = decoded.actions?[action] else { return ([], 6) }
        var loaded: [UIImage] = []
        for index in 0..<spec.frames {
            let url = dir.appendingPathComponent(
                String(format: "frames/%@/%03d.png", action, index))
            if let image = UIImage(contentsOfFile: url.path) { loaded.append(image) }
        }
        return (loaded, min(max(1, spec.fps), action == "drag" ? 8 : 12))
    }

    /// 切换动作并预解码该动作帧；动作不存在回退 idle。
    func setAction(_ action: String) {
        guard action != currentAction || frames.isEmpty else { return }
        loadMetaAndFrames(action: action)
    }

    private func loadMetaAndFrames(action: String) {
        let dir = Self.directory(for: selectedID)
        if meta?.id != selectedID {
            let metaURL = dir.appendingPathComponent("pet.json")
            meta = (try? Data(contentsOf: metaURL)).flatMap {
                try? JSONDecoder().decode(PetPackMeta.self, from: $0)
            }
        }
        guard let meta else {
            frames = []
            return
        }
        if meta.type == "atlas" {
            let loaded = Self.atlasFrames(dir: dir, meta: meta, action: action)
            currentAction = action
            currentFPS = loaded.fps
            frames = loaded.frames
            return
        }
        let resolved = meta.actions?[action] != nil ? action : "idle"
        guard let spec = meta.actions?[resolved] else { return }
        currentAction = resolved
        let tempo = meta.tempo ?? Self.tempos[selectedID] ?? 1.0
        let cappedTempo = min(max(tempo, 0.7), 1.2)
        currentFPS = min(max(1, spec.fps * cappedTempo), resolved == "drag" ? 8 : 12)
        var loaded: [UIImage] = []
        for index in 0..<spec.frames {
            let name = String(format: "%03d.png", index)
            let url = dir.appendingPathComponent("frames/\(resolved)/\(name)")
            if let image = UIImage(contentsOfFile: url.path) {
                loaded.append(image)
            }
        }
        frames = loaded
    }

    /// Codex Pets 图集全部行（v1.4.1 解锁）：行序 idle/running-right/
    /// running-left/waving/jumping/failed/waiting/running/review，
    /// v2 再加 16 方向 look（行 9-10，顺时针自上 0° 起每 22.5°）。
    /// 帧数与 fps 按图集规范逐行时序折算（idle 6 帧/1100ms、
    /// running± 8/1060、waving 4/700、jumping 5/840、failed 8/1220、
    /// waiting 6/1010、running 6/820、review 6/1030）。
    /// 旧状态名保留别名：drag=failed、dock=waiting、tap=waving、
    /// update=review、downloading=running、done=jumping、sleep=idle 慢速。
    private nonisolated static func atlasFrames(
        dir: URL, meta: PetPackMeta, action: String
    ) -> (frames: [UIImage], fps: Double) {
        // (行, 帧数, fps)
        let rows: [String: (Int, Int, Double)] = [
            "idle": (0, 6, 5.5),
            "running-right": (1, 8, 7.5), "running-left": (2, 8, 7.5),
            "waving": (3, 4, 5.7), "jumping": (4, 5, 6),
            "failed": (5, 8, 6.6), "waiting": (6, 6, 5.9),
            "running": (7, 6, 7.3), "review": (8, 6, 5.8),
            "drag": (5, 8, 6.6), "dock": (6, 6, 5.9),
            "tap": (3, 4, 5.7), "update": (8, 6, 5.8),
            "downloading": (7, 6, 7.3), "done": (4, 5, 6),
            "sleep": (0, 6, 2),
        ]
        let sheetName = meta.spritesheet ?? "spritesheet.webp"
        let sheetURL = dir.appendingPathComponent(sheetName)
        // ImageIO 原生解 WebP/PNG。
        guard let source = CGImageSourceCreateWithURL(sheetURL as CFURL, nil),
              let sheet = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return ([], 6) }
        let cellW = meta.cellWidth ?? 192
        let cellH = meta.cellHeight ?? 208
        func cell(row: Int, col: Int) -> UIImage? {
            let rect = CGRect(x: col * cellW, y: row * cellH,
                              width: cellW, height: cellH)
            return sheet.cropping(to: rect).map(UIImage.init(cgImage:))
        }
        // look：16 方向姿势轮播（设置预览）；look-N：单个方向定格。
        if action == "look" || action.hasPrefix("look-") {
            guard (meta.spriteVersion ?? 1) >= 2,
                  sheet.height >= cellH * 11 else {
                // v1 图集无 look 行，回退 idle。
                let (row, count, fps) = rows["idle"]!
                return ((0..<count).compactMap { cell(row: row, col: $0) }, fps)
            }
            if action == "look" {
                return ((0..<16).compactMap {
                    cell(row: 9 + $0 / 8, col: $0 % 8)
                }, 4)
            }
            let index = min(max(Int(action.dropFirst(5)) ?? 0, 0), 15)
            if let frame = cell(row: 9 + index / 8, col: index % 8) {
                return ([frame], 1)
            }
            return ([], 1)
        }
        let (row, count, fps) = rows[action] ?? rows["idle"]!
        return ((0..<count).compactMap { cell(row: row, col: $0) }, fps)
    }
}

// MARK: - 悬浮层（v1.3.9 UIKit 独立窗口重构，v1.3.10 穿透修复）
// 借鉴 LCUpdateChecker 的机制与参数（keyWindow 悬浮 + 原生帧动画 +
// 吸边留 40% + 定时探头），不拷贝其代码：独立 UIWindow 高于主窗，
// hitTest 只在宠物图区域返回、其余全部穿透，绕开 SwiftUI overlay
// 两次命中坑（全屏拦截 / offset 点不到）。
// v1.3.10 根因：hitTest 只写在 root view 上不够——UIWindow 默认
// hitTest 在子视图未命中时返回窗口本身，触摸被宠物窗口整窗吞掉，
// 底层 UI 无法滑动/点击。穿透必须写在 Window 层：宠物图外返回
// nil，触摸才落到下层主窗口。

struct PetOverlayView: View {
    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .task {
                PetManager.shared.startIfNeeded()
                PetWindowController.shared.start()
            }
    }
}

private final class PassthroughViewController: UIViewController {
    weak var petView: UIView?
    override func loadView() {
        let v = PassthroughView()
        v.backgroundColor = .clear
        v.isOpaque = false
        view = v
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        (view as? PassthroughView)?.petView = petView
        PetWindowController.shared.layoutPet()
    }
}

private final class PassthroughView: UIView {
    weak var petView: UIView?
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let petView, !petView.isHidden,
              petView.frame.contains(point) else { return nil }
        return petView
    }
}

/// 穿透窗口：hitTest 在 Window 层把关。点在宠物图内返回宠物视图，
/// 图外一律返回 nil——触摸落到下层主窗口，列表滑动/按钮/TabBar
/// 全部可用。这是 v1.3.10 的关键修复（只在 root view 返回 nil 时，
/// UIWindow 默认实现会把窗口本身当作命中视图吞掉触摸）。
private final class PassthroughWindow: UIWindow {
    weak var petView: UIView?
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let petView, !petView.isHidden, petView.alpha > 0.01,
              petView.isUserInteractionEnabled else { return nil }
        // 严格按宠物图自身坐标判定（含拖动缩放/倾斜变换），不扩大。
        let local = petView.convert(point, from: self)
        guard petView.point(inside: local, with: event) else { return nil }
        return petView
    }
}

@MainActor
final class PetWindowController: NSObject {
    static let shared = PetWindowController()
    private let pet = PetManager.shared
    private var window: UIWindow?
    private let petView = UIImageView()
    private let bubbleLabel = UILabel()
    private var timer: Timer?
    private var started = false

    private var posX: Double {
        get { UserDefaults.standard.object(forKey: "petPosX") as? Double ?? 0.86 }
        set { UserDefaults.standard.set(newValue, forKey: "petPosX") }
    }
    private var posY: Double {
        get { UserDefaults.standard.object(forKey: "petPosY") as? Double ?? 0.72 }
        set { UserDefaults.standard.set(newValue, forKey: "petPosY") }
    }
    private var dockEdge: Int {
        get { UserDefaults.standard.integer(forKey: "petDockEdge") }
        set { UserDefaults.standard.set(newValue, forKey: "petDockEdge") }
    }

    private var isDragging = false
    private var dragStartCenter: CGPoint = .zero
    private var tapUntil = Date.distantPast
    private var doneUntil = Date.distantPast
    private var lastInteraction = Date()
    private var lastPeek = Date()
    private var peeking = false
    private var keyboardHeight: CGFloat = 0
    private var shownAction = ""
    private var shownPetID = ""
    private var lastCompletedSeen: String?
    private var jumpTask: Task<Void, Never>?
    // v1.4.1 行为引擎：空闲随机自主行为，事件优先打断。
    private var behaviorAction = "idle"
    private var behaviorUntil = Date.distantPast
    private var nextBehaviorAt = Date()
    private var walkTargetX: CGFloat?
    private var forcedWalkDirection: Int?
    private var tapAction = "waving"
    private var landUntil = Date.distantPast
    private var sleepUntil = Date.distantPast
    private var lastTapPoint: CGPoint?
    private var eventBubbleText: String?
    private var eventBubbleUntil = Date.distantPast
    private var updateBubbleShown = false

    private var petSize: CGFloat {
        let wide = window?.traitCollection.horizontalSizeClass == .regular
            && window?.traitCollection.verticalSizeClass == .regular
        return wide ? 264 : 208 // 放大一倍（sngx 定版）
    }

    func start() {
        guard !started else { return }
        started = true
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else {
            started = false
            return
        }
        let win = PassthroughWindow(windowScene: scene)
        win.frame = scene.coordinateSpace.bounds
        win.windowLevel = .normal + 1
        win.backgroundColor = .clear
        win.isOpaque = false
        win.petView = petView
        // 不 makeKey：只显示不抢焦点，键盘/输入框归主窗口。
        let vc = PassthroughViewController()
        win.rootViewController = vc
        petView.contentMode = .scaleAspectFit
        petView.isUserInteractionEnabled = true
        petView.layer.shadowColor = UIColor.black.cgColor
        petView.layer.shadowOpacity = 0.12
        petView.layer.shadowRadius = 8
        petView.layer.shadowOffset = CGSize(width: 0, height: 4)
        petView.accessibilityLabel = "桌宠"
        petView.accessibilityTraits = .button
        vc.view.addSubview(petView)
        vc.petView = petView
        bubbleLabel.font = .preferredFont(forTextStyle: .caption1)
        bubbleLabel.numberOfLines = 0
        bubbleLabel.textAlignment = .center
        bubbleLabel.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.95)
        bubbleLabel.layer.cornerRadius = 12
        bubbleLabel.layer.masksToBounds = true
        bubbleLabel.isHidden = true
        bubbleLabel.isUserInteractionEnabled = false
        vc.view.addSubview(bubbleLabel)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        petView.addGestureRecognizer(pan)
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.require(toFail: pan)
        petView.addGestureRecognizer(tap)
        window = win
        win.isHidden = false
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardChanged(_:)),
            name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardChanged(_:)),
            name: UIResponder.keyboardWillHideNotification, object: nil)
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tick()
    }

    @objc private func keyboardChanged(_ note: Notification) {
        if note.name == UIResponder.keyboardWillShowNotification,
           let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect {
            keyboardHeight = frame.height
        } else {
            keyboardHeight = 0
        }
        layoutPet()
    }

    func layoutPet() {
        guard let window, !isDragging else { return }
        let size = window.bounds.size
        guard size.width > 0 else { return }
        let half = petSize / 2
        var x = CGFloat(posX) * size.width
        var y = CGFloat(posY) * size.height
        if dockEdge != 0, !peeking, !UIAccessibility.isReduceMotionEnabled {
            x = dockEdge == 1 ? -half + petSize * 0.4
                              : size.width + half - petSize * 0.4
        }
        let wide = petSize > 208
        let minY = half + 8
        let maxY = size.height - half - (wide ? 16 : 64) - keyboardHeight
        y = min(max(y, minY), max(minY, maxY))
        if dockEdge == 0 || peeking {
            let minX = wide ? half + 280 : half + 4
            x = min(max(x, min(minX, size.width - half)), size.width - half - 4)
        }
        petView.frame = CGRect(x: x - half, y: y - half,
                               width: petSize, height: petSize)
        petView.alpha = dockEdge != 0 && !peeking ? 0.9 : 1
        bubbleLabel.frame = CGRect(x: x - 110, y: y - half - 64,
                                   width: 220, height: 56)
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let window else { return }
        let translation = gesture.translation(in: window)
        switch gesture.state {
        case .began:
            isDragging = true
            sleepUntil = .distantPast
            walkTargetX = nil
            behaviorAction = "idle"
            dockEdge = 0
            peeking = false
            dragStartCenter = petView.center
            lastInteraction = Date()
            applyAction("failed")
        case .changed:
            petView.center = CGPoint(x: dragStartCenter.x + translation.x,
                                     y: dragStartCenter.y + translation.y)
            let tilt = min(max(Double(translation.x) * 0.03, -6), 6)
            petView.transform = CGAffineTransform(scaleX: 1.03, y: 1.03)
                .rotated(by: CGFloat(tilt * .pi / 180))
            lastInteraction = Date()
        case .ended, .cancelled:
            isDragging = false
            petView.transform = .identity
            let size = window.bounds.size
            posX = Double(min(max(petView.center.x / size.width, 0.05), 0.95))
            posY = Double(min(max(petView.center.y / size.height, 0.08), 0.92))
            lastInteraction = Date()
            lastPeek = Date()
            dockEdge = posX < 0.18 ? 1 : (posX > 0.82 ? 2 : 0)
            landUntil = Date().addingTimeInterval(0.9) // 放下 jumping 落地
            nextBehaviorAt = landUntil.addingTimeInterval(
                Double.random(in: 1.5...4))
            UIView.animate(withDuration: 0.35, delay: 0,
                           usingSpringWithDamping: 0.8,
                           initialSpringVelocity: 0) { self.layoutPet() }
            tick()
        default:
            break
        }
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        lastInteraction = Date()
        sleepUntil = .distantPast
        if let window { lastTapPoint = gesture.location(in: window) }
        if pet.bubbleText != nil {
            pet.bubbleText = nil
            bubbleLabel.isHidden = true
            return
        }
        if dockEdge != 0, !peeking {
            peeking = true
            lastPeek = Date()
            UIView.animate(withDuration: 0.3) { self.layoutPet() }
            tick()
            return
        }
        // 先播点按动作（可感知），有更新再跳更新页。
        tapAction = Bool.random() ? "waving" : "jumping"
        tapUntil = Date().addingTimeInterval(tapAction == "waving" ? 1.4 : 1.2)
        walkTargetX = nil
        applyAction(tapAction)
        if !LibraryStore.shared.updatesAvailable.isEmpty {
            jumpTask?.cancel()
            jumpTask = Task {
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard !Task.isCancelled else { return }
                AppSettings.shared.selectedTab = 3
            }
        }
    }

    private func applyAction(_ action: String) {
        pet.setAction(action)
        guard shownAction != pet.currentAction || shownPetID != pet.selectedID
                || petView.animationImages?.count != pet.frames.count else { return }
        shownAction = pet.currentAction
        shownPetID = pet.selectedID
        petView.stopAnimating()
        if UIAccessibility.isReduceMotionEnabled || pet.frames.count <= 1 {
            petView.animationImages = nil
            petView.image = pet.frames.first
        } else {
            petView.animationImages = pet.frames
            petView.animationDuration = Double(pet.frames.count) / max(1, pet.currentFPS)
            petView.animationRepeatCount = 0
            petView.image = pet.frames.first
            petView.startAnimating()
        }
    }

    /// 行为引擎（v1.4.1）：图集全部行解锁。
    /// 事件优先级：drag(failed) > done(jumping) > tap(随机 waving/jumping)
    /// > 落地 jumping > downloading(running) > update(review+气泡)
    /// > dock(waiting+探头) > sleep > 自主行为随机调度
    /// （idle/左右走动/waving/jumping/waiting/review/look/running/failed）。
    private func tick() {
        guard let window else { return }
        let visible = pet.isEnabled && !pet.frames.isEmpty
        window.isHidden = !visible
        petView.isHidden = !visible
        guard visible else { return }
        if UIApplication.shared.applicationState == .active {
            petView.startAnimating()
        } else {
            petView.stopAnimating()
            return
        }
        let now = Date()
        bubbleLabel.text = pet.bubbleText
            ?? (now < eventBubbleUntil ? eventBubbleText : nil)
        bubbleLabel.isHidden = bubbleLabel.text == nil
        if let message = DownloadManager.shared.lastCompletedMessage,
           message != lastCompletedSeen {
            lastCompletedSeen = message
            doneUntil = now.addingTimeInterval(3)
            walkTargetX = nil
        }
        if dockEdge != 0, !isDragging, !UIAccessibility.isReduceMotionEnabled {
            if peeking, now.timeIntervalSince(lastPeek) > 2.4 {
                peeking = false
                lastPeek = now
                UIView.animate(withDuration: 0.3) { self.layoutPet() }
            } else if !peeking, now.timeIntervalSince(lastPeek) > 8 {
                peeking = true
                lastPeek = now
                UIView.animate(withDuration: 0.3) { self.layoutPet() }
            }
        }
        let downloading = !DownloadManager.shared.progressByURL.isEmpty
        let hasUpdate = !LibraryStore.shared.updatesAvailable.isEmpty
        if hasUpdate, !updateBubbleShown, pet.bubbleText == nil {
            updateBubbleShown = true
            eventBubbleText = "有更新啦，点我去看看～"
            eventBubbleUntil = now.addingTimeInterval(4)
        }
        if !hasUpdate { updateBubbleShown = false }

        let action: String
        if isDragging {
            action = "failed"
        } else if now < doneUntil {
            action = "jumping"
        } else if now < tapUntil {
            action = tapAction
        } else if now < landUntil {
            action = "jumping"
        } else if downloading {
            walkTargetX = nil
            action = "running"
        } else if hasUpdate {
            walkTargetX = nil
            action = "review"
        } else if dockEdge != 0 {
            walkTargetX = nil
            action = "waiting"
        } else if UIAccessibility.isReduceMotionEnabled || keyboardHeight > 0 {
            walkTargetX = nil
            action = "idle"
        } else if now.timeIntervalSince(lastInteraction) > 180 {
            // 久无操作睡觉一会儿（Zzz 气泡），睡醒重置计时继续自主活动。
            if sleepUntil == .distantPast {
                sleepUntil = now.addingTimeInterval(Double.random(in: 15...30))
                eventBubbleText = "Zzz…"
                eventBubbleUntil = sleepUntil
            }
            if now < sleepUntil {
                walkTargetX = nil
                action = "sleep"
            } else {
                sleepUntil = .distantPast
                lastInteraction = now
                nextBehaviorAt = now.addingTimeInterval(1)
                action = "idle"
            }
        } else {
            action = autonomousAction(now: now)
        }
        applyAction(action)
        if !isDragging { layoutPet() }
    }

    /// 空闲自主行为：随机间隔、加权随机选动作，不机械循环。
    private func autonomousAction(now: Date) -> String {
        // 走动进行中：按慢速横向移动，到目标/边停下（到边转身再走）。
        if let target = walkTargetX, let window {
            let width = window.bounds.width
            let step = CGFloat(34.0 * 0.1 / max(width, 1)) // 34pt/s 慢走
            let current = CGFloat(posX)
            if abs(target - current) <= step {
                posX = Double(target)
                walkTargetX = nil
                let half = petSize / 2
                let minRatio = (half + 4) / width
                if target <= minRatio + 0.01 {
                    forcedWalkDirection = 1
                    nextBehaviorAt = now.addingTimeInterval(
                        Double.random(in: 0.6...1.5))
                } else if target >= 1 - minRatio - 0.01 {
                    forcedWalkDirection = -1
                    nextBehaviorAt = now.addingTimeInterval(
                        Double.random(in: 0.6...1.5))
                } else {
                    nextBehaviorAt = now.addingTimeInterval(
                        Double.random(in: 2...6))
                }
                behaviorAction = "idle"
                behaviorUntil = nextBehaviorAt
                return "idle"
            }
            posX = Double(current + (target > current ? step : -step))
            return target > current ? "running-right" : "running-left"
        }
        if now < behaviorUntil, behaviorUntil != .distantFuture { return behaviorAction }
        if now < nextBehaviorAt { return "idle" }
        startBehavior(now: now)
        return behaviorAction
    }

    private func startBehavior(now: Date) {
        // 到边转身：强制反方向走一段。
        if let direction = forcedWalkDirection {
            forcedWalkDirection = nil
            beginWalk(direction: direction, now: now)
            return
        }
        // 加权池：idle3 走动3 look3 waving2 jumping2 waiting2 review2
        // running1 failed1（偶尔摔倒）。
        let pool: [(String, Int)] = [
            ("idle", 3), ("walk", 3), ("look", 3), ("waving", 2),
            ("jumping", 2), ("waiting", 2), ("review", 2),
            ("running", 1), ("failed", 1),
        ]
        var pick = Int.random(in: 0..<pool.reduce(0) { $0 + $1.1 })
        var chosen = "idle"
        for (name, weight) in pool {
            if pick < weight { chosen = name; break }
            pick -= weight
        }
        switch chosen {
        case "walk":
            // 朝空间大的一侧或随机方向走 60–160pt。
            let direction = posX < 0.35 ? 1 : (posX > 0.65 ? -1
                : (Bool.random() ? 1 : -1))
            beginWalk(direction: direction, now: now)
        case "look":
            behaviorAction = "look-\(lookDirectionIndex())"
            behaviorUntil = now.addingTimeInterval(Double.random(in: 2...4))
        case "idle":
            behaviorAction = "idle"
            behaviorUntil = now.addingTimeInterval(Double.random(in: 2.5...5))
        case "waving", "jumping":
            behaviorAction = chosen
            behaviorUntil = now.addingTimeInterval(Double.random(in: 1.4...2.8))
        case "failed":
            behaviorAction = "failed"
            behaviorUntil = now.addingTimeInterval(Double.random(in: 1...1.6))
        default: // waiting / review / running
            behaviorAction = chosen
            behaviorUntil = now.addingTimeInterval(Double.random(in: 2...3.5))
        }
        nextBehaviorAt = behaviorUntil.addingTimeInterval(
            Double.random(in: 1...4))
    }

    private func beginWalk(direction: Int, now: Date) {
        guard let window else { return }
        let width = window.bounds.width
        let half = petSize / 2
        let wide = petSize > 208
        let minX = (wide ? half + 280 : half + 4) / width
        let maxX = 1 - (half + 4) / width
        let distance = CGFloat.random(in: 60...160) / width
        let target = min(max(CGFloat(posX)
            + CGFloat(direction) * distance, minX), maxX)
        guard abs(target - CGFloat(posX)) > 0.02 else {
            behaviorAction = "idle"
            behaviorUntil = now.addingTimeInterval(2)
            nextBehaviorAt = behaviorUntil
            return
        }
        walkTargetX = target
        behaviorAction = direction > 0 ? "running-right" : "running-left"
        behaviorUntil = .distantFuture
    }

    /// look 方向：看向最近点按位置，没有则看屏幕中心。
    /// 图集 16 方向顺时针自上（0°=上），每 22.5° 一档。
    private func lookDirectionIndex() -> Int {
        guard let window else { return 0 }
        let target = lastTapPoint
            ?? CGPoint(x: window.bounds.width / 2,
                       y: window.bounds.height / 2)
        let dx = target.x - petView.center.x
        let dy = target.y - petView.center.y
        guard hypot(dx, dy) > 30 else { return 8 } // 太近看下方/正面
        var degrees = atan2(Double(dx), Double(-dy)) * 180 / .pi
        if degrees < 0 { degrees += 360 }
        return Int((degrees / 22.5).rounded()) % 16
    }
}

// MARK: - 设置页

struct PetSettingsView: View {
    @ObservedObject private var pet = PetManager.shared
    @State private var isLoading = false
    @State private var query = ""
    @State private var category = "全部"
    @State private var workFilter: String?
    @State private var vendorFilter: String?
    @State private var licenseFilter: String?
    @State private var onlyDownloaded = false
    @State private var sort = "推荐"

    private let categories = ["全部", "推荐", "AI娘", "动漫", "游戏",
                              "原创", "吉祥物", "动物"]
    private let sorts = ["推荐", "最新", "名称", "大小"]

    private var filtered: [PetManifestEntry] {
        var list = pet.manifest
        if category == "推荐" {
            list = list.filter { $0.recommendedWeight > 0 }
        } else if category != "全部" {
            list = list.filter { $0.categoryName == category }
        }
        if let workFilter { list = list.filter { $0.workName == workFilter } }
        if let vendorFilter {
            list = list.filter { $0.vendorName == vendorFilter }
        }
        if let licenseFilter {
            list = list.filter { $0.licenseName == licenseFilter }
        }
        if onlyDownloaded {
            list = list.filter { pet.installedVersions[$0.id] != nil }
        }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            list = list.filter { $0.searchText.contains(q) }
        }
        switch sort {
        case "名称":
            list.sort { $0.name.localizedCompare($1.name) == .orderedAscending }
        case "大小":
            list.sort { ($0.size ?? 0) < ($1.size ?? 0) }
        case "最新":
            list.sort { $0.version > $1.version }
        default:
            list.sort { $0.recommendedWeight > $1.recommendedWeight }
        }
        // 已下载置顶（当前使用中再优先），组内保持所选排序。
        return list.sorted { a, b in
            let rank: (PetManifestEntry) -> Int = { entry in
                if entry.id == pet.selectedID && pet.isEnabled { return 0 }
                return pet.installedVersions[entry.id] != nil ? 1 : 2
            }
            return rank(a) < rank(b)
        }
    }

    private func options(_ key: (PetManifestEntry) -> String) -> [String] {
        Array(Set(pet.manifest.map(key))).sorted()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Toggle("开启桌宠", isOn: Binding(
                    get: { pet.isEnabled },
                    set: { pet.setEnabled($0) }))
                Text("桌宠在 App 内悬浮陪伴：空闲会自己走动、挥手、跳跃、思考、看向你点过的地方；可拖拽、吸边探头，有更新会提醒，下载时忙碌。素材按需下载，不占用 App 本体体积；关闭后不会自动开启。")
                    .font(.caption).foregroundStyle(.secondary)
                if let error = pet.downloadError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                if pet.isSelectedInstalled {
                    Text("动作预览（点动作名即播放）").font(.headline)
                    PetActionPreviewView()
                }
                categoryBar
                filterBar
                if pet.manifest.isEmpty {
                    if let error = pet.manifestError {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                        Button("重试") { Task { await reload() } }
                    } else {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("正在加载桌宠清单…")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } else if filtered.isEmpty {
                    Text("没有符合条件的桌宠，换个关键词或清除筛选试试。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("共 \(filtered.count) 只 · 已下载置顶")
                        .font(.caption).foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150),
                                                  spacing: 12)],
                              spacing: 12) {
                        ForEach(filtered) { entry in
                            NavigationLink {
                                PetDetailView(entry: entry)
                            } label: {
                                petCard(entry)
                            }
                            .buttonStyle(.plain)
                            .onAppear { prefetchAdjacent(of: entry) }
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("桌宠商店")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query,
                    prompt: "搜中文名 / 作品 / 厂商 / 标签")
        .task { await reload() }
        .refreshable { await reload() }
    }

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(categories, id: \.self) { item in
                    Button(item) { category = item }
                        .buttonStyle(.bordered)
                        .tint(category == item ? .accentColor : .secondary)
                        .controlSize(.small)
                }
            }
        }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterMenu(title: workFilter ?? "作品",
                           values: options { $0.workName },
                           selection: $workFilter)
                filterMenu(title: vendorFilter ?? "厂商/来源",
                           values: options { $0.vendorName },
                           selection: $vendorFilter)
                filterMenu(title: licenseFilter ?? "授权",
                           values: options { $0.licenseName },
                           selection: $licenseFilter)
                Button(onlyDownloaded ? "已下载 ✓" : "已下载") {
                    onlyDownloaded.toggle()
                }
                .buttonStyle(.bordered)
                .tint(onlyDownloaded ? .accentColor : .secondary)
                .controlSize(.small)
                Menu("排序：\(sort)") {
                    ForEach(sorts, id: \.self) { item in
                        Button(item) { sort = item }
                    }
                }
                .buttonStyle(.bordered).controlSize(.small)
                if workFilter != nil || vendorFilter != nil
                    || licenseFilter != nil || onlyDownloaded {
                    Button("清除筛选") {
                        workFilter = nil; vendorFilter = nil
                        licenseFilter = nil; onlyDownloaded = false
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }
            }
        }
    }

    private func filterMenu(title: String, values: [String],
                            selection: Binding<String?>) -> some View {
        Menu(title) {
            Button("全部") { selection.wrappedValue = nil }
            ForEach(values, id: \.self) { value in
                Button(value) { selection.wrappedValue = value }
            }
        }
        .buttonStyle(.bordered).controlSize(.small)
    }

    @ViewBuilder
    private func petCard(_ entry: PetManifestEntry) -> some View {
        let installed = pet.installedVersions[entry.id] != nil
        let isCurrent = pet.selectedID == entry.id && pet.isEnabled
        VStack(alignment: .leading, spacing: 6) {
            PetPreviewImage(entry: entry,
                            localPreviewURL: pet.localPreviewURL(for: entry))
                .frame(height: 110)
                .frame(maxWidth: .infinity)
            HStack(spacing: 6) {
                Text(entry.name).font(.headline).lineLimit(1)
                if isCurrent {
                    Badge(text: "使用中", color: .green)
                } else if installed {
                    Badge(text: "已下载", color: .blue)
                }
                if pet.hasUpdate(entry) {
                    Badge(text: "可更新", color: .orange)
                }
            }
            Text("\(entry.workName) · \(entry.categoryName)")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text("\(Format.fileSize(entry.size ?? 0)) · v\(entry.version)")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(10)
        .background(Color.secondary.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 14))
    }

    private func reload() async {
        guard !isLoading else { return }
        isLoading = true
        await pet.loadManifest()
        isLoading = false
    }

    /// 懒加载预取相邻（v1.5.2）：卡片出现时低优先级预取其后 8 只、
    /// 前 2 只的预览进缓存，滑动时大概率已就绪；已缓存/在途的自动跳过，
    /// 预取不抢可见卡片的带宽（见 PetPreviewLoader 优先级闸门）。
    private func prefetchAdjacent(of entry: PetManifestEntry) {
        let list = filtered
        guard let index = list.firstIndex(where: { $0.id == entry.id })
        else { return }
        let lower = max(0, index - 2)
        let upper = min(list.count, index + 9)
        guard lower < upper else { return }
        let neighbors = Array(list[lower..<upper])
            .filter { $0.id != entry.id }
        PetPreviewLoader.shared.prefetch(items: neighbors.map {
            (entry: $0, localPreviewURL: pet.localPreviewURL(for: $0))
        })
    }
}

/// 桌宠详情：大预览、动作预览（已下载）、署名授权、下载/启用/删除。
private struct PetDetailView: View {
    let entry: PetManifestEntry
    @ObservedObject private var pet = PetManager.shared

    var body: some View {
        let installed = pet.installedVersions[entry.id] != nil
        let isCurrent = pet.selectedID == entry.id && pet.isEnabled
        List {
            Section {
                PetPreviewImage(entry: entry,
                                localPreviewURL: pet.localPreviewURL(for: entry))
                    .frame(height: 220)
                    .frame(maxWidth: .infinity)
                if let persona = entry.persona {
                    Text(persona).font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if let description = entry.description {
                    Text(description).font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("信息") {
                LabeledContent("中文名", value: entry.name)
                if let englishName = entry.englishName {
                    LabeledContent("英文名", value: englishName)
                }
                LabeledContent("分类", value: entry.categoryName)
                LabeledContent("作品", value: entry.workName)
                LabeledContent("厂商/来源", value: entry.vendorName)
                if let author = entry.author {
                    LabeledContent("作者", value: author)
                }
                LabeledContent("授权", value: entry.licenseName)
                if let tags = entry.tags, !tags.isEmpty {
                    LabeledContent("标签", value: tags.joined(separator: "、"))
                }
                LabeledContent("素材包",
                               value: "\(Format.fileSize(entry.size ?? 0)) · v\(entry.version)")
                if let spriteVersion = entry.spriteVersion {
                    LabeledContent("图集版本",
                                   value: spriteVersion >= 2
                                       ? "v2（含16方向看向）" : "v1")
                }
                if installed {
                    LabeledContent("本地占用",
                                   value: Format.fileSize(
                                       pet.installedSize(entry.id)))
                }
                if let credit = entry.credit {
                    Text(credit).font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if installed {
                Section("动作预览") {
                    PetActionPreviewView(entryID: entry.id)
                }
            }
            Section {
                if pet.downloadingID == entry.id {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("下载中…")
                    }
                } else {
                    Button(isCurrent ? "使用中"
                           : (installed ? "使用这个形象" : "下载并使用")) {
                        pet.setEnabled(true)
                        Task { await pet.select(entry) }
                    }
                    .disabled(isCurrent)
                    if pet.hasUpdate(entry) {
                        Button("更新素材") {
                            Task { await pet.download(entry, silent: false) }
                        }
                    }
                    if installed {
                        Button("删除本地素材", role: .destructive) {
                            if pet.selectedID == entry.id {
                                pet.setEnabled(false)
                            }
                            pet.deleteInstalled(entry)
                        }
                    }
                }
                if let error = pet.downloadError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(entry.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 预览图加载（v1.5.2 镜像竞速 + 本地缓存 + 懒预取）
// 旧实现：单镜像顺序试（自定义/内置第一条 → 直连），只靠 URLCache，
// 直连条目每张卡都要拉整张图集（约 2MB）裁首格，商店滑动明显卡顿。
// 新实现四层：
// 1. 本地素材包 preview.png（已下载且版本一致时零联网）；
// 2. 内存缓存 NSCache + 磁盘缓存（Application Support/pet-preview-cache，
//    上限 80MB 按最旧淘汰；直连条目只存裁好的首格 PNG，不存整张图集）；
// 3. 镜像前缀竞速：自定义前缀 + 3 条内置镜像 + 直连错峰 300ms 依次
//    加入竞速，先成功者胜出并取消其余（错峰避免每张图同时对全部
//    镜像开连接、打爆镜像站单 IP 并发限制）；
// 4. 并发闸门：同时最多 8 个预览请求，可见卡片优先于相邻预取；
//    同一预览在途请求去重，列表滚动重复出现不重复下载。

private enum PetPreviewPriority {
    case visible
    case prefetch
}

/// 预览请求并发闸门：限总并发，可见请求插队到预取前面。
private actor PetPreviewFetchGate {
    private let limit: Int
    private var active = 0
    private var waiters: [(priority: PetPreviewPriority,
                           continuation: CheckedContinuation<Void, Never>)] = []

    init(limit: Int) {
        self.limit = limit
    }

    func acquire(_ priority: PetPreviewPriority) async {
        if active < limit, waiters.isEmpty {
            active += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append((priority: priority, continuation: continuation))
        }
    }

    func release() {
        // 名额直接转给等待者（可见优先），active 不变；
        // 无人等待才真正释放。
        if let index = waiters.firstIndex(where: { $0.priority == .visible })
            ?? waiters.indices.first {
            waiters.remove(at: index).continuation.resume()
        } else {
            active = max(0, active - 1)
        }
    }
}

private final class PetPreviewLoader {
    static let shared = PetPreviewLoader()

    private let gate = PetPreviewFetchGate(limit: 8)
    private let memory = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var prefetchPending: [(entry: PetManifestEntry,
                                   localPreviewURL: URL?)] = []
    private var prefetchActive = 0

    private init() {
        memory.countLimit = 160
        memory.totalCostLimit = 48 * 1024 * 1024
    }

    /// 取预览图：内存 → 本地素材包 → 磁盘缓存 → 镜像竞速联网。
    /// 同一预览并发调用只发一份请求，其余等同一结果。
    func image(entry: PetManifestEntry, localPreviewURL: URL?,
               priority: PetPreviewPriority = .visible) async -> UIImage? {
        let key = Self.cacheKey(for: entry)
        if let cached = memory.object(forKey: key as NSString) {
            return cached
        }
        lock.lock()
        if let existing = inFlight[key] {
            lock.unlock()
            return await existing.value
        }
        let task = Task<UIImage?, Never> { [weak self] in
            guard let self else { return nil }
            return await self.loadUncached(entry: entry,
                                           localPreviewURL: localPreviewURL,
                                           key: key, priority: priority)
        }
        inFlight[key] = task
        lock.unlock()
        let result = await task.value
        lock.lock()
        inFlight[key] = nil
        lock.unlock()
        return result
    }

    /// 相邻预取：低优先级排队，最多 2 只同时预取；
    /// 已缓存/在途/已排队的跳过，快速滑动时只保留最近 24 只待预取。
    func prefetch(items: [(entry: PetManifestEntry, localPreviewURL: URL?)]) {
        lock.lock()
        for item in items {
            let key = Self.cacheKey(for: item.entry)
            if memory.object(forKey: key as NSString) != nil { continue }
            if inFlight[key] != nil { continue }
            if prefetchPending.contains(where: { $0.entry.id == item.entry.id }) {
                continue
            }
            prefetchPending.append(item)
        }
        if prefetchPending.count > 24 {
            prefetchPending.removeFirst(prefetchPending.count - 24)
        }
        lock.unlock()
        pumpPrefetch()
    }

    private func pumpPrefetch() {
        while true {
            lock.lock()
            guard prefetchActive < 2, !prefetchPending.isEmpty else {
                lock.unlock()
                return
            }
            let item = prefetchPending.removeFirst()
            prefetchActive += 1
            lock.unlock()
            Task(priority: .utility) { [weak self] in
                guard let self else { return }
                _ = await self.image(entry: item.entry,
                                     localPreviewURL: item.localPreviewURL,
                                     priority: .prefetch)
                self.lock.lock()
                self.prefetchActive -= 1
                self.lock.unlock()
                self.pumpPrefetch()
            }
        }
    }

    private func loadUncached(entry: PetManifestEntry,
                              localPreviewURL: URL?, key: String,
                              priority: PetPreviewPriority) async -> UIImage? {
        if let localPreviewURL,
           let data = try? Data(contentsOf: localPreviewURL),
           let image = UIImage(data: data) {
            store(image, key: key)
            return image
        }
        if let data = await Self.readDiskCache(key: key),
           let image = UIImage(data: data) {
            store(image, key: key)
            return image
        }
        guard let data = await race(entry: entry, priority: priority),
              let image = UIImage(data: data) else {
            return nil
        }
        store(image, key: key)
        Task.detached(priority: .utility) {
            Self.writeDiskCache(data: data, key: key)
        }
        return image
    }

    private func store(_ image: UIImage, key: String) {
        let pixels = image.size.width * image.size.height
            * image.scale * image.scale
        memory.setObject(image, forKey: key as NSString,
                         cost: max(Int(pixels * 4), 1))
    }

    /// 镜像竞速：候选依次错峰加入，先拿到有效图片者胜出、取消其余。
    /// 返回可直接缓存的数据（直连条目已裁成首格 PNG）。
    private func race(entry: PetManifestEntry,
                      priority: PetPreviewPriority) async -> Data? {
        let candidates = Self.candidates(for: entry.previewURL)
        let cropCell = entry.isDirect
        return await withTaskGroup(of: Data?.self, returning: Data?.self) { group in
            for (index, candidate) in candidates.enumerated() {
                group.addTask { [weak self] in
                    guard let self else { return nil }
                    if index > 0 {
                        try? await Task.sleep(
                            nanoseconds: UInt64(index) * 300_000_000)
                        if Task.isCancelled { return nil }
                    }
                    return await self.fetch(candidate: candidate,
                                            cropCell: cropCell,
                                            priority: priority)
                }
            }
            for await result in group {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            return nil
        }
    }

    private func fetch(candidate: String, cropCell: Bool,
                       priority: PetPreviewPriority) async -> Data? {
        await gate.acquire(priority)
        let result = await fetchGated(candidate: candidate, cropCell: cropCell)
        await gate.release()
        return result
    }

    private func fetchGated(candidate: String, cropCell: Bool) async -> Data? {
        if Task.isCancelled { return nil }
        guard let url = URL(string: candidate) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        // 自有内存/磁盘缓存负责复用，不再叠 URLCache，避免双份占用。
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Getipa (iOS)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared
                .data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              !data.isEmpty, data.count <= 16 * 1024 * 1024,
              let image = UIImage(data: data) else {
            return nil
        }
        // 直连条目预览源是整张图集，只显示/缓存 idle 首格
        // （192×208 / 1536 宽）；尺寸不符时原样返回整图兜底。
        if cropCell, let cg = image.cgImage, cg.width == 1536,
           let cell = cg.cropping(to: CGRect(x: 0, y: 0,
                                             width: 192, height: 208)),
           let png = UIImage(cgImage: cell).pngData() {
            return png
        }
        return data
    }

    /// 竞速候选：自定义镜像前缀（如填了）+ 内置镜像前缀 + 直连兜底；
    /// 展示加速关闭或非 GitHub 链接时只有原地址（与 DisplayMirror 口径一致）。
    private static func candidates(for urlString: String) -> [String] {
        guard DisplayMirror.isEnabled,
              DisplayMirror.isGitHubDisplayHost(urlString) else {
            return [urlString]
        }
        var prefixes: [String] = []
        let custom = (UserDefaults.standard.string(forKey: "mirrorPrefix") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { prefixes.append(custom) }
        for prefix in MirrorExamples.prefixes where !prefixes.contains(prefix) {
            prefixes.append(prefix)
        }
        var result: [String] = []
        for prefix in prefixes {
            let mirrored = MirrorApplier.apply(prefix: prefix, enabled: true,
                                               to: urlString)
            if mirrored != urlString, !result.contains(mirrored) {
                result.append(mirrored)
            }
        }
        result.append(urlString)
        return result
    }

    /// 缓存键含形象版本：清单更新版本后自动换键，不会一直显示旧预览。
    private static func cacheKey(for entry: PetManifestEntry) -> String {
        let raw = "\(entry.id)|\(entry.version)|\(entry.previewURL)|\(entry.isDirect)"
        return SHA256.hash(data: Data(raw.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    // MARK: 磁盘缓存

    private static var diskCacheDirectory: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("pet-preview-cache",
                                           isDirectory: true)
    }

    private static func readDiskCache(key: String) async -> Data? {
        await Task.detached(priority: .utility) {
            let url = diskCacheDirectory.appendingPathComponent(key + ".img")
            // 30 天有效期：上游换图但清单版本没变时到期自愈，
            // 过期按未命中走竞速重新拉取并覆盖。
            if let modified = (try? url.resourceValues(
                    forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate,
               Date().timeIntervalSince(modified) > 30 * 24 * 3600 {
                return nil
            }
            return try? Data(contentsOf: url)
        }.value
    }

    private static func writeDiskCache(data: Data, key: String) {
        let fm = FileManager.default
        let dir = diskCacheDirectory
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: dir.appendingPathComponent(key + ".img"),
                        options: [.atomic])
        pruneDiskCache()
    }

    /// 磁盘缓存上限 80MB，超限按修改时间删最旧的到 64MB 以下。
    private static func pruneDiskCache() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: diskCacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey,
                                         .contentModificationDateKey])
        else { return }
        var entries: [(url: URL, size: Int64, date: Date)] = []
        var total: Int64 = 0
        for url in files {
            let values = try? url.resourceValues(
                forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            total += size
            entries.append((url: url, size: size,
                            date: values?.contentModificationDate
                                ?? .distantPast))
        }
        guard total > 80 * 1024 * 1024 else { return }
        for entry in entries.sorted(by: { $0.date < $1.date }) {
            if total <= 64 * 1024 * 1024 { break }
            try? fm.removeItem(at: entry.url)
            total -= entry.size
        }
    }
}

/// 预览图：走 PetPreviewLoader（镜像竞速 + 内存/磁盘缓存 + 相邻预取）。
private struct PetPreviewImage: View {
    let entry: PetManifestEntry
    /// 已下载且版本一致时的本地 preview.png（零联网）。
    var localPreviewURL: URL? = nil
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.secondary.opacity(0.12))
                    .overlay {
                        Image(systemName: "pawprint.fill")
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .task(id: "\(entry.id)|\(entry.version)") {
            let loaded = await PetPreviewLoader.shared.image(
                entry: entry, localPreviewURL: localPreviewURL)
            if let loaded { image = loaded }
        }
    }
}


/// 动作预览：设置页内播放当前形象各动作，证明动作存在且可感知。
private struct PetActionPreviewView: View {
    var entryID: String? = nil
    @ObservedObject private var pet = PetManager.shared
    @State private var action = "idle"
    @State private var frames: [UIImage] = []
    @State private var fps: Double = 6
    @State private var index = 0
    private let actions: [(String, String)] = [
        ("idle", "待机"), ("running-right", "向右走"),
        ("running-left", "向左走"), ("waving", "挥手"),
        ("jumping", "跳跃"), ("failed", "挣扎/摔倒"),
        ("waiting", "等待歪头"), ("running", "忙碌"),
        ("review", "思考"), ("look", "看向16方向"), ("sleep", "睡觉"),
    ]
    var body: some View {
        VStack(spacing: 10) {
            if !frames.isEmpty {
                Image(uiImage: frames[index % frames.count])
                    .resizable().scaledToFit()
                    .frame(width: 180, height: 180)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72))], spacing: 8) {
                ForEach(actions, id: \.0) { item in
                    Button(item.1) { play(item.0) }
                        .buttonStyle(.bordered)
                        .tint(action == item.0 ? .accentColor : .secondary)
                        .controlSize(.small)
                }
            }
            Text("图集全部动作已解锁：空闲时随机自主待机/左右走动/挥手/跳跃/等待/思考/看向点按处；拖动挣扎、放下跳跃落地、点按随机挥手或跳跃、吸边等待探头、有更新思考提醒（点按跳更新页）、下载中忙碌、完成跳跃庆祝、久无操作睡觉。")
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .onAppear { play(action) }
        .onChange(of: pet.selectedID) { _ in play(action) }
        .task(id: action + pet.selectedID + String(frames.count)) {
            guard frames.count > 1 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(
                    nanoseconds: UInt64(1_000_000_000 / max(1, fps)))
                if !frames.isEmpty { index = (index + 1) % frames.count }
            }
        }
    }
    private func play(_ name: String) {
        action = name
        let loaded = pet.previewFrames(entryID: entryID ?? pet.selectedID, action: name)
        frames = loaded.frames
        fps = loaded.fps
        index = 0
    }
}
