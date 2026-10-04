import Foundation

/// 下载格式选项
enum DownloadFormat: String, CaseIterable {
    case audioMP3       = "仅音频 (MP3)"
    case originalVideo  = "原画视频（保留原格式）"
    case bestVideo      = "最佳画质视频 (MP4)"

    /// yt-dlp 参数片段
    func ytDlpArgs(bitrate: String) -> [String] {
        switch self {
        case .audioMP3:
            return [
                "-x",
                "--audio-format", "mp3",
                "--audio-quality", bitrate,
                "--embed-thumbnail",
                "--add-metadata",
            ]
        case .originalVideo:
            // 保持源格式，但优先 H.264 视频流（避免 AV1/VP9 导致 macOS 无画面）
            return [
                "-S", "vcodec:h264,res,acodec:aac",
                "--write-subs", "--write-auto-subs", "--sub-langs", "all",
                "--embed-thumbnail", "--embed-metadata",
            ]
        case .bestVideo:
            // 最佳画质 + 最佳音质，合并为 mp4；优先 H.264+AAC 以确保 macOS AVPlayer 可播放
            return [
                "-f", "bv*+ba/b",
                "-S", "vcodec:h264,res,acodec:aac",
                "--merge-output-format", "mp4",
                "--embed-thumbnail", "--embed-metadata",
                "--write-subs", "--write-auto-subs", "--sub-langs", "all",
            ]
        }
    }

    /// 输出扩展名（用于查找）
    var expectedExtensions: [String] {
        switch self {
        case .audioMP3:      return ["mp3"]
        case .originalVideo: return ["mp4", "mkv", "webm", "mov", "flv", "m4a"]
        case .bestVideo:     return ["mp4", "mkv", "webm"]
        }
    }

    /// 下载弹窗中的排序（推荐项靠前）
    static let downloadMenuOrder: [DownloadFormat] = [.bestVideo, .audioMP3, .originalVideo]

    /// 弹窗按钮标题（含推荐/风险说明）
    var dialogLabel: String {
        switch self {
        case .bestVideo:     return "视频 MP4（推荐 · 本机可播放）"
        case .audioMP3:      return "仅音频 MP3（只要声音选这个）"
        case .originalVideo: return "原画视频 · 原格式（高清，可能无法在本机播放）"
        }
    }

    /// 是否为视频格式
    var isVideo: Bool { self != .audioMP3 }
}

/// yt-dlp 下载服务
@MainActor
class YtDlpService: ObservableObject {
    private let runner = ProcessRunner()
    private let toolManager = ToolManager.shared

    func cancel() { runner.terminate() }

    /// 模拟桌面 Chrome 的 User-Agent，用于绕过部分站点的基础风控
    static let browserUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36"

