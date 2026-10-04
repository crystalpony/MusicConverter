import Foundation

/// 本地任务由应用持有；转换、解密、分离共用串行队列，页面只负责展示。
@MainActor
final class LocalProcessingManager: ObservableObject {
    static let shared = LocalProcessingManager()
    static let supportedExtensions: Set<String> = [
        "mp3", "wav", "flac", "aac", "m4a", "ogg", "opus", "wma", "aiff", "aif",
        "ape", "wv", "ac3", "amr", "caf", "webm", "mp4", "mka", "mkv", "ncm"
    ]

    @Published private(set) var tasks: [ConvertTask] = []
    @Published private(set) var logOutput = ""
    @Published private(set) var isProcessing = false

    private struct Request {
        let input: String
        let outputDirectory: String
        let kind: ConvertTask.TaskKind
        let format: AudioOutputFormat
        let bitrate: String
    }
    private var requests: [UUID: Request] = [:]
    private var queue: [UUID] = []
    private var worker: Task<Void, Never>?
    private var activeID: UUID?
    private var cancelActive: (() -> Void)?
    private var cancellationRequests: Set<UUID> = []
    private var completions: [UUID: CheckedContinuation<String, Error>] = [:]
    private var phaseCallbacks: [UUID: (String) -> Void] = [:]

    private init() {}

    var activeCount: Int { tasks.filter(\.isActive).count }

    @discardableResult
    func enqueue(
        paths: [String],
        kind: ConvertTask.TaskKind,
        format: AudioOutputFormat = .mp3,
        settings: AppSettings
    ) -> Int {
        var accepted = 0
        for path in paths {
            let ext = FileUtil.ext(of: path).lowercased()
            guard Self.supportedExtensions.contains(ext) else {
                appendLog("[跳过] 不支持的文件：\(path)")
                continue
            }
            if kind == .instrumental && ext == "ncm" {
                appendLog("[跳过] NCM 文件请先解密，再生成伴奏：\(path)")
                continue
            }
            let actualKind: ConvertTask.TaskKind = ext == "ncm" ? .decrypt : kind
            guard !tasks.contains(where: {
                $0.inputPath == path && $0.kind == actualKind && $0.isActive
            }) else { continue }
            if !settings.isPro && activeCount >= settings.effectiveConvertLimit { break }
            append(Request(input: path, outputDirectory: settings.resolvedOutputDirectory,
                           kind: actualKind, format: format, bitrate: settings.defaultBitrate))
            accepted += 1
        }
        startWorker()
        return accepted
    }

