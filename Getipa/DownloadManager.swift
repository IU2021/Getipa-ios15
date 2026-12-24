import CryptoKit
import Foundation

/// 本地下载：带进度与速度显示，完成后 SHA256 校验并登记到 LibraryStore。
///
/// 下载方案（v1.0.3 细致优化，调研依据：Feather 同类 IPA 商店为单连接
/// URLSessionDownloadTask；Gopeed HTTP fetcher 为多连接分块 + 工作窃取、
/// 停滞快速失败重试）：
/// - 先解析最终 URL：探测 Range 时记录重定向后的最终 CDN 地址，后续所有
///   分块直接打最终地址，不再每块经历 302 重定向（v1.0.2 速度抖动主因）；
///   最终地址失效（403/404，签名过期）时重新解析一次再继续。
/// - 大块少连接：4MB 块（>256MB 文件 8MB）、固定 4 个 worker
///   （≤16MB 用 2 个、≤8MB 单连接），动态队列领取，谁先下完谁领下一块；
///   连接数与 worker 对齐并保持 keep-alive，对镜像/代理更友好。
/// - 停滞看门狗：每块超过 10 秒无数据、或持续平均速度过低，
///   立即取消该块并重新排队（借鉴 Gopeed readTimeout 快速失败），
///   不让慢块拖到 60 秒超时拖死整单。
/// - 自适应降级：分块连续失败自动减少 worker（4→2→1），仍失败
///   回退单连接 downloadTask（只回退一次，用户取消不回退）。
/// - 进度节流（约 0.25 秒/1%）+ 速度约 2 秒滑动平均，数字不乱跳；
///   Accept-Encoding: identity、禁用缓存、请求超时 30 秒/整体 6 小时。
/// - 镜像模式强制单连接（v1.0.4 实测：镜像站普遍限制单 IP 并发，
///   4 并行分块时 gh-proxy.com 有块卡死 81 秒、gh-proxy.org 直接
///   429 限流；单连接三条镜像都正常）。镜像单连接带停滞重试与
///   429 退避（读 Retry-After）。直连才用分块多连接。
/// - 走系统网络路径：不设置绕过代理的配置，开启 VPN/代理
///   （QX 等全局或分流命中）时下载自动享受节点加速；最终 CDN
///   地址分块同样经系统路由。
@MainActor
final class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()

    struct Progress: Equatable {
        var assetName: String
        var fraction: Double
        var receivedBytes: Int64
        var totalBytes: Int64
        var speedBytesPerSecond: Double
    }

    /// key = 资产直链（原始 GitHub URL）
    @Published private(set) var progressByURL: [String: Progress] = [:]
    @Published var errorMessage: String?
    @Published var lastCompletedMessage: String?

    fileprivate struct Pending {
        let item: StoreItem
        let asset: GHAsset
        let originalURL: String
        let effectiveURL: URL
        /// 是否套了下载镜像。镜像模式强制单连接，避免镜像站并发限流。
        let usesMirror: Bool
    }

    /// 一个下载任务的全部状态。delegate 回调在串行队列、启停在主线程，
    /// 所有可变状态都经 manager 的 lock 保护。
    fileprivate final class Job {
        let pending: Pending
        var generation = 0
        var cancelledByUser = false
        var finished = false
        var didFallbackToSingle = false
        var tasks: [URLSessionTask] = []
        /// 重定向解析出的最终 CDN 地址；分块请求直接打它，不再每块 302。
        var resolvedURL: URL?
        var didReResolve = false
        var isReResolving = false
        /// 分块连续失败计数，触发 worker 自适应降级（4→2→1）。
        var consecutiveChunkFailures = 0
        // 动态分块状态：块队列 + 多 worker 领取（参照 Gopeed 分块调度）
        var assembledURL: URL?
        var chunkSize: Int64 = 0
        var chunkCount = 0
        var workerCount = 0
        /// 下一块未领取的下标（块队列指针）。
        var nextChunkIndex = 0
        /// 等待重试的块（下标 -> 可重试时间），到期后优先被 worker 领取。
        var retryReadyAt: [Int: Date] = [:]
        var chunkReceived: [Int64] = []
        var chunkReceivedTotal: Int64 = 0
        var chunkDone: [Bool] = []
        var chunkAttempts: [Int] = []
        /// 响应非 206 被主动取消的块，didComplete 时按失败（而非用户取消）处理。
        var chunkResponseFailed: Set<Int> = []
        /// 块收到 429 时的 Retry-After 秒数，重试延迟取其与退避的较大者。
        var chunkRetryAfter: [Int: TimeInterval] = [:]
        var completedChunks = 0
        var activeChunkTasks = 0
        var chunkHandles: [Int: FileHandle] = [:]
        /// 停滞看门狗：块 -> 任务 / 最后收到数据的时刻 / 块启动时刻与字节。
        var chunkTasks: [Int: URLSessionTask] = [:]
        var chunkLastDataAt: [Int: Date] = [:]
        var chunkStartedAt: [Int: Date] = [:]
        // 单连接状态
        var singleReceived: Int64 = 0
        /// 镜像单连接重试次数与停滞标记（看门狗主动取消后按重试处理）。
        var singleAttempts = 0
        var singleLastDataAt: Date?
        var singleStallCancelled = false
        var totalBytes: Int64
        // 进度节流与速度估算
        var lastPublishDate = Date.distantPast
        var lastPublishedFraction = -1.0
        /// 速度滑动窗口样本（时刻, 累计字节），约 2 秒窗口求平均。
        var speedSamples: [(date: Date, bytes: Int64)] = []
        var speedBytesPerSecond: Double = 0

        init(pending: Pending) {
            self.pending = pending
            self.totalBytes = pending.asset.size
        }

        var receivedBytes: Int64 {
            chunkCount == 0 ? singleReceived : chunkReceivedTotal
        }

        func chunkRange(_ index: Int) -> (start: Int64, end: Int64, length: Int64) {
            let start = Int64(index) * chunkSize
            let end = min(start + chunkSize, totalBytes) - 1
            return (start, end, end - start + 1)
        }
    }

    private var jobsByURL: [String: Job] = [:]
    /// 完成/失败回调（key = 资产直链），供自更新一键下载后自动打开分享页。
    /// 注册了完成回调的下载不弹全局「下载完成」alert（调用方自己接管后续界面）。
    private var completionHandlers: [String: (DownloadedItem) -> Void] = [:]
    private var failureHandlers: [String: (String) -> Void] = [:]
    /// taskIdentifier -> (job, 分块下标；单连接为 -1, generation)
    // 以下两项被 delegate 后台队列访问，靠 lock 自行保护，故标 nonisolated(unsafe)。
    nonisolated(unsafe) private var jobByTaskID: [Int: (job: Job, chunk: Int, generation: Int)] = [:]
    private let lock = NSLock()
    /// Range 探测任务的 continuation（taskIdentifier -> continuation），lock 保护。
    nonisolated(unsafe) private var probeContinuations: [Int: CheckedContinuation<(total: Int64, finalURL: URL?)?, Never>] = [:]

    // 首次访问在主线程（探测任务），之后 delegate 队列的 launchWorkers 也会用。
    nonisolated(unsafe) private lazy var session: URLSession = {
        let config = Self.makeConfiguration()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "com.sngx.getipa.download-delegate"
        return URLSession(configuration: config, delegate: self, delegateQueue: queue)
    }()


    nonisolated private static func makeConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 6 * 3600
        config.httpMaximumConnectionsPerHost = 4
        // 走系统网络路径享受 VPN/代理加速：不写 connectionProxyDictionary
        // 等绕过代理的项；waitsForConnectivity=false 是为了断网时快速
        // 失败重试而非无限等待，VPN/TUN 路由不受此项影响。
        config.allowsCellularAccess = true
        config.multipathServiceType = .handover
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        return config
    }

    private override init() {
        super.init()
    }

    func isDownloading(url: String) -> Bool {
        progressByURL[url] != nil
    }

    /// forceMirror：源级「下载走镜像」（v1.2.0）。为 true 且链接是
    /// GitHub 域名、已填镜像前缀时，不看全局开关套镜像并按镜像模式
    /// 单连接下载；分块 / 看门狗等核心逻辑不变。
    func startDownload(item: StoreItem, asset: GHAsset,
                       forceMirror: Bool = false,
                       onCompleted: ((DownloadedItem) -> Void)? = nil,
                       onFailed: ((String) -> Void)? = nil) {
        let originalURL = asset.browserDownloadURL
        if let onCompleted { completionHandlers[originalURL] = onCompleted }
        if let onFailed { failureHandlers[originalURL] = onFailed }
        guard jobsByURL[originalURL] == nil else { return }
        let sourceMirror = forceMirror
            && AppSettings.shared.hasMirrorPrefix
            && SourceMirror.isGitHubHosted(originalURL)
        let effectiveURLString = sourceMirror
            ? AppSettings.shared.mirroredWithPrefix(originalURL)
            : AppSettings.shared.mirrored(originalURL)
        guard let effectiveURL = URL(string: effectiveURLString) else {
            errorMessage = "下载链接无效。"
            completionHandlers.removeValue(forKey: originalURL)
            failureHandlers.removeValue(forKey: originalURL)?("下载链接无效。")
            return
        }
        let pending = Pending(item: item, asset: asset,
                              originalURL: originalURL, effectiveURL: effectiveURL,
                              usesMirror: sourceMirror || AppSettings.shared.isMirrorActive)
        let job = Job(pending: pending)
        jobsByURL[originalURL] = job
        publishProgress(job: job, force: true)
        // 下载开始通知（v1.4.7 三段回应之一，不碰下载核心逻辑）。
        if AppSettings.shared.downloadCompleteAlertEnabled {
            NotificationManager.notifyDownloadStarted(assetName: asset.name)
        }
        // 脱离视图生命周期的任务：探测 Range 后决定分段或单连接。
        Task { [weak self] in
            await self?.begin(job: job)
        }
    }

    func cancelDownload(url: String) {
        guard let job = jobsByURL[url] else { return }
        lock.lock()
        job.cancelledByUser = true
        job.generation += 1
        let tasks = job.tasks
        job.tasks = []
        job.chunkTasks = [:]
        cleanupAssembled(job: job)
        lock.unlock()
        tasks.forEach { $0.cancel() }
        jobsByURL.removeValue(forKey: url)
        progressByURL.removeValue(forKey: url)
        completionHandlers.removeValue(forKey: url)
        failureHandlers.removeValue(forKey: url)?("下载已取消。")
    }

    // MARK: - 启动：探测与分块

    private func begin(job: Job) async {
        // 镜像模式强制单连接：镜像站普遍限制单 IP 并发连接，
        // 多连接分块正是「切镜像后极慢甚至没速度」的原因（v1.0.4 实测）。
        if job.pending.usesMirror {
            startSingle(job: job)
            startSingleWatchdog(job: job)
            return
        }
        let threshold: Int64 = 8 * 1024 * 1024
        if job.pending.asset.size > threshold,
           let probe = await probeRangeSupport(job: job),
           probe.total > threshold {
            lock.lock()
            job.resolvedURL = probe.finalURL
            lock.unlock()
            if startChunked(job: job, totalBytes: probe.total) {
                return
            }
        }
        startSingle(job: job)
    }

    /// 发 1 字节 Range 请求探测：返回 206 且能解析总大小才算支持分段。
    /// 走 delegate 在收到响应头时立即取消，避免服务器忽略 Range 时
    /// 把整个文件当探测响应下载下来。
    /// 返回总大小与重定向后的最终地址（response.url），分块直打最终地址。
    private func probeRangeSupport(job: Job) async -> (total: Int64, finalURL: URL?)? {
        var request = makeRequest(url: job.pending.effectiveURL)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        request.timeoutInterval = 20
        return await withCheckedContinuation { continuation in
            let task = session.dataTask(with: request)
            lock.lock()
            probeContinuations[task.taskIdentifier] = continuation
            job.tasks.append(task)
            lock.unlock()
            task.resume()
        }
    }

    /// 探测任务结束/响应到达时恢复 continuation（只恢复一次）。
    nonisolated fileprivate func finishProbe(taskID: Int, total: Int64?, finalURL: URL? = nil) {
        lock.lock()
        let continuation = probeContinuations.removeValue(forKey: taskID)
        lock.unlock()
        continuation?.resume(returning: total.map { (total: $0, finalURL: finalURL) })
    }

    nonisolated private func makeRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Getipa/1.5.7 (iOS)", forHTTPHeaderField: "User-Agent")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return request
    }

    /// 动态分块多连接下载（参照 Gopeed 的分块调度思路）：
    /// 文件切成许多小块，多个 worker 从块队列动态领取，谁先下完谁领
    /// 下一块，慢连接只拖住一小块，天然负载均衡。
    /// 返回 false 表示本地准备失败，调用方回退单连接。
    private func startChunked(job: Job, totalBytes: Int64) -> Bool {
        // 块大小：4MB（>256MB 文件 8MB）。块太小请求频繁、抖动大；
        // 块数上限 512，超限则放大块。
        var chunkSize: Int64 = totalBytes > 256 * 1024 * 1024
            ? 8 * 1024 * 1024 : 4 * 1024 * 1024
        var chunkCount = Int((totalBytes + chunkSize - 1) / chunkSize)
        if chunkCount > 512 {
            chunkSize = (totalBytes + 511) / 512
            chunkCount = Int((totalBytes + chunkSize - 1) / chunkSize)
        }
        // worker 固定 4 个（≤16MB 用 2 个）：连接太多对镜像/代理不友好，
        // 反而互相抢带宽导致速度不稳定。
        let workersBySize = totalBytes <= 16 * 1024 * 1024 ? 2 : 4
        let workerCount = min(workersBySize, chunkCount)

        let assembled = FileManager.default.temporaryDirectory
            .appendingPathComponent("getipa-chunks-\(UUID().uuidString).ipa")
        guard FileManager.default.createFile(atPath: assembled.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: assembled) else {
            return false
        }
        do {
            try handle.truncate(atOffset: UInt64(totalBytes))
            try handle.close()
        } catch {
            try? FileManager.default.removeItem(at: assembled)
            return false
        }

        lock.lock()
        if job.cancelledByUser || job.finished {
            lock.unlock()
            try? FileManager.default.removeItem(at: assembled)
            return true
        }
        job.totalBytes = totalBytes
        job.assembledURL = assembled
        job.chunkSize = chunkSize
        job.chunkCount = chunkCount
        job.workerCount = workerCount
        job.nextChunkIndex = 0
        job.retryReadyAt = [:]
        job.chunkReceived = Array(repeating: 0, count: chunkCount)
        job.chunkReceivedTotal = 0
        job.chunkDone = Array(repeating: false, count: chunkCount)
        job.chunkAttempts = Array(repeating: 0, count: chunkCount)
        job.chunkResponseFailed = []
        job.completedChunks = 0
        job.activeChunkTasks = 0
        job.tasks = []
        job.chunkTasks = [:]
        job.chunkLastDataAt = [:]
        job.chunkStartedAt = [:]
        job.consecutiveChunkFailures = 0
        lock.unlock()
        launchWorkers(job: job)
        startWatchdog(job: job)
        return true
    }

    /// 补满 worker：只要有空闲 worker 且队列里有可领取的块就启动新任务。
    /// delegate 串行队列与主线程都可调用，状态经 lock 保护。
    nonisolated fileprivate func launchWorkers(job: Job) {
        lock.lock()
        defer { lock.unlock() }
        guard !job.cancelledByUser, !job.finished, job.chunkCount > 0 else { return }
        while job.activeChunkTasks < job.workerCount {
            guard let chunk = claimNextChunk(job: job) else { return }
            let range = job.chunkRange(chunk)
            // 直打重定向解析出的最终 CDN 地址，不再每块经历 302。
            var request = makeRequest(url: job.resolvedURL ?? job.pending.effectiveURL)
            request.setValue("bytes=\(range.start)-\(range.end)",
                             forHTTPHeaderField: "Range")
            let task = session.dataTask(with: request)
            jobByTaskID[task.taskIdentifier] = (job, chunk, job.generation)
            job.tasks.append(task)
            job.chunkTasks[chunk] = task
            job.chunkStartedAt[chunk] = Date()
            job.chunkLastDataAt[chunk] = Date()
            job.activeChunkTasks += 1
            task.resume()
        }
    }

    /// 领取下一块：到期的重试块优先，其次队列中的新块。调用前需持有 lock。
    nonisolated private func claimNextChunk(job: Job) -> Int? {
        let now = Date()
        if let ready = job.retryReadyAt
            .filter({ $0.value <= now })
            .min(by: { $0.key < $1.key })?.key {
            job.retryReadyAt.removeValue(forKey: ready)
            return ready
        }
        guard job.nextChunkIndex < job.chunkCount else { return nil }
        let chunk = job.nextChunkIndex
        job.nextChunkIndex += 1
        return chunk
    }

    /// 单块失败：有限次重试（间隔递增），重试期间 worker 先去领新块；
    /// 重试仍失败则整单回退单连接（只回退一次）。
    nonisolated fileprivate func handleChunkFailure(job: Job, chunk: Int) {
        lock.lock()
        guard !job.cancelledByUser, !job.finished,
              chunk >= 0, chunk < job.chunkCount, !job.chunkDone[chunk] else {
            lock.unlock()
            return
        }
        job.chunkAttempts[chunk] += 1
        let attempts = job.chunkAttempts[chunk]
        job.chunkTasks.removeValue(forKey: chunk)
        job.chunkLastDataAt.removeValue(forKey: chunk)
        job.chunkStartedAt.removeValue(forKey: chunk)
        // 自适应降级：连续失败说明连接数/链路吃不消，worker 减半（4→2→1）。
        job.consecutiveChunkFailures += 1
        if job.consecutiveChunkFailures >= 2, job.workerCount > 1 {
            job.workerCount = max(1, job.workerCount / 2)
            job.consecutiveChunkFailures = 0
        }
        // 本块已收字节作废，重下时覆盖写同一偏移，进度不重复计。
        job.chunkReceivedTotal -= job.chunkReceived[chunk]
        job.chunkReceived[chunk] = 0
        if let handle = job.chunkHandles.removeValue(forKey: chunk) {
            try? handle.close()
        }
        let generation = job.generation
        if attempts <= 3 {
            // 429 时尊重 Retry-After（上限 30 秒），与指数退避取较大者。
            let retryAfter = job.chunkRetryAfter.removeValue(forKey: chunk) ?? 0
            let delay = max([0.5, 1.0, 2.0][attempts - 1], min(retryAfter, 30))
            job.retryReadyAt[chunk] = Date().addingTimeInterval(delay)
            lock.unlock()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) {
                // generation 变化（取消/回退）后旧定时器自动失效。
                self.lock.lock()
                let valid = job.generation == generation
                    && !job.cancelledByUser && !job.finished
                self.lock.unlock()
                if valid { self.launchWorkers(job: job) }
            }
            // 空出的 worker 立刻领新块，不等重试。
            launchWorkers(job: job)
        } else {
            lock.unlock()
            fallbackToSingle(job: job)
        }
    }

    /// 停滞看门狗（借鉴 Gopeed readTimeout 快速失败）：每 2 秒巡检，
    /// 块超过 10 秒无数据、或运行 15 秒以上平均速度仍低于 64KB/s，
    /// 立即取消该块请求，走正常失败重试重新排队，不拖死整单。
    private func startWatchdog(job: Job) {
        let generation = job.generation
        Task { [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self else { return }
                var stalled: [URLSessionTask] = []
                self.lock.lock()
                guard job.generation == generation, !job.cancelledByUser,
                      !job.finished, job.chunkCount > 0 else {
                    self.lock.unlock()
                    return
                }
                let now = Date()
                for (chunk, task) in job.chunkTasks {
                    let lastData = job.chunkLastDataAt[chunk] ?? now
                    let started = job.chunkStartedAt[chunk] ?? now
                    let elapsed = now.timeIntervalSince(started)
                    let received = chunk < job.chunkReceived.count
                        ? job.chunkReceived[chunk] : 0
                    let noProgress = now.timeIntervalSince(lastData) > 10
                    let tooSlow = elapsed > 15
                        && Double(received) / elapsed < 64 * 1024
                    if noProgress || tooSlow {
                        // 标记为响应失败：didComplete 时按本块失败重试，
                        // 而不是误判为用户取消。
                        job.chunkResponseFailed.insert(chunk)
                        stalled.append(task)
                    }
                }
                self.lock.unlock()
                stalled.forEach { $0.cancel() }
            }
        }
    }

    /// 最终地址失效（403/404，多为签名过期）：重新解析一次最终地址，
    /// 已完成的块保留，未完成的块重新排队继续。只重解析一次，
    /// 再失败走正常重试/回退单连接（单连接打原始地址重新重定向）。
    nonisolated fileprivate func reResolveFinalURL(job: Job) {
        lock.lock()
        guard !job.didReResolve, !job.isReResolving,
              !job.cancelledByUser, !job.finished else {
            lock.unlock()
            return
        }
        job.didReResolve = true
        job.isReResolving = true
        job.generation += 1
        let staleTasks = job.tasks
        job.tasks = []
        job.chunkTasks = [:]
        jobByTaskID = jobByTaskID.filter { $0.value.job !== job }
        // 未完成块全部重新排队，已收字节作废（覆盖写同一偏移）。
        job.nextChunkIndex = job.chunkCount
        job.retryReadyAt = [:]
        for chunk in 0..<job.chunkCount where !job.chunkDone[chunk] {
            job.chunkReceivedTotal -= job.chunkReceived[chunk]
            job.chunkReceived[chunk] = 0
            job.retryReadyAt[chunk] = Date()
            if let handle = job.chunkHandles.removeValue(forKey: chunk) {
                try? handle.close()
            }
        }
        job.chunkResponseFailed = []
        job.activeChunkTasks = 0
        lock.unlock()
        staleTasks.forEach { $0.cancel() }
        Task { @MainActor in
            let manager = DownloadManager.shared
            if let probe = await manager.probeRangeSupport(job: job) {
                manager.lock.lock()
                job.resolvedURL = probe.finalURL
                job.isReResolving = false
                manager.lock.unlock()
            } else {
                manager.lock.lock()
                job.resolvedURL = nil
                job.isReResolving = false
                manager.lock.unlock()
            }
            manager.launchWorkers(job: job)
            manager.startWatchdog(job: job)
        }
    }

    private func startSingle(job: Job) {
        lock.lock()
        if job.cancelledByUser || job.finished {
            lock.unlock()
            return
        }
        job.chunkCount = 0
        job.chunkReceived = []
        job.chunkReceivedTotal = 0
        job.chunkDone = []
        job.retryReadyAt = [:]
        job.activeChunkTasks = 0
        job.chunkTasks = [:]
        job.chunkLastDataAt = [:]
        job.chunkStartedAt = [:]
        job.singleReceived = 0
        job.singleLastDataAt = Date()
        job.singleStallCancelled = false
        let generation = job.generation
        let task = session.downloadTask(with: makeRequest(url: job.pending.effectiveURL))
        jobByTaskID[task.taskIdentifier] = (job, -1, generation)
        job.tasks = [task]
        lock.unlock()
        task.resume()
    }

    /// 镜像单连接停滞看门狗：超过 15 秒无数据进展，取消本次尝试
    /// 并走重试（有限次），避免镜像细流/挂起把速度拖到零还不报错。
    private func startSingleWatchdog(job: Job) {
        Task { [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self else { return }
                var stalledTask: URLSessionTask?
                self.lock.lock()
                guard !job.cancelledByUser, !job.finished,
                      job.chunkCount == 0 else {
                    self.lock.unlock()
                    return
                }
                if let last = job.singleLastDataAt,
                   Date().timeIntervalSince(last) > 15,
                   let task = job.tasks.first {
                    job.singleStallCancelled = true
                    stalledTask = task
                }
                self.lock.unlock()
                stalledTask?.cancel()
            }
        }
    }

    /// 单连接失败处理：镜像模式有限次重试（429 读 Retry-After 退避，
    /// 上限 30 秒；其余失败 2/4/8 秒退避），重试耗尽才真正报错。
    /// 直连回退的单连接不重试，保持原行为。delegate 线程可调用。
    nonisolated fileprivate func handleSingleFailure(job: Job, error: Error,
                                                     status: Int? = nil,
                                                     retryAfter: TimeInterval? = nil) {
        lock.lock()
        let stallCancelled = job.singleStallCancelled
        job.singleStallCancelled = false
        let isCancelled = (error as NSError).code == NSURLErrorCancelled
        guard job.pending.usesMirror, !job.cancelledByUser, !job.finished,
              stallCancelled || !isCancelled else {
            lock.unlock()
            Task { @MainActor in
                DownloadManager.shared.handleFailed(job: job, error: error)
            }
            return
        }
        job.singleAttempts += 1
        let attempts = job.singleAttempts
        guard attempts <= 3 else {
            lock.unlock()
            Task { @MainActor in
                DownloadManager.shared.handleFailed(job: job, error: error)
            }
            return
        }
        let backoff: TimeInterval = [2, 4, 8][attempts - 1]
        let delay = max(backoff, min(retryAfter ?? 0, 30))
        let generation = job.generation
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) {
            self.lock.lock()
            let valid = job.generation == generation
                && !job.cancelledByUser && !job.finished
            self.lock.unlock()
            guard valid else { return }
            Task { @MainActor in
                DownloadManager.shared.startSingle(job: job)
            }
        }
    }

    /// 解析 Retry-After 头（秒数形式；HTTP 日期形式忽略）。
    nonisolated fileprivate static func retryAfterSeconds(_ http: HTTPURLResponse?) -> TimeInterval? {
        guard let value = http?.value(forHTTPHeaderField: "Retry-After"),
              let seconds = TimeInterval(value.trimmingCharacters(in: .whitespaces)),
              seconds > 0 else {
            return nil
        }
        return seconds
    }

    /// 分块重试耗尽后整单回退单连接（只回退一次；用户取消不回退）。
    nonisolated fileprivate func fallbackToSingle(job: Job) {
        lock.lock()
        guard !job.cancelledByUser, !job.finished, !job.didFallbackToSingle else {
            lock.unlock()
            return
        }
        job.didFallbackToSingle = true
        job.generation += 1
        let staleTasks = job.tasks
        job.tasks = []
        // 清理分块任务映射，后续旧回调按 generation 丢弃。
        jobByTaskID = jobByTaskID.filter { $0.value.job !== job }
        job.chunkTasks = [:]
        cleanupAssembled(job: job)
        lock.unlock()
        staleTasks.forEach { $0.cancel() }
        Task { @MainActor in
            DownloadManager.shared.startSingle(job: job)
        }
    }

    /// 调用前需持有 lock。
    nonisolated private func cleanupAssembled(job: Job) {
        for (_, handle) in job.chunkHandles {
            try? handle.close()
        }
        job.chunkHandles = [:]
        if let assembled = job.assembledURL {
            try? FileManager.default.removeItem(at: assembled)
            job.assembledURL = nil
        }
    }

    // MARK: - 进度发布（节流 + 速度）

    /// delegate 线程调用：先节流判断，通过才切主线程更新 @Published。
    nonisolated fileprivate func reportProgress(job: Job) {
        lock.lock()
        let received = job.receivedBytes
        let total = job.totalBytes
        let fraction = total > 0 ? min(max(Double(received) / Double(total), 0), 1) : 0
        let now = Date()
        let elapsed = now.timeIntervalSince(job.lastPublishDate)
        let fractionDelta = abs(fraction - job.lastPublishedFraction)
        guard elapsed >= 0.25 || fractionDelta >= 0.01 || fraction >= 1 else {
            lock.unlock()
            return
        }
        // 速度：约 2 秒滑动窗口平均，避免瞬时速度数字乱跳。
        job.speedSamples.append((date: now, bytes: received))
        job.speedSamples.removeAll { now.timeIntervalSince($0.date) > 3 }
        if let oldest = job.speedSamples.first {
            let window = now.timeIntervalSince(oldest.date)
            if window > 0.3 {
                job.speedBytesPerSecond =
                    Double(max(0, received - oldest.bytes)) / window
            }
        }
        job.lastPublishDate = now
        job.lastPublishedFraction = fraction
        let progress = Progress(
            assetName: job.pending.asset.name,
            fraction: fraction,
            receivedBytes: received,
            totalBytes: total,
            speedBytesPerSecond: job.speedBytesPerSecond
        )
        let url = job.pending.originalURL
        lock.unlock()
        Task { @MainActor in
            // 任务已结束/取消后不再回写进度。
            guard DownloadManager.shared.jobsByURL[url] === job else { return }
            DownloadManager.shared.progressByURL[url] = progress
        }
    }

    private func publishProgress(job: Job, force: Bool) {
        progressByURL[job.pending.originalURL] = Progress(
            assetName: job.pending.asset.name,
            fraction: 0,
            receivedBytes: 0,
            totalBytes: job.totalBytes,
            speedBytesPerSecond: 0
        )
    }

    // MARK: - 完成处理（主线程）

    fileprivate func handleFinished(job: Job, tempURL: URL) {
        lock.lock()
        if job.finished || job.cancelledByUser {
            lock.unlock()
            try? FileManager.default.removeItem(at: tempURL)
            return
        }
        job.finished = true
        lock.unlock()

        let pending = job.pending
        jobsByURL.removeValue(forKey: pending.originalURL)
        progressByURL.removeValue(forKey: pending.originalURL)

        let asset = pending.asset
        let safeName = Self.sanitizedFileName(asset.name)
        let destination = LibraryStore.downloadsDirectory.appendingPathComponent(safeName)
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: tempURL, to: destination)
        } catch {
            errorMessage = "保存下载文件失败：\(error.localizedDescription)"
            if AppSettings.shared.downloadCompleteAlertEnabled {
                NotificationManager.notifyDownloadFailed(
                    assetName: asset.name, reason: errorMessage ?? "保存失败。")
            }
            completionHandlers.removeValue(forKey: pending.originalURL)
            failureHandlers.removeValue(forKey: pending.originalURL)?(errorMessage ?? "保存失败。")
            return
        }

        let sha256 = Self.sha256Hex(ofFileAt: destination)
        let expected = asset.sha256Hex
        let checksumOK: Bool?
        if let expected, let sha256 {
            checksumOK = (expected == sha256)
        } else {
            checksumOK = nil
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?
            .int64Value ?? asset.size

        let record = DownloadedItem(
            owner: pending.item.repo.ownerLogin,
            repo: pending.item.repo.repoName,
            repoFullName: pending.item.repo.fullName,
            tag: pending.item.release.tagName,
            assetName: asset.name,
            fileName: safeName,
            size: size,
            sha256: sha256,
            checksumOK: checksumOK,
            downloadURL: pending.originalURL,
            downloadedAt: Date(),
            avatarURL: pending.item.repo.owner.avatarURL
        )
        LibraryStore.shared.addDownload(record)
        // 下载完成提醒：开关开才发本地通知（后台可见）+ 前台弹窗；
        // 注册了完成回调（如自更新自动打开分享页）时不弹全局 alert，避免双弹。
        let completionHandler = completionHandlers.removeValue(forKey: pending.originalURL)
        failureHandlers.removeValue(forKey: pending.originalURL)
        if AppSettings.shared.downloadCompleteAlertEnabled {
            NotificationManager.notifyDownloadCompleted(
                assetName: asset.name, checksumOK: checksumOK)
            if completionHandler == nil {
                if checksumOK == false {
                    lastCompletedMessage = "已下载 \(asset.name)，但 SHA256 与 GitHub 记录不符，请谨慎使用（可能镜像文件被篡改或下载损坏）。"
                } else {
                    lastCompletedMessage = "已下载 \(asset.name)，可在「已下载」里分享或转入签名工具。"
                }
            }
        }
        completionHandler?(record)
    }

    fileprivate func handleFailed(job: Job, error: Error) {
        lock.lock()
        if job.finished || job.cancelledByUser {
            lock.unlock()
            return
        }
        job.finished = true
        cleanupAssembled(job: job)
        lock.unlock()
        jobsByURL.removeValue(forKey: job.pending.originalURL)
        progressByURL.removeValue(forKey: job.pending.originalURL)
        completionHandlers.removeValue(forKey: job.pending.originalURL)
        let failureHandler = failureHandlers.removeValue(forKey: job.pending.originalURL)
        if (error as NSError).code != NSURLErrorCancelled {
            errorMessage = "下载失败：\(error.localizedDescription)"
            // 下载失败通知（v1.4.7）：此前只有 App 内 errorMessage，
            // 后台运行时用户无从知道；取消不通知。
            if AppSettings.shared.downloadCompleteAlertEnabled {
                NotificationManager.notifyDownloadFailed(
                    assetName: job.pending.asset.name,
                    reason: error.localizedDescription)
            }
            failureHandler?(errorMessage ?? "下载失败。")
        } else {
            failureHandler?("下载已取消。")
        }
    }

    // MARK: - 工具

    static func sanitizedFileName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let cleaned = name.components(separatedBy: invalid).joined(separator: "_")
        return cleaned.isEmpty ? "download.ipa" : cleaned
    }

    /// 流式计算文件 SHA256，避免大 IPA 全量载入内存。
    static func sha256Hex(ofFileAt url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk: Data
            do {
                chunk = try handle.read(upToCount: 1 << 20) ?? Data()
            } catch {
                return nil
            }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - URLSessionDelegate
// delegate 回调在串行后台队列。分块数据直接写临时文件对应偏移；
// 单连接下载文件必须在回调返回前移走。进度经节流后才切主线程。

extension DownloadManager: URLSessionDataDelegate, URLSessionDownloadDelegate {

    nonisolated private func lookup(_ task: URLSessionTask) -> (job: Job, chunk: Int, generation: Int)? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = jobByTaskID[task.taskIdentifier],
              entry.generation == entry.job.generation,
              !entry.job.cancelledByUser, !entry.job.finished else {
            return nil
        }
        return entry
    }

    // 分块响应校验：必须是 206 且 Content-Range 起点对得上，否则本块重试。
    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                                didReceive response: URLResponse,
                                completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        // Range 探测任务：只看响应头，立即取消，不下载正文。
        lock.lock()
        let isProbe = probeContinuations[dataTask.taskIdentifier] != nil
        lock.unlock()
        if isProbe {
            let http = response as? HTTPURLResponse
            var total: Int64?
            if http?.statusCode == 206,
               let contentRange = http?.value(forHTTPHeaderField: "Content-Range"),
               let totalPart = contentRange.split(separator: "/").last,
               let parsed = Int64(totalPart.trimmingCharacters(in: .whitespaces)),
               parsed > 0 {
                total = parsed
            }
            // response.url 是跟随重定向后的最终地址，分块直打它。
            finishProbe(taskID: dataTask.taskIdentifier, total: total,
                        finalURL: total == nil ? nil : response.url)
            completionHandler(.cancel)
            return
        }
        guard let entry = lookup(dataTask), entry.chunk >= 0 else {
            completionHandler(.cancel)
            return
        }
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? -1
        // Content-Range 形如 "bytes 1048576-2097151/12345678"，起点必须与本块一致，
        // 防止镜像返回错位数据写坏文件（最终还有 SHA256 兜底）。
        var rangeOK = true
        if let contentRange = http?.value(forHTTPHeaderField: "Content-Range"),
           let bytesPart = contentRange.split(separator: " ").last,
           let startPart = bytesPart.split(separator: "-").first,
           let parsedStart = Int64(startPart) {
            lock.lock()
            rangeOK = parsedStart == entry.job.chunkRange(entry.chunk).start
            lock.unlock()
        }
        if status == 206 && rangeOK {
            completionHandler(.allow)
        } else if status == 403 || status == 404 {
            // 最终地址签名过期/失效：重新解析一次最终地址再继续。
            completionHandler(.cancel)
            reResolveFinalURL(job: entry.job)
        } else {
            lock.lock()
            entry.job.chunkResponseFailed.insert(entry.chunk)
            if status == 429,
               let retryAfter = Self.retryAfterSeconds(http) {
                entry.job.chunkRetryAfter[entry.chunk] = retryAfter
            }
            lock.unlock()
            completionHandler(.cancel)
        }
    }

    // 分块数据写入对应偏移。delegate 为串行队列且写入持 lock，
    // 多 worker 的 seek+write 不会竞态。
    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                                didReceive data: Data) {
        guard let entry = lookup(dataTask), entry.chunk >= 0 else { return }
        let job = entry.job
        lock.lock()
        guard let assembled = job.assembledURL,
              entry.chunk < job.chunkCount else {
            lock.unlock()
            return
        }
        // 服务器多发超过块长的数据会写坏相邻块，取消本块走重试。
        guard job.chunkReceived[entry.chunk] + Int64(data.count)
                <= job.chunkRange(entry.chunk).length else {
            job.chunkResponseFailed.insert(entry.chunk)
            lock.unlock()
            dataTask.cancel()
            return
        }
        let offset = job.chunkRange(entry.chunk).start + job.chunkReceived[entry.chunk]
        do {
            let handle: FileHandle
            if let existing = job.chunkHandles[entry.chunk] {
                handle = existing
            } else {
                handle = try FileHandle(forWritingTo: assembled)
                job.chunkHandles[entry.chunk] = handle
            }
            try handle.seek(toOffset: UInt64(offset))
            try handle.write(contentsOf: data)
            job.chunkReceived[entry.chunk] += Int64(data.count)
            job.chunkReceivedTotal += Int64(data.count)
            job.chunkLastDataAt[entry.chunk] = Date()
        } catch {
            // 本地写失败（多半磁盘问题），重试无意义，整单回退单连接。
            lock.unlock()
            fallbackToSingle(job: job)
            return
        }
        lock.unlock()
        reportProgress(job: job)
    }

    // 单连接下载完成：先移走临时文件，再切主线程校验登记。
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        guard let entry = lookup(downloadTask) else { return }
        let job = entry.job
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else {
            // 镜像 429/5xx 走退避重试；直连单连接直接报错（原行为）。
            handleSingleFailure(
                job: job,
                error: NSError(domain: "GetipaDownload", code: status,
                               userInfo: [NSLocalizedDescriptionKey: "服务器返回 HTTP \(status)"]),
                status: status,
                retryAfter: Self.retryAfterSeconds(downloadTask.response as? HTTPURLResponse))
            return
        }
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("getipa-\(UUID().uuidString).ipa")
        do {
            try FileManager.default.moveItem(at: location, to: staging)
        } catch {
            Task { @MainActor in
                DownloadManager.shared.handleFailed(job: job, error: error)
            }
            return
        }
        Task { @MainActor in
            DownloadManager.shared.handleFinished(job: job, tempURL: staging)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                                didCompleteWithError error: Error?) {
        finishProbe(taskID: task.taskIdentifier, total: nil)
        guard let entry = lookup(task) else { return }
        let job = entry.job

        if entry.chunk >= 0 {
            // 分块任务结束：先释放 worker 名额并摘除映射。
            lock.lock()
            jobByTaskID.removeValue(forKey: task.taskIdentifier)
            job.tasks.removeAll { $0.taskIdentifier == task.taskIdentifier }
            job.activeChunkTasks = max(0, job.activeChunkTasks - 1)
            let responseFailed = job.chunkResponseFailed.remove(entry.chunk) != nil
            let chunkComplete = entry.chunk < job.chunkCount
                && job.chunkReceived[entry.chunk] == job.chunkRange(entry.chunk).length
            lock.unlock()

            if responseFailed || error != nil || !chunkComplete {
                // 用户取消已在 lookup 处过滤（generation/取消标记），
                // 走到这里的 cancelled 是响应校验主动取消，按本块失败重试；
                // 其余错误与短读同样重试，重试耗尽才整单回退。
                handleChunkFailure(job: job, chunk: entry.chunk)
                return
            }
            lock.lock()
            job.chunkDone[entry.chunk] = true
            job.completedChunks += 1
            job.consecutiveChunkFailures = 0
            job.chunkTasks.removeValue(forKey: entry.chunk)
            job.chunkLastDataAt.removeValue(forKey: entry.chunk)
            job.chunkStartedAt.removeValue(forKey: entry.chunk)
            if let handle = job.chunkHandles.removeValue(forKey: entry.chunk) {
                try? handle.close()
            }
            let allDone = job.completedChunks >= job.chunkCount
            let assembled = job.assembledURL
            if allDone {
                job.assembledURL = nil
            }
            lock.unlock()
            if allDone, let assembled {
                Task { @MainActor in
                    DownloadManager.shared.handleFinished(job: job, tempURL: assembled)
                }
            } else {
                // 空出的 worker 立刻领取下一块。
                launchWorkers(job: job)
            }
            return
        }

        // 单连接任务结束（成功时已在 didFinishDownloadingTo 处理）。
        // 镜像模式失败/停滞取消走有限次重试；用户取消已在 lookup 过滤。
        if let error {
            let http = task.response as? HTTPURLResponse
            handleSingleFailure(job: job, error: error,
                                status: http?.statusCode,
                                retryAfter: Self.retryAfterSeconds(http))
        }
    }

    // 单连接进度（节流后发布）。
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        guard let entry = lookup(downloadTask) else { return }
        let job = entry.job
        lock.lock()
        job.singleReceived = totalBytesWritten
        job.singleLastDataAt = Date()
        if totalBytesExpectedToWrite > 0 {
            job.totalBytes = totalBytesExpectedToWrite
        }
        lock.unlock()
        reportProgress(job: job)
    }
}