    /// 下载 URL 并按指定格式保存
    func download(
        url rawURL: String,
        outputDir: String,
        format: DownloadFormat = .audioMP3,
        bitrate: String = "320k",
        cookieFile: String? = nil,
        cookiesFromBrowser: String? = nil,
        proxy: String? = nil,
        onProgress: @escaping (Double) -> Void = { _ in },
        onProcessing: @escaping () -> Void = {},
        onOutput: @escaping (String) -> Void = { _ in }
    ) async throws -> (path: String, title: String) {
        try runner.checkCancellation()
        try FileUtil.ensureDirectory(outputDir)

        // URL 清洗
        guard let url = PlatformDetector.extractURL(from: rawURL), !url.isEmpty else {
            throw ServiceError.invalidInput("未检测到有效 URL：\(rawURL)")
        }

        let ytdlp = toolManager.toolPath("yt-dlp")
        let platform = PlatformDetector.detect(url: url)

        // 前置拦截不支持的平台
        if let unsupported = PlatformDetector.unsupportedPlatform(url: url) {
            throw ServiceError.invalidInput("不支持 \(unsupported)：该平台有 DRM 保护，yt-dlp 无法下载")
        }

        var args: [String] = format.ytDlpArgs(bitrate: bitrate)

        // 保留原始标题（含中文），不强制 ASCII 化；重名时自动加序号
        args += [
            "-o", "\(outputDir)/%(title)s.%(ext)s",
            "--no-overwrites",
            "--no-warnings",
            "--newline",
            "--no-colors",
            // 后处理（提取 MP3、合并视频）完成后输出实际文件路径。
            "--print", "after_move:__TUNELY_FILEPATH__%(filepath)s",
            "--no-simulate", "--no-quiet",
            // 模拟浏览器 UA，避免部分站点（如 B 站）风控拦截导致 HTTP 412
            "--user-agent", Self.browserUserAgent,
            // 网络波动/风控时自动重试
            "--retries", "10",
            "--extractor-retries", "3",
        ]

        // Bilibili 特殊处理：Referer + 请求限速，缓解 412 Precondition Failed 风控
        if platform == "Bilibili" {
            args += [
                "--referer", "https://www.bilibili.com",
                "--add-header", "Origin:https://www.bilibili.com",
                "--sleep-requests", "1",
            ]
        }

        if let cookieFile = cookieFile, !cookieFile.isEmpty {
            args += ["--cookies", cookieFile]
        }
        // 从浏览器直接读取登录 Cookie（根治 B 站 412 / 会员受限内容）
        if let cookiesFromBrowser = cookiesFromBrowser, !cookiesFromBrowser.isEmpty {
            args += ["--cookies-from-browser", cookiesFromBrowser]
        }
        if let proxy = proxy, !proxy.isEmpty {
            args += ["--proxy", proxy]
        } else if platform == "网易云音乐" {
            // macOS 系统代理可能把网易云的 HTTP 元数据请求转成 502。
            // App 未启用代理时，对网易云明确直连；手动配置代理仍优先。
            args += ["--proxy", ""]
        }

        args.append(url)

        // 运行 yt-dlp，实时捕获 stdout 解析进度和最终路径
        var lastMergedPath: String?
        var cookieAccessDenied = false
        // 进度节流：变化 >= 1% 才回调，避免高频 UI 刷新造成卡顿
        var lastReportedProgress: Double = -1
        let stream = runner.run(launchPath: ytdlp, arguments: args)

        for await line in stream {
            if line.hasPrefix("__TUNELY_FILEPATH__") {
                lastMergedPath = String(line.dropFirst("__TUNELY_FILEPATH__".count))
                continue
            }
            onOutput(line)

            if line.hasPrefix("[ExtractAudio]") || line.hasPrefix("[Merger]")
                || line.hasPrefix("[ffmpeg]") {
                onProcessing()
            }

            // 浏览器 Cookie 读取被系统拒绝（常见于 Safari 的 binarycookies 受 TCC 保护）
            if line.contains("binarycookies")
                || (line.contains("Operation not permitted") && line.range(of: "cookies", options: .caseInsensitive) != nil) {
                cookieAccessDenied = true
            }

            // 进度: [download]  45.2% of ...
            if let range = line.range(of: #"\[download\]\s+([\d.]+)%"#, options: .regularExpression) {
                let match = String(line[range])
                if let pctRange = match.range(of: #"[\d.]+"#, options: .regularExpression) {
                    let pctStr = match[pctRange]
                    if let pct = Double(pctStr) {
                        let progress = pct / 100.0
                        if progress - lastReportedProgress >= 0.01
                            || (progress >= 1.0 && lastReportedProgress < 1.0) {
                            lastReportedProgress = progress
                            onProgress(progress)
                        }
                    }
                }
            }

            // 合并完成: [Merger] Merging formats into "/path/to/file.mp4"
            if line.contains("[Merger]") || line.contains("Merging formats into") {
                if let path = extractQuotedPath(from: line) {
                    lastMergedPath = path
                }
            }

            // 已完成: [download] Destination: /path/to/file.mp3
            if line.contains("[download] Destination:") {
                if let path = line.components(separatedBy: "[download] Destination:").last?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !path.isEmpty {
                    lastMergedPath = path
                }
            }

            // 已存在跳过: [download] /path already exists
            if line.contains("already exists") {
                if let path = extractQuotedPath(from: line) ?? extractTrailingPath(from: line) {
                    lastMergedPath = path
                }
            }
        }

        let exitCode = await runner.waitUntilExit()
        try runner.checkCancellation()
        guard exitCode == 0 else {
            if cookieAccessDenied {
                throw ServiceError.cookieAccessDenied
            }
            throw ServiceError.processFailed("yt-dlp", exitCode)
        }

        // 优先使用 yt-dlp 输出中明确的路径
        if let p = lastMergedPath, FileManager.default.fileExists(atPath: p) {
            return (p, FileUtil.stem(of: p))
        }

        throw ServiceError.noOutputFile
    }

