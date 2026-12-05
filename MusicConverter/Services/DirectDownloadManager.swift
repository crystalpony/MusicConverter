import Foundation

/// 链接任务持有尝试参数；失败重试复用同一记录和已下载的原曲。
@MainActor
final class DirectDownloadManager: ObservableObject {
    static let shared = DirectDownloadManager()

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
    private var activeID: UUID?
    private var activeService: YtDlpService?
    private var localTaskID: UUID?
    private var cancellationRequested = false

    private init() {}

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

    func start(
        url: String, platform: String, format: DownloadFormat,
        createInstrumental: Bool = false, mergedTitle: String? = nil, partCount: Int = 0,
        maxVideoHeight: Int? = nil, writeBilibiliDanmaku: Bool = false,
        settings: AppSettings
    ) {
        guard !isDownloading else { return }
        if tasks.count >= 200 {
            for old in tasks.prefix(tasks.count - 199) { requests.removeValue(forKey: old.id) }
            tasks.removeFirst(tasks.count - 199)
        }
        let qualitySuffix = maxVideoHeight.map { " · \($0)P" } ?? ""
        let danmakuSuffix = writeBilibiliDanmaku ? " · 弹幕" : ""
        let task = DownloadTask(
            url: url, title: mergedTitle.map { "\($0)（共 \(partCount) 集）" } ?? "",
            platform: platform, bitrate: settings.defaultBitrate,
            format: (mergedTitle != nil ? "完整版拼接 MP4" : (createInstrumental ? "MP3 + 伴奏" : format.rawValue))
                + qualitySuffix + danmakuSuffix
        )
        tasks.append(task)
        requests[task.id] = Request(url: url, format: format, createInstrumental: createInstrumental,
                                    mergedTitle: mergedTitle, outputDirectory: settings.resolvedOutputDirectory,
                                    bitrate: settings.defaultBitrate,
                                    maxVideoHeight: maxVideoHeight,
                                    writeBilibiliDanmaku: writeBilibiliDanmaku)
        begin(task.id, settings: settings)
    }

    func cancel(_ id: UUID) {
        guard id == activeID else { return }
        cancellationRequested = true
        update(id) { $0.phaseDescription = "取消中…" }
        activeService?.cancel()
        if let localTaskID { LocalProcessingManager.shared.cancel(localTaskID) }
    }

    func retry(_ id: UUID, settings: AppSettings) {
        guard !isDownloading, let task = tasks.first(where: { $0.id == id }),
              task.status == .failed || task.status == .cancelled, requests[id] != nil else { return }
        let originalExists = !task.originalOutputPath.isEmpty && FileManager.default.fileExists(atPath: task.originalOutputPath)
        if !originalExists && !task.hasCountedDownload && !settings.isPro && settings.isDownloadLimitReached {
            appendLog("[限制] 免费试下载次数已用完，请升级 Pro")
            return
        }
        begin(id, settings: settings)
    }

    private func begin(_ id: UUID, settings: AppSettings) {
        guard let request = requests[id] else { return }
        isDownloading = true
        activeID = id
        cancellationRequested = false
        localTaskID = nil
        logOutput = ""
        update(id) { $0.errorMessage = nil; $0.progress = 0; $0.status = .downloading; $0.phaseDescription = "下载中" }
        let service = YtDlpService()
        activeService = service
        Task {
            do {
                var original = tasks.first(where: { $0.id == id })?.originalOutputPath ?? ""
                if original.isEmpty || !FileManager.default.fileExists(atPath: original) {
                    let result: (path: String, title: String)
                    if let mergedTitle = request.mergedTitle {
                        result = try await service.downloadAndMergeParts(
                            url: request.url, outputDir: request.outputDirectory, mergedTitle: mergedTitle,
                            maxVideoHeight: request.maxVideoHeight,
                            writeBilibiliDanmaku: request.writeBilibiliDanmaku,
                            cookieFile: settings.effectiveCookieFilePath, cookiesFromBrowser: settings.effectiveCookieBrowser,
                            proxy: settings.useProxy ? settings.proxyAddress : nil,
                            onProgress: { [weak self] value in self?.update(id) { $0.progress = value } },
                            onPartUpdate: { [weak self] current, total in
                                self?.update(id) { $0.phaseDescription = "下载分集 \(current)/\(total)" }
                            },
                            onOutput: { [weak self] line in self?.appendLog(line) }
                        )
                    } else {
                        result = try await service.download(
                            url: request.url, outputDir: request.outputDirectory, format: request.format, bitrate: request.bitrate,
                            maxVideoHeight: request.maxVideoHeight,
                            writeBilibiliDanmaku: request.writeBilibiliDanmaku,
                            cookieFile: settings.effectiveCookieFilePath, cookiesFromBrowser: settings.effectiveCookieBrowser,
                            proxy: settings.useProxy ? settings.proxyAddress : nil,
                            onProgress: { [weak self] value in self?.update(id) { $0.progress = value } },
                            onProcessing: { [weak self] in self?.update(id) { $0.status = .converting; $0.phaseDescription = "下载后处理" } },
                            onOutput: { [weak self] line in self?.appendLog(line) }
                        )
                    }
                    original = result.path
                    update(id) { $0.title = result.title; $0.outputPath = result.path; $0.originalOutputPath = result.path }
                    MusicLibraryStore.shared.addRecord(filePath: result.path, sourceFileName: result.title)
                    if tasks.first(where: { $0.id == id })?.hasCountedDownload != true {
                        settings.totalDownloadCount += 1
                        settings.totalSavedMinutes += 2
                        update(id) { $0.hasCountedDownload = true }
                    }
                } else {
                    appendLog("[重试] 复用原曲：\(original)")
                }
                if cancellationRequested { throw CancellationError() }
                if request.createInstrumental {
                    update(id) { $0.status = .converting; $0.phaseDescription = "等待伴奏处理" }
                    let path = try await LocalProcessingManager.shared.generateInstrumental(
                        from: original, outputDirectory: request.outputDirectory,
                        onTaskCreated: { [weak self] taskID in self?.localTaskID = taskID },
                        onPhase: { [weak self] phase in self?.update(id) { $0.phaseDescription = phase } }
                    )
                    update(id) { $0.outputPath = path; $0.instrumentalOutputPath = path }
                    appendLog("[伴奏] 已保存：\(path)")
                }
                update(id) { $0.status = .completed; $0.progress = 1; $0.phaseDescription = "已完成" }
            } catch {
                let cancelled = error is CancellationError || cancellationRequested
                update(id) {
                    $0.status = cancelled ? .cancelled : .failed
                    $0.errorMessage = cancelled ? nil : error.localizedDescription
                    $0.phaseDescription = cancelled ? "已取消" : "失败"
                }
                appendLog(cancelled ? "[取消] 任务已停止" : "[错误] \(error.localizedDescription)")
            }
            activeService = nil
            activeID = nil
            localTaskID = nil
            isDownloading = false
        }
    }

    func appendLog(_ line: String) {
        if line.hasPrefix("[download]"), line.contains("%") { return }
        if line.contains("%|") { return }
        logOutput += line + "\n"
        if logOutput.count > 20_000 { logOutput = String(logOutput.suffix(10_000)) }
    }

    private func update(_ id: UUID, _ change: (inout DownloadTask) -> Void) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        change(&tasks[index])
    }
}
