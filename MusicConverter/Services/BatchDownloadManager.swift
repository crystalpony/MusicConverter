import Foundation

/// 歌单串行队列：暂停只停止派发下一首，取消当前项不会中断其他歌曲。
@MainActor
final class BatchDownloadManager: ObservableObject {
    static let shared = BatchDownloadManager()

    @Published private(set) var isDownloading = false
    @Published private(set) var isPaused = false
    @Published private(set) var tasks: [DownloadTask] = []
    @Published private(set) var completedCount = 0
    @Published private(set) var totalCount = 0
    @Published private(set) var lastResult: YtDlpService.BatchResult?
    @Published var showResult = false

    private struct Request {
        let song: PlatformSong
        let format: DownloadFormat
        let outputDirectory: String
        let bitrate: String
    }
    private let makeService: @MainActor () -> YtDlpService
    private var queue: [UUID] = []
    private var requests: [UUID: Request] = [:]
    private var taskIndexBySongId: [String: Int] = [:]
    private var worker: Task<Void, Never>?
    private var activeID: UUID?
    private var activeService: YtDlpService?
    private var cancellationRequested = false
    private var currentSettings: AppSettings?
    private var sessionStart = Date()

    // 可替换服务工厂供集成测试使用；生产实例仍运行内嵌 yt-dlp。
    init(makeService: @escaping @MainActor () -> YtDlpService = { YtDlpService() }) {
        self.makeService = makeService
    }

    func task(forSongId id: String) -> DownloadTask? {
        guard let index = taskIndexBySongId[id] else { return nil }
        return tasks[index]
    }

    var currentDownloadingTitle: String? {
        tasks.first { $0.status == .downloading || $0.status == .converting }?.title
    }

    var activeCount: Int { tasks.filter(\.isActive).count }

    func isQueued(songId: String) -> Bool { task(forSongId: songId)?.isActive == true }

    func enqueue(songs: [PlatformSong], format: DownloadFormat, playlistName: String, settings: AppSettings) {
        let newSongs = songs.filter { !isQueued(songId: $0.id) }
        guard !newSongs.isEmpty else { return }
        if worker == nil && queue.isEmpty {
            tasks = []
            requests = [:]
            taskIndexBySongId = [:]
            sessionStart = Date()
            isPaused = false
        }
        currentSettings = settings
        showResult = false
        for song in newSongs {
            guard task(forSongId: song.id) == nil else { continue }
            let exists = LocalSongSyncService.shared.isDownloaded(song)
            let task = DownloadTask(
                url: song.downloadURL, title: song.title, platform: song.platform.rawValue,
                status: exists ? .skipped : .pending, bitrate: settings.defaultBitrate, format: format.rawValue,
                sourcePlaylist: playlistName, artist: song.artist, duration: song.duration,
                sourcePlatform: song.platform.rawValue, songId: song.id
            )
            taskIndexBySongId[song.id] = tasks.count
            tasks.append(task)
            if !exists {
                requests[task.id] = Request(song: song, format: format,
                                            outputDirectory: settings.resolvedOutputDirectory, bitrate: settings.defaultBitrate)
                queue.append(task.id)
            }
        }
        refreshStatistics()
        startWorker()
    }

    func pause() {
        guard isDownloading else { return }
        isPaused = true
    }

    func resume() {
        isPaused = false
        startWorker()
    }

    func cancel(_ id: UUID) {
        guard let task = tasks.first(where: { $0.id == id }), task.isActive else { return }
        if activeID == id {
            cancellationRequested = true
            update(id) { $0.phaseDescription = "取消中…" }
            activeService?.cancel()
        } else {
            queue.removeAll { $0 == id }
            update(id) { $0.status = .cancelled; $0.phaseDescription = "已取消" }
            refreshStatistics()
            if worker == nil && queue.isEmpty { finishSession() }
        }
    }

    func retry(_ id: UUID, settings: AppSettings) {
        guard let task = tasks.first(where: { $0.id == id }),
              task.status == .failed || task.status == .cancelled, requests[id] != nil else { return }
        guard settings.isPro || activeCount < settings.remainingFreeDownloads else { return }
        currentSettings = settings
        showResult = false
        update(id) { $0.status = .pending; $0.errorMessage = nil; $0.progress = 0; $0.phaseDescription = "等待中" }
        queue.append(id)
        refreshStatistics()
        startWorker()
    }

    private func startWorker() {
        isDownloading = activeID != nil || !queue.isEmpty
        guard worker == nil, !isPaused, !queue.isEmpty, let settings = currentSettings else { return }
        worker = Task { await processQueue(settings: settings) }
    }

    private func processQueue(settings: AppSettings) async {
        while !queue.isEmpty && !isPaused {
            let id = queue.removeFirst()
            guard let request = requests[id] else { continue }
            activeID = id
            cancellationRequested = false
            let service = makeService()
            activeService = service
            update(id) { $0.status = .downloading; $0.phaseDescription = "下载中" }
            do {
                let result = try await service.download(
                    url: request.song.downloadURL, outputDir: request.outputDirectory,
                    format: request.format, bitrate: request.bitrate,
                    cookieFile: settings.effectiveCookieFilePath, cookiesFromBrowser: settings.effectiveCookieBrowser,
                    proxy: settings.useProxy ? settings.proxyAddress : nil,
                    onProgress: { [weak self] value in self?.update(id) { $0.progress = value } },
                    onProcessing: { [weak self] in self?.update(id) { $0.status = .converting; $0.phaseDescription = "下载后处理" } }
                )
                update(id) {
                    $0.status = .completed; $0.progress = 1; $0.outputPath = result.path
                    $0.originalOutputPath = result.path; $0.title = result.title; $0.phaseDescription = "已完成"
                }
                MusicLibraryStore.shared.addRecord(filePath: result.path, sourceFileName: request.song.title)
                LocalSongSyncService.shared.register(title: request.song.title, artist: request.song.artist, filePath: result.path)
                settings.totalDownloadCount += 1
                settings.totalSavedMinutes += 2
            } catch {
                let cancelled = error is CancellationError || cancellationRequested
                update(id) {
                    $0.status = cancelled ? .cancelled : .failed
                    $0.errorMessage = cancelled ? nil : error.localizedDescription
                    $0.phaseDescription = cancelled ? "已取消" : "失败"
                }
            }
            activeID = nil
            activeService = nil
            refreshStatistics()
        }
        worker = nil
        if queue.isEmpty { finishSession() }
    }

    private func refreshStatistics() {
        totalCount = tasks.count
        completedCount = tasks.filter { !$0.isActive }.count
        isDownloading = activeID != nil || !queue.isEmpty
    }

    private func finishSession() {
        refreshStatistics()
        isDownloading = false
        isPaused = false
        var result = YtDlpService.BatchResult()
        result.completed = tasks.filter { $0.status == .completed }.count
        result.failed = tasks.filter { $0.status == .failed }.count
        result.skipped = tasks.filter { $0.status == .skipped }.count
        result.cancelled = tasks.filter { $0.status == .cancelled }.count
        result.totalDuration = Date().timeIntervalSince(sessionStart)
        lastResult = result
        showResult = true
    }

    private func update(_ id: UUID, _ change: (inout DownloadTask) -> Void) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        change(&tasks[index])
    }
}