    // MARK: - 批量下载（v2.0 歌单批量）

    /// 批量下载结果
    struct BatchResult {
        var completed: Int = 0
        var failed: Int = 0
        var skipped: Int = 0
        var cancelled: Int = 0
        var totalDuration: TimeInterval = 0  // 总下载耗时
    }

    /// 批量下载歌曲（串行队列）
    /// - Parameters:
    ///   - songs: 待下载的歌曲列表
    ///   - outputDir: 输出目录
    ///   - format: 下载格式
    ///   - bitrate: 比特率
    ///   - cookieFile: Cookie 文件路径
    ///   - proxy: 代理地址
    ///   - playlistName: 来源歌单名
    ///   - onTaskUpdate: 每首歌状态更新回调（index, task）
    ///   - onProgress: 整体进度回调（completedCount, totalCount）
    /// - Returns: 批量下载结果
    func batchDownload(
        songs: [PlatformSong],
        outputDir: String,
        format: DownloadFormat = .audioMP3,
        bitrate: String = "320k",
        cookieFile: String? = nil,
        cookiesFromBrowser: String? = nil,
        proxy: String? = nil,
        playlistName: String = "",
        onTaskUpdate: @escaping (Int, DownloadTask) -> Void = { _, _ in },
        onProgress: @escaping (Int, Int) -> Void = { _, _ in }
    ) async -> BatchResult {
        var result = BatchResult()
        let startTime = Date()

        for (index, song) in songs.enumerated() {
            var task = DownloadTask(
                url: song.downloadURL,
                title: song.title,
                platform: song.platform.rawValue,
                status: .downloading,
                bitrate: bitrate,
                format: format.rawValue,
                sourcePlaylist: playlistName,
                artist: song.artist,
                duration: song.duration,
                sourcePlatform: song.platform.rawValue,
                songId: song.id
            )

            onTaskUpdate(index, task)

            do {
                let downloadResult = try await download(
                    url: song.downloadURL,
                    outputDir: outputDir,
                    format: format,
                    bitrate: bitrate,
                    cookieFile: cookieFile,
                    cookiesFromBrowser: cookiesFromBrowser,
                    proxy: proxy,
                    onProgress: { progress in
                        task.progress = progress
                        onTaskUpdate(index, task)
                    },
                    onOutput: { _ in }
                )

                task.status = .completed
                task.outputPath = downloadResult.path
                task.title = downloadResult.title
                result.completed += 1

                // 入库到音乐库
                MusicLibraryStore.shared.addRecord(
                    filePath: downloadResult.path,
                    sourceFileName: song.title
                )

            } catch {
                // 判断是否为"已存在"跳过
                if error.localizedDescription.contains("already exists") {
                    task.status = .skipped
                    result.skipped += 1
                } else {
                    task.status = .failed
                    task.errorMessage = error.localizedDescription
                    result.failed += 1
                }
            }

            onTaskUpdate(index, task)
            onProgress(result.completed + result.failed + result.skipped, songs.count)
        }

        result.totalDuration = Date().timeIntervalSince(startTime)
        return result
    }

    // MARK: - Helpers

    private func extractQuotedPath(from line: String) -> String? {
        // "xxx" 或 'xxx'
        if let r = line.range(of: #""[^"]+\.(mp4|mkv|webm|mp3|flac|m4a|ogg|mov)""#, options: .regularExpression) {
            var s = String(line[r]); s.removeFirst(); s.removeLast(); return s
        }
        if let r = line.range(of: #"'[^']+\.(mp4|mkv|webm|mp3|flac|m4a|ogg|mov)'"#, options: .regularExpression) {
            var s = String(line[r]); s.removeFirst(); s.removeLast(); return s
        }
        return nil
    }

    private func extractTrailingPath(from line: String) -> String? {
        // 最后一个 /xxx 开头的 token
        let parts = line.components(separatedBy: .whitespaces)
        for p in parts.reversed() {
            if p.hasPrefix("/") { return p }
        }
        return nil
    }
}
