import Foundation

/// 链接任务调度器：最多并发 3 个链接，其余任务按提交顺序等待。
@MainActor
final class DirectDownloadManager: ObservableObject {
    static let shared = DirectDownloadManager()
    static let maxConcurrentDownloads = 3

    @Published private(set) var tasks: [DownloadTask] = []
    @Published private(set) var isDownloading = false
    @Published private(set) var logOutput = ""

    private struct Request {
        let url: String
        let format: DownloadFormat
        let createInstrumental: Bool
        let mergedTitle: String?
        let outputDirectory: String
        let bitrate: String
        let maxVideoHeight: Int?
        let writeBilibiliDanmaku: Bool
    }

    private var requests: [UUID: Request] = [:]
    private var activeIDs: Set<UUID> = []
    private var services: [UUID: YtDlpService] = [:]
    private var localTaskIDs: [UUID: UUID] = [:]
    private var cancellationRequests: Set<UUID> = []

    private init() {}

    var activeCount: Int { activeIDs.count }

    func probeParts(url: String, cookieFile: String?, cookiesFromBrowser: String?, proxy: String?) async -> YtDlpService.PlaylistProbe? {
        await YtDlpService().probeParts(url: url, cookieFile: cookieFile,
                                      cookiesFromBrowser: cookiesFromBrowser, proxy: proxy)
    }

    func probeBilibiliVideo(
        url: String,
        cookieFile: String?,
        cookiesFromBrowser: String?,
        proxy: String?
    ) async -> YtDlpService.BilibiliProbe? {
        await YtDlpService().probeBilibiliVideo(
            url: url,
            cookieFile: cookieFile,
            cookiesFromBrowser: cookiesFromBrowser,
            proxy: proxy
        )
    }

    func probeBilibiliCollection(
        urls: [String],
        cookieFile: String?,
        cookiesFromBrowser: String?,
        proxy: String?
    ) async -> YtDlpService.BilibiliProbe? {
        await YtDlpService().probeBilibiliCollection(
            urls: urls,
            cookieFile: cookieFile,
            cookiesFromBrowser: cookiesFromBrowser,
            proxy: proxy
        )
    }

    @discardableResult
    func start(
        url: String, platform: String, format: DownloadFormat,
        createInstrumental: Bool = false, mergedTitle: String? = nil, partCount: Int = 0,
        displayTitle: String? = nil,
        collectionTitle: String? = nil,
        maxVideoHeight: Int? = nil, writeBilibiliDanmaku: Bool = false,
        settings: AppSettings
    ) -> Bool {
        guard freeDownloadSlotIsAvailable(settings: settings) else { return false }
        removeFinishedHistoryIfNeeded()
        let qualitySuffix = maxVideoHeight.map { " · \($0)P" } ?? ""
        let danmakuSuffix = writeBilibiliDanmaku ? " · 弹幕" : ""
        var task = DownloadTask(
            url: url,
            title: mergedTitle.map { "\($0)（共 \(partCount) 集）" } ?? displayTitle ?? "",
            platform: platform, bitrate: settings.defaultBitrate,
            format: (mergedTitle != nil ? "完整版拼接 MP4" : (createInstrumental ? "MP3 + 伴奏" : format.rawValue))
                + qualitySuffix + danmakuSuffix
        )
        task.phaseDescription = "等待中"
        tasks.append(task)
        let outputDirectory = FileUtil.organizedDownloadDirectory(
            baseDirectory: settings.resolvedOutputDirectory,
            format: format,
            collectionTitle: collectionTitle
        )
        requests[task.id] = Request(
            url: url,
            format: format,
            createInstrumental: createInstrumental,
            mergedTitle: mergedTitle,
            outputDirectory: outputDirectory,
            bitrate: settings.defaultBitrate,
            maxVideoHeight: maxVideoHeight,
            writeBilibiliDanmaku: writeBilibiliDanmaku
        )
        dispatch(settings: settings)
        return true
    }

