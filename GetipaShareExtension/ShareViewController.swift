import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Share Extension（v1.5.4 全面分享）
//
// 扩展只收集原始条目（URL/文本/文件），不做分类——分类统一在主 App
// ShareImport 一份实现。文件流式落盘到 App Group ShareInbox 批次目录，
// 清单最后原子写入；App Group 不可用时 URL/文本走 inline 降级通道，
// 文件明确提示不支持并给「用 Getipa 打开」兜底。添加源/下载不在扩展内
// 执行，主 App 批量确认页经用户勾选确认后才处理。

final class ShareViewController: UIViewController {

    private let model = ShareModel()
    private var manifest: ShareBatchManifest?
    private var batchDirectory: URL?
    private var pasteboardFiles: [(name: String, data: Data)] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let hosting = UIHostingController(
            rootView: ShareView(model: model,
                                onOpen: { [weak self] in
                                    self?.openMainApp()
                                },
                                onCancel: { [weak self] in
                                    self?.cancel()
                                }))
        addChild(hosting)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        hosting.didMove(toParent: self)

        Task { await collect() }
    }

    // MARK: 收集原始条目（逐项，上限截断明示）

    @MainActor
    private func collect() async {
        let extensionItems = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let providers = extensionItems.flatMap { $0.attachments ?? [] }
        let fallbackText = extensionItems
            .compactMap { $0.attributedContentText?.string }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        let batchID = UUID().uuidString
        var directory: URL?
        if let inbox = ShareGroup.inboxURL {
            let dir = inbox.appendingPathComponent(batchID, isDirectory: true)
            let filesDir = dir.appendingPathComponent("files", isDirectory: true)
            if (try? FileManager.default.createDirectory(
                at: filesDir, withIntermediateDirectories: true)) != nil {
                directory = dir
            }
        }
        batchDirectory = directory

        var items: [ShareRawItem] = []
        var truncated = 0
        var urlCount = 0
        var fileCount = 0
        var seenURLs = Set<String>()

        for (index, provider) in providers.enumerated() {
            model.loadingText = "正在收集分享内容（\(index + 1)/\(providers.count)）…"
            let suggestedName = provider.suggestedName ?? ""
            let suggestedExt = (suggestedName as NSString)
                .pathExtension.lowercased()
            let isSupportedFileName = ["ipa", "tipa", "txt", "md"]
                .contains(suggestedExt)
            let hasURL = provider.hasItemConformingToTypeIdentifier(
                UTType.url.identifier)
            let hasFileURL = provider.hasItemConformingToTypeIdentifier(
                UTType.fileURL.identifier)
            let hasText = provider.hasItemConformingToTypeIdentifier(
                UTType.plainText.identifier)

            if isSupportedFileName || hasFileURL {
                if fileCount >= ShareBatchLimits.maxFiles {
                    truncated += 1
                    continue
                }
                fileCount += 1
                if let item = await collectFile(provider: provider,
                                                directory: directory,
                                                index: fileCount) {
                    items.append(item)
                }
            } else if hasURL {
                if urlCount >= ShareBatchLimits.maxURLs {
                    truncated += 1
                    continue
                }
                if let urlString = await loadURL(provider: provider) {
                    if urlString.hasPrefix("file://") {
                        // 文件 URL 按文件处理（流式落盘）。
                        if fileCount >= ShareBatchLimits.maxFiles {
                            truncated += 1
                            continue
                        }
                        fileCount += 1
                        if let item = await collectFile(
                            provider: provider, directory: directory,
                            index: fileCount) {
                            items.append(item)
                        }
                    } else if seenURLs.insert(urlString.lowercased()).inserted {
                        urlCount += 1
                        items.append(ShareRawItem(kind: .url, value: urlString))
                    }
                }
            } else if hasText, !hasFileLikeType(provider) {
                if let text = await loadText(provider: provider),
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    items.append(ShareRawItem(
                        kind: .text,
                        value: String(text.prefix(
                            ShareBatchLimits.maxInlineTextChars))))
                }
            } else {
                // 图片/其他文件/组合附件：逐项收集，支持与否由文件名判定，
                // 不支持的在主 App 批量页逐项显示原因（事事有回应）。
                if fileCount >= ShareBatchLimits.maxFiles {
                    truncated += 1
                    continue
                }
                fileCount += 1
                if let item = await collectFile(provider: provider,
                                                directory: directory,
                                                index: fileCount) {
                    items.append(item)
                }
            }
        }

        if items.isEmpty, let fallbackText {
            items.append(ShareRawItem(
                kind: .text,
                value: String(fallbackText.prefix(
                    ShareBatchLimits.maxInlineTextChars))))
        }

        // 清单最后原子写入且 isComplete=true，半成品不被主 App 误读。
        let batch = ShareBatchManifest(id: batchID, items: items,
                                       isComplete: true,
                                       truncatedCount: truncated)
        manifest = batch
        if let directory, let data = ShareBatchManifest.encode(batch) {
            try? data.write(
                to: directory.appendingPathComponent("manifest.json"),
                options: .atomic)
        }
        model.items = items
        model.truncatedCount = truncated
        model.isLoading = false
    }

    private func hasFileLikeType(_ provider: NSItemProvider) -> Bool {
        provider.registeredTypeIdentifiers.contains { identifier in
            guard identifier != UTType.plainText.identifier,
                  identifier != UTType.url.identifier,
                  let type = UTType(identifier) else { return false }
            return type.conforms(to: .item) && !type.conforms(to: .text)
        }
    }

    private func loadURL(provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier,
                              options: nil) { item, _ in
                let url = item as? URL
                    ?? (item as? String).flatMap(URL.init(string:))
                continuation.resume(returning: url?.absoluteString)
            }
        }
    }

    private func loadText(provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier,
                              options: nil) { item, _ in
                let text = item as? String
                    ?? (item as? NSAttributedString)?.string
                continuation.resume(returning: text)
            }
        }
    }

    /// 文件流式落盘：loadFileRepresentation 临时文件在回调内复制到批次
    /// 目录（系统级复制，不读入内存，防扩展 120MB 上限被杀）。
    /// 仅 IPA/TIPA/TXT/MD 复制；其他格式只登记不支持，不占空间。
    private func collectFile(provider: NSItemProvider,
                             directory: URL?,
                             index: Int) async -> ShareRawItem? {
        let typeIdentifier = provider.registeredTypeIdentifiers.first {
            UTType($0)?.conforms(to: .item) == true
        } ?? provider.registeredTypeIdentifiers.first
        guard let typeIdentifier else {
            return ShareRawItem(kind: .unsupportedFile,
                                value: provider.suggestedName ?? "未知文件",
                                note: "不支持此文件格式")
        }
        let suggestedName = provider.suggestedName
        return await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(
                forTypeIdentifier: typeIdentifier) { tempURL, _ in
                guard let tempURL else {
                    continuation.resume(returning: ShareRawItem(
                        kind: .unsupportedFile,
                        value: suggestedName ?? "未知文件",
                        note: "文件读取失败"))
                    return
                }
                let rawName = suggestedName ?? tempURL.lastPathComponent
                let fileName = ShareTextTools.sanitizedFileName(rawName)
                let ext = (fileName as NSString).pathExtension.lowercased()
                let size = (try? FileManager.default.attributesOfItem(
                    atPath: tempURL.path)[.size] as? NSNumber)?.int64Value

                guard ["ipa", "tipa", "txt", "md"].contains(ext) else {
                    continuation.resume(returning: ShareRawItem(
                        kind: .unsupportedFile, value: fileName, size: size,
                        note: "不支持此文件格式，仅接受 IPA/TIPA 文件与 TXT/MD 链接清单"))
                    return
                }
                if (ext == "txt" || ext == "md"),
                   let size, size > ShareBatchLimits.maxTextFileBytes {
                    continuation.resume(returning: ShareRawItem(
                        kind: .unsupportedFile, value: fileName, size: size,
                        note: "文件超过 \(ShareBatchLimits.maxTextFileBytes / 1024 / 1024)MB，不读取其中链接"))
                    return
                }
                guard let directory else {
                    // v1.5.6 扩展转存：无 App Group 时经命名剪贴板交接，
                    // 不依赖签名权限，所有人可导入；超上限才降级文档打开。
                    if let size, size > ShareBatchLimits.maxPasteboardFileBytes {
                        continuation.resume(returning: ShareRawItem(
                            kind: .unsupportedFile, value: fileName, size: size,
                            note: "文件超过 100MB，请在文件 App 中用 Getipa 打开该文件"))
                        return
                    }
                    guard let data = try? Data(contentsOf: tempURL) else {
                        continuation.resume(returning: ShareRawItem(
                            kind: .unsupportedFile, value: fileName, size: size,
                            note: "文件读取失败"))
                        return
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self else {
                            continuation.resume(returning: ShareRawItem(
                                kind: .unsupportedFile, value: fileName,
                                size: size, note: "文件转存失败，请重试"))
                            return
                        }
                        let pasteboardIndex = self.pasteboardFiles.count
                        self.pasteboardFiles.append((fileName, data))
                        continuation.resume(returning: ShareRawItem(
                            kind: .file, value: fileName, size: size,
                            pasteboardIndex: pasteboardIndex))
                    }
                    return
                }
                let relativePath = "files/\(index)-\(fileName)"
                let destination = directory.appendingPathComponent(relativePath)
                do {
                    try FileManager.default.copyItem(at: tempURL,
                                                     to: destination)
                    continuation.resume(returning: ShareRawItem(
                        kind: .file, value: fileName,
                        relativePath: relativePath, size: size))
                } catch {
                    continuation.resume(returning: ShareRawItem(
                        kind: .unsupportedFile, value: fileName, size: size,
                        note: "文件保存失败：\(error.localizedDescription)"))
                }
            }
        }
    }

    // MARK: 打开主 App（现代 selector 级联，真实回调判定）

    @MainActor
    private func openMainApp() {
        guard let manifest else { return }
        let url: URL?
        if batchDirectory != nil {
            var components = URLComponents()
            components.scheme = "getipa"
            components.host = "share-import"
            components.queryItems = [URLQueryItem(name: "batch",
                                                  value: manifest.id)]
            url = components.url
        } else {
            // 无 App Group：文件先写入命名剪贴板转存，批次 inline 传递。
            if !pasteboardFiles.isEmpty {
                let pasteboard = UIPasteboard(
                    name: UIPasteboard.Name(ShareBatchLimits.pasteboardName),
                    create: true)
                pasteboard?.setItems(
                    pasteboardFiles.map {
                        [ShareBatchLimits.pasteboardFileType: $0.data,
                         ShareBatchLimits.pasteboardNameType: $0.name]
                    },
                    options: [.expirationDate:
                                Date().addingTimeInterval(3600)])
            }
            url = manifest.inlineRouteURL()
        }
        guard let url else {
            model.errorMessage =
                "分享内容过多无法直接传递，请分批分享，或手动打开 Getipa 后重试。"
            return
        }
        var candidates: [AnyObject] = []
        if let scene = view.window?.windowScene {
            candidates.append(scene)
        }
        var responder: UIResponder? = self
        while let current = responder {
            if current is UIWindowScene || current is UIApplication {
                if !candidates.contains(where: { $0 === current }) {
                    candidates.append(current)
                }
            }
            responder = current.next
        }

        var finished = false
        func finish(_ success: Bool) {
            guard !finished else { return }
            finished = true
            if success {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    [weak self] in self?.complete()
                }
            } else {
                // 批次已落盘保留：手动打开 Getipa 会提示待处理，不丢内容。
                model.errorMessage = batchDirectory != nil
                    ? "无法自动打开 Getipa，内容已保存为待处理，手动打开 Getipa 后继续。"
                    : "无法自动打开 Getipa，请手动打开 Getipa 后重试分享。"
            }
        }

        func attempt(_ index: Int) {
            guard !finished else { return }
            guard index < candidates.count else {
                extensionContext?.open(url) { success in
                    DispatchQueue.main.async { finish(success) }
                }
                return
            }
            var callbackFired = false
            let timeout = DispatchWorkItem {
                guard !callbackFired else { return }
                callbackFired = true
                attempt(index + 1)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: timeout)
            let invoked = invokeOpen(on: candidates[index], url: url) { success in
                DispatchQueue.main.async {
                    guard !callbackFired else { return }
                    callbackFired = true
                    timeout.cancel()
                    if success { finish(true) } else { attempt(index + 1) }
                }
            }
            if !invoked {
                timeout.cancel()
                callbackFired = true
                attempt(index + 1)
            }
        }
        attempt(0)
    }

    private func invokeOpen(on target: AnyObject, url: URL,
                            completion: @escaping (Bool) -> Void) -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        guard let object = target as? NSObject,
              object.responds(to: selector) else {
            return false
        }
        typealias Completion = @convention(block) (Bool) -> Void
        typealias Method = @convention(c) (AnyObject, Selector, URL,
                                           NSDictionary?, Completion?) -> Void
        let method = unsafeBitCast(object.method(for: selector), to: Method.self)
        method(object, selector, url, nil) { success in
            completion(success)
        }
        return true
    }

    private func complete() {
        extensionContext?.completeRequest(returningItems: nil,
                                          completionHandler: nil)
    }

    private func cancel() {
        // 取消则清理未交接批次，避免待处理列表堆积。
        if let batchDirectory {
            try? FileManager.default.removeItem(at: batchDirectory)
        }
        extensionContext?.cancelRequest(
            withError: NSError(domain: "com.sngx.getipa.share",
                               code: NSUserCancelledError))
    }
}

