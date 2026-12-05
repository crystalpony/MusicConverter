import Foundation

/// 下载格式选项
enum DownloadFormat: String, CaseIterable {
    case audioMP3       = "仅音频 (MP3)"
    case originalVideo  = "原画视频（保留原格式）"
    case bestVideo      = "最佳画质视频 (MP4)"

    /// yt-dlp 参数片段
    func ytDlpArgs(bitrate: String, maxVideoHeight: Int? = nil) -> [String] {
        let selector = maxVideoHeight.map { "bv*[height<=\($0)]+ba/b[height<=\($0)]" } ?? "bv*+ba/b"
        // 分辨率优先，同分辨率再优先 H.264 和更高码率。旧顺序会把低分辨率 H.264
        // 排在更高分辨率的 HEVC/AV1 前面，导致“最佳画质”实际降档。
        let videoSort = "res,vcodec:h264,tbr,acodec:aac"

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
            // 保持源格式；用户选择清晰度时先限制流，再在同分辨率内兼容播放器。
            return [
                "-f", selector,
                "-S", videoSort,
                "--write-subs", "--write-auto-subs", "--sub-langs", "all",
                "--embed-thumbnail", "--embed-metadata",
            ]
        case .bestVideo:
            // 最佳画质 + 最佳音质，合并为 mp4。
            return [
                "-f", selector,
                "-S", videoSort,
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

/// 视频清晰度选项
struct VideoQualityOption: Identifiable, Hashable {
    /// nil 表示自动选择当前账号可用的最高清晰度
    let height: Int?
    let label: String
    let isAvailable: Bool

    var id: String { "\(height ?? 0)-\(label)" }

    static let highestAvailable = VideoQualityOption(
        height: nil,
        label: "最高可用画质",
        isAvailable: true
    )
}

/// 番剧选集。
struct BilibiliEpisodeOption: Identifiable, Hashable {
    let id: Int
    let title: String
    let subtitle: String
    let url: String
    let coverURL: String
    let duration: TimeInterval
    let isCurrent: Bool
    let requiresPremium: Bool
    let collectionTitle: String

    var displayTitle: String {
        subtitle.isEmpty ? title : "\(title) · \(subtitle)"
    }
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
        maxVideoHeight: Int? = nil,
        writeBilibiliDanmaku: Bool = false,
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

        var args: [String] = format.ytDlpArgs(bitrate: bitrate, maxVideoHeight: maxVideoHeight)

        // 保留原始标题（含中文），不强制 ASCII 化；重名时自动加序号
        args += [
            "-o", "\(outputDir)/%(title)s.%(ext)s",
            // 单链接下载只取当前分集，避免多P视频被整个下载且同名互相覆盖
            "--no-playlist",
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
            "--fragment-retries", "20",
            "--extractor-retries", "3",
            "--no-update",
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
            if writeBilibiliDanmaku && platform == "Bilibili" {
                do {
                    let pages = try await fetchBilibiliPages(url: url)
                    guard let page = selectedBilibiliPage(from: pages, url: url) else {
                        throw ServiceError.invalidInput("未找到当前 B 站视频分集信息")
                    }
                    let saved = try await saveBilibiliDanmaku(
                        pages: [page],
                        outputPath: p,
                        url: url
                    )
                    onOutput("[弹幕] 已保存 \(saved.count) 个文件：\(saved.joined(separator: "、"))")
                } catch {
                    // 弹幕失败不影响视频下载结果，但必须明确告知用户。
                    onOutput("[弹幕] 保存失败：\(error.localizedDescription)")
                }
            }
            return (p, FileUtil.stem(of: p))
        }

        throw ServiceError.noOutputFile
    }

    // MARK: - 多分P长视频（探测 + 全集下载 + 拼接完整版）

    /// 分P探测结果
    struct PlaylistProbe {
        let title: String
        let partCount: Int
    }

    /// B 站视频探测结果：清晰度、会员受限提示和多分P信息
    struct BilibiliProbe {
        let title: String
        let partCount: Int
        let episodes: [BilibiliEpisodeOption]
        let qualities: [VideoQualityOption]
        let unavailableQualities: [String]
        let accountHint: String?
    }

    /// 探测 B 站当前视频的可用清晰度，并区分登录后才会出现的会员档位。
    func probeBilibiliVideo(
        url rawURL: String,
        cookieFile: String? = nil,
        cookiesFromBrowser: String? = nil,
        proxy: String? = nil
    ) async -> BilibiliProbe? {
        guard let extracted = PlatformDetector.extractURL(from: rawURL) else { return nil }
        let canonicalURL = PlatformDetector.canonicalBilibiliURL(extracted)
        let episodeList = await fetchBilibiliEpisodeList(url: canonicalURL)
        let qualityProbeURL: String
        if canonicalURL.contains("/bangumi/play/ss"),
           let firstEpisode = episodeList?.episodes.first {
            qualityProbeURL = firstEpisode.url
        } else {
            qualityProbeURL = canonicalURL
        }
        let ytdlp = toolManager.toolPath("yt-dlp")

        var args: [String] = [
            "-J", "--no-playlist", "--no-update",
            "--user-agent", Self.browserUserAgent,
            "--retries", "5",
            "--extractor-retries", "3",
            "--referer", "https://www.bilibili.com",
            "--add-header", "Origin:https://www.bilibili.com",
        ]
        if let cookieFile, !cookieFile.isEmpty { args += ["--cookies", cookieFile] }
        if let cookiesFromBrowser, !cookiesFromBrowser.isEmpty { args += ["--cookies-from-browser", cookiesFromBrowser] }
        if let proxy, !proxy.isEmpty { args += ["--proxy", proxy] }
        args.append(qualityProbeURL)

        guard let captured = await Self.captureProcessOutput(launchPath: ytdlp, arguments: args),
              captured.exitCode == 0,
              let json = try? JSONSerialization.jsonObject(with: captured.stdout) as? [String: Any] else {
            return nil
        }

        let title = episodeList?.title ?? (json["title"] as? String) ?? "未命名视频"
        let formats = (json["formats"] as? [[String: Any]]) ?? []
        var bestByHeight: [Int: (label: String, isH264: Bool, bitrate: Double)] = [:]
        for format in formats {
            guard (format["vcodec"] as? String).map({ $0 != "none" }) == true,
                  let height = format["height"] as? Int,
                  height > 0 else { continue }
            let codec = (format["vcodec"] as? String) ?? ""
            let isH264 = codec.hasPrefix("avc")
            let bitrate = (format["tbr"] as? Double) ?? 0
            let rawLabel = (format["format"] as? String) ?? "\(height)P"
            let label = rawLabel.components(separatedBy: " - ").first ?? rawLabel
            if let current = bestByHeight[height] {
                let codecBetter = isH264 && !current.isH264
                let sameCodecHigherBitrate = isH264 == current.isH264 && bitrate > current.bitrate
                if codecBetter || sameCodecHigherBitrate {
                    bestByHeight[height] = (label, isH264, bitrate)
                }
            } else {
                bestByHeight[height] = (label, isH264, bitrate)
            }
        }

        let available = bestByHeight.keys.sorted(by: >).map {
            VideoQualityOption(
                height: $0,
                label: bestByHeight[$0]?.label ?? "\($0)P",
                isAvailable: true
            )
        }
        let stderr = String(data: captured.stderr, encoding: .utf8) ?? ""
        let unavailable = Self.parseUnavailableBilibiliQualities(stderr)
        let pages = (try? await fetchBilibiliPages(url: canonicalURL)) ?? []
        let lowerError = stderr.lowercased()
        let cookieReadFailed = lowerError.contains("binarycookies")
            || lowerError.contains("could not find")
            || (lowerError.contains("cookies") && lowerError.contains("operation not permitted"))
        let accountHint: String?
        if cookieReadFailed {
            accountHint = "浏览器 Cookie 读取失败。请检查浏览器配置名；Safari 还需为 App 开启完全磁盘访问，或改用 Cookie 文件。"
        } else if !unavailable.isEmpty {
            accountHint = "更高画质未出现在当前列表中。请确认所选浏览器配置已登录 B 站会员，或配置有效的 B 站 Cookie 文件。"
        } else if cookiesFromBrowser == nil && (cookieFile == nil || cookieFile?.isEmpty == true) {
            accountHint = "未配置 B 站登录 Cookie；会员视频可能只能取得试看或较低画质。"
        } else {
            accountHint = nil
        }

        return BilibiliProbe(
            title: title,
            partCount: max(1, pages.count),
            episodes: episodeList?.episodes ?? [],
            qualities: [.highestAvailable] + available,
            unavailableQualities: unavailable,
            accountHint: accountHint
        )
    }

    /// 合并多个搜索结果的选集，用于一次选择多部连续作品或电影系列。
    func probeBilibiliCollection(
        urls: [String],
        cookieFile: String? = nil,
        cookiesFromBrowser: String? = nil,
        proxy: String? = nil
    ) async -> BilibiliProbe? {
        var probes: [BilibiliProbe] = []
        for url in urls {
            if let probe = await probeBilibiliVideo(
                url: url,
                cookieFile: cookieFile,
                cookiesFromBrowser: cookiesFromBrowser,
                proxy: proxy
            ) {
                probes.append(probe)
            }
        }
        guard let first = probes.first else { return nil }
        var seen: Set<Int> = []
        var episodes: [BilibiliEpisodeOption] = []
        for probe in probes {
            for episode in probe.episodes where seen.insert(episode.id).inserted {
                episodes.append(BilibiliEpisodeOption(
                    id: episode.id,
                    title: "\(probe.title) · \(episode.title)",
                    subtitle: episode.subtitle,
                    url: episode.url,
                    coverURL: episode.coverURL,
                    duration: episode.duration,
                    isCurrent: episode.isCurrent,
                    requiresPremium: episode.requiresPremium,
                    collectionTitle: probe.title
                ))
            }
        }
        let title = probes.count <= 3
            ? probes.map(\.title).joined(separator: " / ")
            : "\(probes.prefix(2).map(\.title).joined(separator: " / ")) 等 \(probes.count) 部"
        return BilibiliProbe(
            title: title,
            partCount: 1,
            episodes: episodes,
            qualities: first.qualities,
            unavailableQualities: Array(Set(probes.flatMap(\.unavailableQualities))).sorted(),
            accountHint: probes.compactMap(\.accountHint).first
        )
    }

    /// 探测 URL 是否为多分P视频（如 B 站将电影拆成数十个分集）
    /// 返回 nil 表示单集视频或探测失败（调用方按单集下载即可）
    func probeParts(
        url rawURL: String,
        cookieFile: String? = nil,
        cookiesFromBrowser: String? = nil,
        proxy: String? = nil
    ) async -> PlaylistProbe? {
        guard let rawExtracted = PlatformDetector.extractURL(from: rawURL) else { return nil }
        // 带 ?p= 的分集链接 yt-dlp 只会识别为单集，探测必须用去参数的纯 BV 链接
        let url = PlatformDetector.canonicalBilibiliURL(rawExtracted)
        let ytdlp = toolManager.toolPath("yt-dlp")

        var args: [String] = [
            "-J", "--flat-playlist", "--no-warnings",
            "--user-agent", Self.browserUserAgent,
            "--retries", "5",
            "--extractor-retries", "3",
        ]
        if PlatformDetector.detect(url: url) == "Bilibili" {
            args += [
                "--referer", "https://www.bilibili.com",
                "--add-header", "Origin:https://www.bilibili.com",
            ]
        }
        if let cookieFile, !cookieFile.isEmpty { args += ["--cookies", cookieFile] }
        if let cookiesFromBrowser, !cookiesFromBrowser.isEmpty { args += ["--cookies-from-browser", cookiesFromBrowser] }
        if let proxy, !proxy.isEmpty { args += ["--proxy", proxy] }
        args.append(url)

        // JSON 为单行大输出，逐行流式读取可能截断多字节字符，需整块捕获 stdout
        guard let data = await Self.captureStdout(launchPath: ytdlp, arguments: args),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        guard let type = json["_type"] as? String, type == "playlist",
              let entries = json["entries"] as? [[String: Any]], entries.count > 1 else {
            return nil
        }
        let title = (json["title"] as? String) ?? "未命名视频"
        return PlaylistProbe(title: title, partCount: entries.count)
    }

    /// 下载全部分P并用 ffmpeg 无损拼接为一个完整 MP4
    /// - 各分P统一转为 H.264+AAC MP4（同源分P编码一致，concat 流拷贝无损秒级完成）
    func downloadAndMergeParts(
        url rawURL: String,
        outputDir: String,
        mergedTitle: String,
        maxVideoHeight: Int? = nil,
        writeBilibiliDanmaku: Bool = false,
        cookieFile: String? = nil,
        cookiesFromBrowser: String? = nil,
        proxy: String? = nil,
        onProgress: @escaping (Double) -> Void = { _ in },
        onPartUpdate: @escaping (Int, Int) -> Void = { _, _ in },
        onOutput: @escaping (String) -> Void = { _ in }
    ) async throws -> (path: String, title: String) {
        try runner.checkCancellation()
        try FileUtil.ensureDirectory(outputDir)
        guard let rawExtracted = PlatformDetector.extractURL(from: rawURL), !rawExtracted.isEmpty else {
            throw ServiceError.invalidInput("未检测到有效 URL：\(rawURL)")
        }
        // 全集下载同样必须用去参数的纯 BV 链接（带 ?p= 只会下载单集）
        let url = PlatformDetector.canonicalBilibiliURL(rawExtracted)

        let ytdlp = toolManager.toolPath("yt-dlp")
        let ffmpeg = toolManager.toolPath("ffmpeg")
        let fm = FileManager.default
        let selector = maxVideoHeight.map { "bv*[height<=\($0)]+ba/b[height<=\($0)]" } ?? "bv*+ba/b"

        // 分P临时目录（放在输出目录下的隐藏目录，保证与最终文件同卷，移动为原子操作）
        let workDir = "\(outputDir)/.tunely-parts-\(UUID().uuidString.prefix(8))"
        try FileUtil.ensureDirectory(workDir)
        defer { try? fm.removeItem(atPath: workDir) }

        // 1) 下载全部分P：按 playlist_index 命名保证拼接顺序
        var args: [String] = [
            "-f", selector,
            "-S", "res,vcodec:h264,tbr,acodec:aac",
            "--merge-output-format", "mp4",
            "--yes-playlist",
            "-o", "\(workDir)/%(playlist_index)05d.%(ext)s",
            "--no-overwrites",
            "--no-warnings",
            "--newline",
            "--no-colors",
            "--user-agent", Self.browserUserAgent,
            "--retries", "10",
            "--fragment-retries", "20",
            "--extractor-retries", "3",
            "--no-update",
        ]
        if PlatformDetector.detect(url: url) == "Bilibili" {
            args += [
                "--referer", "https://www.bilibili.com",
                "--add-header", "Origin:https://www.bilibili.com",
                "--sleep-requests", "1",
            ]
        }
        if let cookieFile, !cookieFile.isEmpty { args += ["--cookies", cookieFile] }
        if let cookiesFromBrowser, !cookiesFromBrowser.isEmpty { args += ["--cookies-from-browser", cookiesFromBrowser] }
        if let proxy, !proxy.isEmpty { args += ["--proxy", proxy] }
        args.append(url)

        var currentPart = 0
        var totalParts = 0
        var lastReportedProgress: Double = -1
        let stream = runner.run(launchPath: ytdlp, arguments: args)

        for await line in stream {
            onOutput(line)

            // 分P进度: [download] Downloading item 5 of 63（旧版为 Downloading video 5 of 63）
            if let r = line.range(of: #"Downloading (item|video) (\d+) of (\d+)"#, options: .regularExpression) {
                let nums = String(line[r]).components(separatedBy: .whitespaces).compactMap { Int($0) }
                if nums.count == 2 {
                    currentPart = nums[0]
                    totalParts = nums[1]
                    onPartUpdate(currentPart, totalParts)
                }
            }

            // 单分P百分比 → 折算总进度：(已完成分P + 当前分P进度) / 总分P
            if let range = line.range(of: #"\[download\]\s+([\d.]+)%"#, options: .regularExpression),
               let pctRange = String(line[range]).range(of: #"[\d.]+"#, options: .regularExpression),
               let pct = Double(String(line[range])[pctRange]), totalParts > 0 {
                let progress = (Double(currentPart - 1) + pct / 100.0) / Double(totalParts)
                if progress - lastReportedProgress >= 0.005 {
                    lastReportedProgress = progress
                    onProgress(min(progress, 0.99))
                }
            }
        }

        let exitCode = await runner.waitUntilExit()
        try runner.checkCancellation()
        guard exitCode == 0 else {
            throw ServiceError.processFailed("yt-dlp", exitCode)
        }

        // 2) 收集分P文件并按序号排序
        let parts = ((try? fm.contentsOfDirectory(atPath: workDir)) ?? [])
            .filter { $0.hasSuffix(".mp4") }
            .sorted()
        guard !parts.isEmpty else { throw ServiceError.noOutputFile }

        // 3) 生成 concat 清单，ffmpeg 流拷贝无损拼接
        let listPath = "\(workDir)/concat.txt"
        let listContent = parts.map { "file '\(workDir)/\($0)'" }.joined(separator: "\n")
        try listContent.write(toFile: listPath, atomically: true, encoding: .utf8)

        // 目标文件名去重
        let safeTitle = mergedTitle.replacingOccurrences(of: "/", with: "_")
        var mergedPath = "\(outputDir)/\(safeTitle) 完整版.mp4"
        var suffix = 1
        while fm.fileExists(atPath: mergedPath) {
            mergedPath = "\(outputDir)/\(safeTitle) 完整版 (\(suffix)).mp4"
            suffix += 1
        }

        onOutput("[拼接] 开始拼接 \(parts.count) 个分集 → \(mergedPath)")
        let ffArgs = ["-nostdin", "-n", "-f", "concat", "-safe", "0", "-i", listPath, "-c", "copy", mergedPath]
        let ffStream = runner.run(launchPath: ffmpeg, arguments: ffArgs)
        for await line in ffStream { onOutput(line) }
        let ffExit = await runner.waitUntilExit()
        try runner.checkCancellation()
        guard ffExit == 0, fm.fileExists(atPath: mergedPath) else {
            throw ServiceError.processFailed("ffmpeg 拼接", ffExit)
        }

        if writeBilibiliDanmaku {
            do {
                let pages = try await fetchBilibiliPages(url: url)
                let saved = try await saveBilibiliDanmaku(pages: pages, outputPath: mergedPath, url: url)
                onOutput("[弹幕] 已保存 \(saved.count) 个文件：\(saved.joined(separator: "、"))")
            } catch {
                onOutput("[弹幕] 保存失败：\(error.localizedDescription)")
            }
        }

        onProgress(1.0)
        return (mergedPath, FileUtil.stem(of: mergedPath))
    }

    // MARK: - Bilibili 弹幕

    private struct BilibiliPage {
        let aid: Int
        let cid: Int
        let title: String
        let duration: TimeInterval
    }

    private struct BilibiliDanmaku {
        let progress: TimeInterval
        let mode: Int
        let fontSize: Int
        let color: UInt32
        let text: String
    }

    private static func parseUnavailableBilibiliQualities(_ stderr: String) -> [String] {
        let pattern = #"Format\(s\) (.+?) are missing;"#
        guard let range = stderr.range(of: pattern, options: .regularExpression) else { return [] }
        let matched = String(stderr[range])
        guard let contentStart = matched.range(of: "Format(s) ")?.upperBound,
              let contentEnd = matched.range(of: " are missing;")?.lowerBound else {
            return []
        }
        return matched[contentStart..<contentEnd]
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private struct BilibiliEpisodeList {
        let title: String
        let episodes: [BilibiliEpisodeOption]
    }

    private func fetchBilibiliEpisodeList(url rawURL: String) async -> BilibiliEpisodeList? {
        guard let resolved = try? await resolvedBilibiliURL(rawURL) else { return nil }
        let selectedEpisodeID: Int?
        let endpoint: String
        if let episodeValue = Self.firstMatch(in: resolved, pattern: #"bangumi/play/ep(\d+)"#),
           let episodeID = Int(episodeValue) {
            selectedEpisodeID = episodeID
            endpoint = "https://api.bilibili.com/pgc/view/web/season?ep_id=\(episodeID)"
        } else if let seasonValue = Self.firstMatch(in: resolved, pattern: #"bangumi/play/ss(\d+)"#),
                  let seasonID = Int(seasonValue) {
            selectedEpisodeID = nil
            endpoint = "https://api.bilibili.com/pgc/view/web/season?season_id=\(seasonID)"
        } else {
            return nil
        }

        guard let json = try? await requestBilibiliJSON(endpoint, referer: resolved),
              let result = json["result"] as? [String: Any],
              let rawEpisodes = result["episodes"] as? [[String: Any]] else {
            return nil
        }
        let episodes = rawEpisodes.enumerated().compactMap { index, episode -> BilibiliEpisodeOption? in
            guard let epID = (episode["ep_id"] as? NSNumber)?.intValue else { return nil }
            let shortTitle = (episode["title"] as? String) ?? "\(index + 1)"
            let displayShortTitle = shortTitle.allSatisfy(\.isNumber)
                ? "第\(shortTitle)话"
                : shortTitle
            let longTitle = (episode["long_title"] as? String) ?? ""
            let badges = (episode["badges"] as? [[String: Any]]) ?? []
            let requiresPremium = badges.contains {
                (($0["text"] as? String) ?? "").contains("会员")
            }
            let rawCover = (episode["cover"] as? String) ?? ""
            let coverURL = rawCover.replacingOccurrences(of: "http://", with: "https://")
            return BilibiliEpisodeOption(
                id: epID,
                title: displayShortTitle,
                subtitle: longTitle,
                url: "https://www.bilibili.com/bangumi/play/ep\(epID)",
                coverURL: coverURL,
                duration: ((episode["duration"] as? NSNumber)?.doubleValue ?? 0) / 1000,
                isCurrent: selectedEpisodeID == epID,
                requiresPremium: requiresPremium,
                collectionTitle: (result["title"] as? String)
                    ?? (result["season_title"] as? String)
                    ?? "未命名剧集"
            )
        }
        guard !episodes.isEmpty else { return nil }
        let seasonTitle = (result["title"] as? String)
            ?? (result["season_title"] as? String)
            ?? "未命名番剧"
        return BilibiliEpisodeList(title: seasonTitle, episodes: episodes)
    }

    private func fetchBilibiliPages(url rawURL: String) async throws -> [BilibiliPage] {
        let url = try await resolvedBilibiliURL(rawURL)
        if let videoID = Self.firstMatch(in: url, pattern: #"BV[0-9A-Za-z]+"#) {
            let endpoint = "https://api.bilibili.com/x/web-interface/view?bvid=\(videoID)"
            let json = try await requestBilibiliJSON(endpoint, referer: url)
            guard let data = json["data"] as? [String: Any],
                  let pages = data["pages"] as? [[String: Any]] else { return [] }
            return pages.compactMap { page in
                guard let aid = page["cid"] != nil ? data["aid"] as? Int : nil,
                      let cid = page["cid"] as? Int else { return nil }
                return BilibiliPage(
                    aid: aid,
                    cid: cid,
                    title: (page["part"] as? String) ?? (data["title"] as? String) ?? "未命名分集",
                    duration: (page["duration"] as? NSNumber)?.doubleValue ?? 0
                )
            }
        }

        if let episodeID = Self.firstMatch(in: url, pattern: #"bangumi/play/ep(\d+)"#) {
            let endpoint = "https://api.bilibili.com/pgc/view/web/season?ep_id=\(episodeID)"
            return try await fetchBilibiliPGCpages(
                endpoint: endpoint,
                referer: url,
                selectedEpisodeID: Int(episodeID)
            )
        }
        if let seasonID = Self.firstMatch(in: url, pattern: #"bangumi/play/ss(\d+)"#) {
            let endpoint = "https://api.bilibili.com/pgc/view/web/season?season_id=\(seasonID)"
            return try await fetchBilibiliPGCpages(endpoint: endpoint, referer: url)
        }
        return []
    }

    private func fetchBilibiliPGCpages(
        endpoint: String,
        referer: String,
        selectedEpisodeID: Int? = nil
    ) async throws -> [BilibiliPage] {
        let json = try await requestBilibiliJSON(endpoint, referer: referer)
        guard let result = json["result"] as? [String: Any],
              let episodes = result["episodes"] as? [[String: Any]] else { return [] }
        return episodes.compactMap { episode in
            guard let aid = (episode["aid"] as? NSNumber)?.intValue,
                  let cid = (episode["cid"] as? NSNumber)?.intValue else { return nil }
            if let selectedEpisodeID,
               (episode["ep_id"] as? NSNumber)?.intValue != selectedEpisodeID {
                return nil
            }
            let longTitle = (episode["long_title"] as? String) ?? ""
            let shortTitle = (episode["title"] as? String) ?? ""
            let shareTitle = (episode["share_copy"] as? String) ?? ""
            let title = !longTitle.isEmpty ? longTitle
                : (!shortTitle.isEmpty ? shortTitle
                : (!shareTitle.isEmpty ? shareTitle : "未命名分集"))
            // PGC API 的 duration 通常为毫秒。
            let rawDuration = (episode["duration"] as? NSNumber)?.doubleValue ?? 0
            return BilibiliPage(aid: aid, cid: cid, title: title, duration: rawDuration / 1000)
        }
    }

    private func requestBilibiliJSON(_ endpoint: String, referer: String) async throws -> [String: Any] {
        guard let url = URL(string: endpoint) else {
            throw ServiceError.invalidInput("无效的 B 站接口地址")
        }
        var request = URLRequest(url: url)
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Origin")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ServiceError.processFailed("B 站接口", -1)
        }
        if let code = (json["code"] as? NSNumber)?.intValue, code != 0 {
            let message = (json["message"] as? String) ?? "请求失败"
            throw ServiceError.invalidInput("B 站接口返回 \(code)：\(message)")
        }
        return json
    }

    private func resolvedBilibiliURL(_ rawURL: String) async throws -> String {
        guard let extracted = PlatformDetector.extractURL(from: rawURL) else {
            throw ServiceError.invalidInput("未检测到有效 B 站链接")
        }
        guard extracted.contains("b23.tv") else { return extracted }
        guard let url = URL(string: extracted) else {
            throw ServiceError.invalidInput("无效的 B 站短链接")
        }
        var request = URLRequest(url: url)
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        let (_, response) = try await URLSession.shared.data(for: request)
        return response.url?.absoluteString ?? extracted
    }

    private func selectedBilibiliPage(from pages: [BilibiliPage], url: String) -> BilibiliPage? {
        guard let components = URLComponents(string: url),
              let pageValue = components.queryItems?.first(where: { $0.name == "p" })?.value,
              let pageNumber = Int(pageValue) else {
            return pages.first
        }
        let index = max(0, pageNumber - 1)
        return pages.indices.contains(index) ? pages[index] : pages.first
    }

    private func saveBilibiliDanmaku(
        pages: [BilibiliPage],
        outputPath: String,
        url: String
    ) async throws -> [String] {
        let selectedPages: [BilibiliPage]
        if pages.count <= 1 {
            guard let page = selectedBilibiliPage(from: pages, url: url) ?? pages.first else {
                throw ServiceError.invalidInput("未找到当前视频的弹幕分集信息")
            }
            selectedPages = [page]
        } else {
            selectedPages = pages
        }

        var combined: [BilibiliDanmaku] = []
        var offset: TimeInterval = 0
        for page in selectedPages {
            let comments = try await fetchBilibiliDanmaku(page: page)
            combined.append(contentsOf: comments.map {
                BilibiliDanmaku(
                    progress: $0.progress + offset,
                    mode: $0.mode,
                    fontSize: $0.fontSize,
                    color: $0.color,
                    text: $0.text
                )
            })
            offset += max(page.duration, comments.map(\.progress).max() ?? 0)
        }
        guard !combined.isEmpty else {
            throw ServiceError.invalidInput("该视频没有可用弹幕")
        }
        combined.sort { $0.progress < $1.progress }

        let basePath = (outputPath as NSString).deletingPathExtension
        let xmlPath = basePath + ".xml"
        let assPath = basePath + ".ass"
        let xml = Self.bilibiliDanmakuXML(combined)
        let ass = Self.bilibiliDanmakuASS(combined)
        try xml.write(toFile: xmlPath, atomically: true, encoding: .utf8)
        try ass.write(toFile: assPath, atomically: true, encoding: .utf8)
        return [xmlPath, assPath]
    }

    private func fetchBilibiliDanmaku(page: BilibiliPage) async throws -> [BilibiliDanmaku] {
        let segmentCount = max(1, Int(ceil(max(page.duration, 1) / 360)))
        var comments: [BilibiliDanmaku] = []
        for segment in 1...segmentCount {
            var components = URLComponents(string: "https://api.bilibili.com/x/v2/dm/web/seg.so")!
            components.queryItems = [
                URLQueryItem(name: "type", value: "1"),
                URLQueryItem(name: "oid", value: "\(page.cid)"),
                URLQueryItem(name: "pid", value: "\(page.aid)"),
                URLQueryItem(name: "segment_index", value: "\(segment)"),
            ]
            guard let url = components.url else { continue }
            var request = URLRequest(url: url)
            request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Referer")
            request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Origin")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw ServiceError.processFailed("B 站弹幕接口", -1)
            }
            comments.append(contentsOf: Self.parseBilibiliDanmaku(data))
            if segment < segmentCount {
                try await Task.sleep(nanoseconds: 150_000_000)
            }
        }
        return comments
    }

    private static func parseBilibiliDanmaku(_ data: Data) -> [BilibiliDanmaku] {
        var outer = ProtoReader(data: data)
        var comments: [BilibiliDanmaku] = []
        while let field = outer.nextField() {
            guard field.number == 1, field.wireType == 2, let payload = field.bytes else { continue }
            var inner = ProtoReader(data: payload)
            var progress: TimeInterval?
            var mode = 1
            var fontSize = 25
            var color: UInt32 = 0xFFFFFF
            var text = ""
            while let item = inner.nextField() {
                guard item.wireType == 0 || item.wireType == 2 else { continue }
                switch item.number {
                case 2: progress = TimeInterval(item.varint ?? 0) / 1000
                case 3: mode = Int(item.varint ?? 1)
                case 4: fontSize = Int(item.varint ?? 25)
                case 5: color = UInt32(truncatingIfNeeded: item.varint ?? 0xFFFFFF)
                case 7: text = item.bytes.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                default: break
                }
            }
            if let progress, !text.isEmpty {
                comments.append(BilibiliDanmaku(
                    progress: progress,
                    mode: mode,
                    fontSize: fontSize,
                    color: color,
                    text: text
                ))
            }
        }
        return comments
    }

    private static func bilibiliDanmakuXML(_ comments: [BilibiliDanmaku]) -> String {
        let items = comments.map { comment in
            let text = xmlEscaped(comment.text)
            let timestamp = Int(Date().timeIntervalSince1970)
            return #"<d p="\#(String(format: "%.3f", comment.progress)),\#(comment.mode),\#(comment.fontSize),\#(comment.color),\#(timestamp),0,0,0">\#(text)</d>"#
        }
        return "<?xml version=\"1.0\" encoding=\"UTF-8\"?><i>\n\(items.joined(separator: "\n"))\n</i>\n"
    }

    private static func bilibiliDanmakuASS(_ comments: [BilibiliDanmaku]) -> String {
        let header = """
        [Script Info]
        ScriptType: v4.00+
        PlayResX: 1920
        PlayResY: 1080
        WrapStyle: 2
        ScaledBorderAndShadow: yes

        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: Danmaku,PingFang SC,42,&H00FFFFFF,&H00FFFFFF,&H00000000,&H64000000,-1,0,0,0,100,100,0,0,1,2,1,7,20,20,20,1

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        """
        let lines = comments.enumerated().map { index, comment in
            let start = assTime(comment.progress)
            let end = assTime(comment.progress + (comment.mode >= 4 ? 4 : 8))
            let assColor = String(
                format: "&H%02X%02X%02X&",
                comment.color & 0xFF,
                (comment.color >> 8) & 0xFF,
                (comment.color >> 16) & 0xFF
            )
            let lane = index % 10
            let y = 80 + lane * 78
            let text = assEscaped(comment.text)
            let effect: String
            if comment.mode >= 4 && comment.mode <= 5 {
                let alignment = comment.mode == 4 ? 2 : 8
                effect = #"{\an\#(alignment)\pos(960,\#(y))\c\#(assColor)}"#
            } else {
                effect = #"{\move(1920,\#(y),-640,\#(y))\c\#(assColor)}"#
            }
            return "Dialogue: 0,\(start),\(end),Danmaku,,0,0,0,,\(effect)\(text)"
        }
        return header + "\n" + lines.joined(separator: "\n") + "\n"
    }

    private static func assTime(_ seconds: TimeInterval) -> String {
        let safe = max(0, seconds)
        let hours = Int(safe) / 3600
        let minutes = (Int(safe) % 3600) / 60
        let secs = safe - Double(hours * 3600 + minutes * 60)
        return String(format: "%d:%02d:%05.2f", hours, minutes, secs)
    }

    private static func xmlEscaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func assEscaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "{", with: "\\{")
            .replacingOccurrences(of: "}", with: "\\}")
            .replacingOccurrences(of: "\n", with: "\\N")
    }

    private static func firstMatch(in text: String, pattern: String) -> String? {
        guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        let value = String(text[range])
        if pattern.contains("(\\d+)") {
            return value.replacingOccurrences(of: "bangumi/play/ep", with: "")
                .replacingOccurrences(of: "bangumi/play/ss", with: "")
        }
        return value
    }

    private struct ProtoReader {
        struct Field {
            let number: Int
            let wireType: Int
            let varint: UInt64?
            let bytes: Data?
        }

        let data: Data
        private(set) var index = 0

        mutating func nextField() -> Field? {
            guard let key = readVarint() else { return nil }
            let number = Int(key >> 3)
            let wireType = Int(key & 0x7)
            switch wireType {
            case 0:
                guard let value = readVarint() else { return nil }
                return Field(number: number, wireType: wireType, varint: value, bytes: nil)
            case 1:
                guard skip(8) else { return nil }
                return Field(number: number, wireType: wireType, varint: nil, bytes: nil)
            case 2:
                guard let length = readVarint(), length <= UInt64(Int.max),
                      index + Int(length) <= data.count else { return nil }
                let value = data.subdata(in: index..<(index + Int(length)))
                index += Int(length)
                return Field(number: number, wireType: wireType, varint: nil, bytes: value)
            case 5:
                guard skip(4) else { return nil }
                return Field(number: number, wireType: wireType, varint: nil, bytes: nil)
            default:
                return nil
            }
        }

        private mutating func readVarint() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while index < data.count, shift < 64 {
                let byte = data[index]
                index += 1
                value |= UInt64(byte & 0x7F) << shift
                if byte < 0x80 { return value }
                shift += 7
            }
            return nil
        }

        private mutating func skip(_ count: Int) -> Bool {
            guard index + count <= data.count else { return false }
            index += count
            return true
        }
    }

    private struct CapturedProcessOutput {
        let stdout: Data
        let stderr: Data
        let exitCode: Int32
    }

    private static func captureProcessOutput(
        launchPath: String,
        arguments: [String]
    ) async -> CapturedProcessOutput? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: launchPath)
                process.arguments = arguments
                let stdoutPipe = Pipe()
                let stderrURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("tunely-bili-\(UUID().uuidString).log")
                FileManager.default.createFile(atPath: stderrURL.path, contents: nil)
                guard let stderrHandle = try? FileHandle(forWritingTo: stderrURL),
                      let stderrReader = try? FileHandle(forReadingFrom: stderrURL) else {
                    continuation.resume(returning: nil)
                    return
                }
                defer {
                    try? stderrHandle.close()
                    try? stderrReader.close()
                    try? FileManager.default.removeItem(at: stderrURL)
                }
                process.standardOutput = stdoutPipe
                process.standardError = stderrHandle
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: nil)
                    return
                }
                let stdout = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                try? stderrHandle.synchronize()
                try? stderrHandle.close()
                let stderr = stderrReader.readDataToEndOfFile()
                continuation.resume(returning: CapturedProcessOutput(
                    stdout: stdout,
                    stderr: stderr,
                    exitCode: process.terminationStatus
                ))
            }
        }
    }

    /// 整块捕获子进程 stdout（用于 JSON 大输出，避免逐行流式截断多字节字符）
    private static func captureStdout(launchPath: String, arguments: [String]) async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: launchPath)
                proc.arguments = arguments
                let outPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = Pipe()
                do {
                    try proc.run()
                } catch {
                    continuation.resume(returning: nil)
                    return
                }
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                continuation.resume(returning: proc.terminationStatus == 0 ? data : nil)
            }
        }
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