    func cancel(_ id: UUID) {
        guard let task = tasks.first(where: { $0.id == id }), task.isActive else { return }
        if activeIDs.contains(id) {
            cancellationRequests.insert(id)
            update(id) { $0.phaseDescription = "取消中…" }
            services[id]?.cancel()
            if let localTaskID = localTaskIDs[id] {
                LocalProcessingManager.shared.cancel(localTaskID)
            }
        } else {
            update(id) { $0.status = .cancelled; $0.phaseDescription = "已取消" }
        }
        refreshState()
    }

    func retry(_ id: UUID, settings: AppSettings) {
        guard let task = tasks.first(where: { $0.id == id }),
              task.status == .failed || task.status == .cancelled,
              requests[id] != nil else { return }
        let originalExists = !task.originalOutputPath.isEmpty
            && FileManager.default.fileExists(atPath: task.originalOutputPath)
        if !originalExists && !task.hasCountedDownload && !settings.isPro && settings.isDownloadLimitReached {
            appendLog("[限制] 免费试下载次数已用完，请升级 Pro")
            return
        }
        if !originalExists && !task.hasCountedDownload && !freeDownloadSlotIsAvailable(settings: settings) {
            return
        }
        cancellationRequests.remove(id)
        update(id) {
            $0.status = .pending
            $0.errorMessage = nil
            $0.progress = 0
            $0.phaseDescription = "等待中"
        }
        dispatch(settings: settings)
    }

    private func dispatch(settings: AppSettings) {
        refreshState()
        while activeIDs.count < Self.maxConcurrentDownloads,
              let next = tasks.first(where: { $0.status == .pending && !activeIDs.contains($0.id) }) {
            activeIDs.insert(next.id)
            let service = YtDlpService()
            services[next.id] = service
            update(next.id) { $0.status = .downloading; $0.phaseDescription = "下载中" }
            Task { [weak self, weak service] in
                guard let self, let service else { return }
                await self.run(next.id, service: service, settings: settings)
            }
        }
        refreshState()
    }