// MARK: - 界面（粗分组展示，分类在主 App）

final class ShareModel: ObservableObject {
    @Published var items: [ShareRawItem] = []
    @Published var truncatedCount = 0
    @Published var isLoading = true
    @Published var loadingText = "正在收集分享内容…"
    @Published var errorMessage: String?
}

struct ShareView: View {
    @ObservedObject var model: ShareModel
    let onOpen: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationView {
            VStack(spacing: 16) {
                if model.isLoading {
                    Spacer()
                    ProgressView(model.loadingText)
                    Spacer()
                } else if model.items.isEmpty {
                    Spacer()
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 44))
                        .foregroundStyle(.secondary)
                    Text("没有可处理的内容")
                        .font(.headline)
                    Text(supportText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Spacer()
                } else {
                    List {
                        Section {
                            ForEach(model.items) { item in
                                HStack(spacing: 12) {
                                    Image(systemName: icon(for: item))
                                        .foregroundStyle(.blue)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(title(for: item))
                                            .font(.subheadline)
                                            .lineLimit(2)
                                        if let note = item.note {
                                            Text(note)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(3)
                                        }
                                    }
                                }
                            }
                            if model.truncatedCount > 0 {
                                Text("另有 \(model.truncatedCount) 项超过单批上限，未收集，请分批分享。")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        } header: {
                            Text("已收集 \(model.items.count) 项")
                        } footer: {
                            Text(supportText)
                        }
                    }
                    .listStyle(.insetGrouped)
                    Button {
                        onOpen()
                    } label: {
                        Text("在 Getipa 中处理")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.horizontal)
                }

                if let errorMessage = model.errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
            }
            .padding(.vertical)
            .navigationTitle("Getipa")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
            }
        }
    }

    private var supportText: String {
        "支持 IPA/TIPA 文件导入、TXT/MD 链接清单、GitHub 仓库/Release、软件源与 IPA 直链；打开 Getipa 后勾选确认再处理，不会静默执行。"
    }

    private func icon(for item: ShareRawItem) -> String {
        switch item.kind {
        case .url: return "link"
        case .text: return "text.quote"
        case .unsupportedFile: return "xmark.circle"
        case .file:
            return ["txt", "md"].contains(item.fileExtension)
                ? "doc.text" : "shippingbox"
        }
    }

    private func title(for item: ShareRawItem) -> String {
        switch item.kind {
        case .text:
            let firstLine = item.value
                .split(whereSeparator: { $0.isNewline })
                .first.map(String.init) ?? item.value
            return String(firstLine.prefix(80))
        default:
            return item.value
        }
    }
}