    /// 下载后的伴奏也进入同一队列，避免重复安装组件或同时分离挤占内存。
    func generateInstrumental(
        from input: String,
        outputDirectory: String,
        onTaskCreated: @escaping (UUID) -> Void,
        onPhase: @escaping (String) -> Void
    ) async throws -> String {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            let id = append(Request(input: input, outputDirectory: outputDirectory,
                                    kind: .instrumental, format: .mp3, bitrate: "320k"))
            completions[id] = continuation
            phaseCallbacks[id] = onPhase
            onTaskCreated(id)
            startWorker()
        }
    }

    func cancel(_ id: UUID) {
        guard let task = tasks.first(where: { $0.id == id }), task.isActive else { return }
        if activeID == id {
            cancellationRequests.insert(id)
            update(id) { $0.phaseDescription = "取消中…" }
            cancelActive?()
        } else {
            queue.removeAll { $0 == id }
            update(id) { $0.status = .cancelled; $0.phaseDescription = "已取消" }
            complete(id, result: .failure(CancellationError()))
        }
    }

    func retry(_ id: UUID, settings: AppSettings) {
        guard let task = tasks.first(where: { $0.id == id }),
              task.status == .failed || task.status == .cancelled,
              requests[id] != nil else { return }
        guard settings.isPro || activeCount < settings.effectiveConvertLimit else {
            appendLog("[限制] 请等待当前任务结束后重试")
            return
        }
        update(id) {
            $0.status = .pending; $0.progress = 0; $0.errorMessage = nil
            $0.phaseDescription = "等待中"; $0.outputPath = ""
        }
        cancellationRequests.remove(id)
        queue.append(id)
        startWorker()
    }

    @discardableResult
    private func append(_ request: Request) -> UUID {
        // 只清理已结束的会话记录，保留等待/活动任务和异步调用者。
        if tasks.count >= 200,
           let index = tasks.firstIndex(where: { !$0.isActive && completions[$0.id] == nil }) {
            requests.removeValue(forKey: tasks[index].id)
            tasks.remove(at: index)
        }
        var task = ConvertTask(inputPath: request.input, title: FileUtil.stem(of: request.input),
                               kind: request.kind, bitrate: request.bitrate)
        task.format = request.kind == .instrumental ? "MP3 伴奏" : request.format.rawValue
        task.phaseDescription = "等待中"
        tasks.append(task)
        requests[task.id] = request
        queue.append(task.id)
        return task.id
    }

    private func startWorker() {
        guard worker == nil, !queue.isEmpty else { return }
        isProcessing = true
        worker = Task { await processQueue() }
    }

    private func processQueue() async {
        while !queue.isEmpty {
            let id = queue.removeFirst()
            guard let request = requests[id] else { continue }
            activeID = id
            do {
                let output: String
                switch request.kind {
                case .convert:
                    let service = FFmpegService()
                    cancelActive = { service.cancel() }
                    setPhase(id, status: .converting, description: "转换为 \(request.format.rawValue)")
                    output = try await service.convert(
                        inputPath: request.input, outputDir: request.outputDirectory,
                        bitrate: request.bitrate, format: request.format,
                        onProgress: { [weak self] value in self?.update(id) { $0.progress = value } },
                        onOutput: { [weak self] line in self?.appendLog(line) }
                    )
                case .decrypt:
                    let service = NcmdumpService()
                    cancelActive = { service.cancel() }
                    setPhase(id, status: .decrypting, description: "解密 NCM")
                    let result = try await service.decrypt(
                        inputPath: request.input, outputDir: request.outputDirectory,
                        onOutput: { [weak self] line in self?.appendLog(line) }
                    )
                    output = result.path
                    update(id) { $0.format = result.format.uppercased() }
                case .instrumental:
                    let service = AudioSeparatorService()
                    cancelActive = { service.cancel() }
                    setPhase(id, status: .preparing, description: "准备伴奏组件（首次需联网）")
                    try await service.prepare { [weak self] line in self?.appendLog(line) }
                    setPhase(id, status: .separating, description: "分离人声，保留原曲")
                    output = try await service.makeInstrumental(
                        from: request.input, outputDirectory: request.outputDirectory,
                        onOutput: { [weak self] line in self?.appendLog(line) }
                    )
                }
                update(id) {
                    $0.status = .completed; $0.progress = 1
                    $0.outputPath = output; $0.phaseDescription = "已完成"
                }
                MusicLibraryStore.shared.addRecord(filePath: output, sourceFileName: FileUtil.stem(of: request.input))
                appendLog("[完成] \(output)")
                complete(id, result: .success(output))
            } catch {
                let cancelled = error is CancellationError || cancellationRequests.contains(id)
                update(id) {
                    $0.status = cancelled ? .cancelled : .failed
                    $0.errorMessage = cancelled ? nil : error.localizedDescription
                    $0.phaseDescription = cancelled ? "已取消" : "失败"
                }
                appendLog(cancelled ? "[取消] \(request.input)" : "[错误] \(error.localizedDescription)")
                complete(id, result: .failure(cancelled ? CancellationError() : error))
            }
            cancellationRequests.remove(id)
            activeID = nil
            cancelActive = nil
        }
        isProcessing = false
        worker = nil
    }

    private func setPhase(_ id: UUID, status: ConvertTask.TaskStatus, description: String) {
        update(id) { $0.status = status; $0.phaseDescription = description }
        phaseCallbacks[id]?(description)
    }

    private func complete(_ id: UUID, result: Result<String, Error>) {
        completions.removeValue(forKey: id)?.resume(with: result)
        phaseCallbacks.removeValue(forKey: id)
    }

    private func update(_ id: UUID, _ change: (inout ConvertTask) -> Void) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        change(&tasks[index])
    }

    private func appendLog(_ line: String) {
        if line.contains("%|") { return }
        logOutput += line + "\n"
        if logOutput.count > 20_000 { logOutput = String(logOutput.suffix(10_000)) }
    }
}