    private func run(_ id: UUID, service: YtDlpService, settings: AppSettings) async {
        guard let request = requests[id] else {
            finish(id, settings: settings)
            return
        }

        do {
            try Task.checkCancellation()
            guard !cancellationRequests.contains(id) else { throw CancellationError() }
            var original = tasks.first(where: { $0.id == id })?.originalOutputPath ?? ""
            if original.isEmpty || !FileManager.default.fileExists(atPath: original) {
                let result: (path: String, title: String)
                if let mergedTitle = request.mergedTitle {
                    result = try await service.downloadAndMergeParts(
                        url: request.url,
                        outputDir: request.outputDirectory,
                        mergedTitle: mergedTitle,
                        maxVideoHeight: request.maxVideoHeight,
                        writeBilibiliDanmaku: request.writeBilibiliDanmaku,
                        cookieFile: settings.effectiveCookieFilePath,
                        cookiesFromBrowser: settings.effectiveCookieBrowser,
                        proxy: settings.useProxy ? settings.proxyAddress : nil,
                        onProgress: { [weak self] value in
                            self?.update(id) { $0.progress = value }
                        },
                        onPartUpdate: { [weak self] current, total in
                            self?.update(id) { $0.phaseDescription = "下载分集 \(current)/\(total)" }
                        },
                        onOutput: { [weak self] line in
                            self?.appendTaskLog(id, line)
                        }
                    )
                } else {
                    result = try await service.download(
                        url: request.url,
                        outputDir: request.outputDirectory,
                        format: request.format,
                        bitrate: request.bitrate,
                        maxVideoHeight: request.maxVideoHeight,
                        writeBilibiliDanmaku: request.writeBilibiliDanmaku,
                        cookieFile: settings.effectiveCookieFilePath,
                        cookiesFromBrowser: settings.effectiveCookieBrowser,
                        proxy: settings.useProxy ? settings.proxyAddress : nil,
                        onProgress: { [weak self] value in
                            self?.update(id) { $0.progress = value }
                        },
                        onProcessing: { [weak self] in
                            self?.update(id) { $0.status = .converting; $0.phaseDescription = "下载后处理" }
                        },
                        onOutput: { [weak self] line in
                            self?.appendTaskLog(id, line)
                        }
                    )
                }
                original = result.path
                update(id) {
                    $0.title = result.title
                    $0.outputPath = result.path
                    $0.originalOutputPath = result.path
                }
                MusicLibraryStore.shared.addRecord(filePath: result.path, sourceFileName: result.title)
                if tasks.first(where: { $0.id == id })?.hasCountedDownload != true {
                    settings.totalDownloadCount += 1
                    settings.totalSavedMinutes += 2
                    update(id) { $0.hasCountedDownload = true }
                }
            } else {
                appendTaskLog(id, "[重试] 复用原曲：\(original)")
            }

            guard !cancellationRequests.contains(id) else { throw CancellationError() }
            if request.createInstrumental {
                update(id) { $0.status = .converting; $0.phaseDescription = "等待伴奏处理" }
                let path = try await LocalProcessingManager.shared.generateInstrumental(
                    from: original,
                    outputDirectory: request.outputDirectory,
                    onTaskCreated: { [weak self] taskID in
                        self?.localTaskIDs[id] = taskID
                    },
                    onPhase: { [weak self] phase in
                        self?.update(id) { $0.phaseDescription = phase }
                    }
                )
                update(id) { $0.outputPath = path; $0.instrumentalOutputPath = path }
                appendTaskLog(id, "[伴奏] 已保存：\(path)")
            }
            update(id) { $0.status = .completed; $0.progress = 1; $0.phaseDescription = "已完成" }
        } catch {
            let cancelled = error is CancellationError || cancellationRequests.contains(id)
            update(id) {
                $0.status = cancelled ? .cancelled : .failed
                $0.errorMessage = cancelled ? nil : error.localizedDescription
                $0.phaseDescription = cancelled ? "已取消" : "失败"
            }
            appendTaskLog(id, cancelled ? "[取消] 任务已停止" : "[错误] \(error.localizedDescription)")
        }
        finish(id, settings: settings)
    }

    private func finish(_ id: UUID, settings: AppSettings) {
        activeIDs.remove(id)
        services.removeValue(forKey: id)
        localTaskIDs.removeValue(forKey: id)
        cancellationRequests.remove(id)
        refreshState()
        dispatch(settings: settings)
    }

    private func removeFinishedHistoryIfNeeded() {
        while tasks.count >= 200,
              let index = tasks.firstIndex(where: { !$0.isActive && !activeIDs.contains($0.id) }) {
            let id = tasks[index].id
            requests.removeValue(forKey: id)
            tasks.remove(at: index)
        }
    }

    private func freeDownloadSlotIsAvailable(settings: AppSettings) -> Bool {
        guard !settings.isPro else { return true }
        let queuedUsage = tasks.filter { $0.isActive && !$0.hasCountedDownload }.count
        guard queuedUsage < settings.remainingFreeDownloads else {
            appendLog("[限制] 免费试下载剩余次数不足，请等待任务完成或升级 Pro")
            return false
        }
        return true
    }

    private func refreshState() {
        isDownloading = !activeIDs.isEmpty
    }

    func appendLog(_ line: String) {
        if line.hasPrefix("[download]"), line.contains("%") { return }
        if line.contains("%|") { return }
        logOutput += line + "\n"
        if logOutput.count > 20_000 { logOutput = String(logOutput.suffix(10_000)) }
    }

    private func appendTaskLog(_ id: UUID, _ line: String) {
        if line.hasPrefix("[download]"), line.contains("%") { return }
        if line.contains("%|") { return }
        appendLog("[\(id.uuidString.prefix(4))] \(line)")
    }

    private func update(_ id: UUID, _ change: (inout DownloadTask) -> Void) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        change(&tasks[index])
    }
}
