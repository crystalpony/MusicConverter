import SwiftUI

/// 下载 Tab：URL 输入 + 下载列表 + 进度（复古包豪斯，随窗口自适应）
struct DownloadView: View {
    @EnvironmentObject var settings: AppSettings
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var downloadManager = DirectDownloadManager.shared
    @ObservedObject private var platformService = MusicPlatformService.shared

    @State private var urlInput: String = ""
    private var tasks: [DownloadTask] { downloadManager.tasks }
    private var isDownloading: Bool { downloadManager.isDownloading }
    private var logOutput: String { downloadManager.logOutput }
    private var isBusy: Bool { isDownloading || isProbingBilibili }

    /// 格式选择对话框
    @State private var pendingURL: String?
    @State private var pendingPlatform: String = ""
    @State private var showFormatSheet: Bool = false
    @State private var selectedFormat: DownloadFormat = .audioMP3
    @State private var createInstrumental = false

    /// B 站视频：清晰度、弹幕和登录态选项
    @State private var bilibiliProbe: YtDlpService.BilibiliProbe?
    @State private var showBilibiliOptions = false
    @State private var selectedVideoQuality = VideoQualityOption.highestAvailable
    @State private var writeBilibiliDanmaku = true
    @State private var mergeAllParts = true
    @State private var isProbingBilibili = false
    @State private var showBilibiliLogin = false

    /// 多分P视频：探测结果与拼接确认弹窗
    @State private var partProbe: YtDlpService.PlaylistProbe?
    @State private var showMergeSheet: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // 标题
            HStack(spacing: 10) {
                Rectangle().fill(Bauhaus.red).frame(width: 14, height: 14)
                Text("下载")
                    .font(BauhausFont.title(24))
                    .foregroundStyle(Bauhaus.ink)
                Spacer()
                Button("下载状态") { openWindow(id: "download-status") }
                    .buttonStyle(.plain)
                    .font(BauhausFont.body(12))
                    .foregroundStyle(Bauhaus.blue)
            }

            // URL 输入卡片
            inputBar

            // 主内容区（随窗口自适应）
            if tasks.isEmpty && logOutput.isEmpty {
                emptyState
            } else {
                VStack(spacing: 16) {
                    if !tasks.isEmpty { taskListCard }
                    if !logOutput.isEmpty { logCard }
                    if tasks.isEmpty { Spacer() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Bauhaus.paper)
        .sheet(isPresented: $showFormatSheet) {
            formatSheet
        }
        .sheet(isPresented: $showBilibiliOptions) {
            bilibiliOptionsSheet
        }
        .confirmationDialog("检测到多分集视频", isPresented: $showMergeSheet, titleVisibility: .visible) {
            Button("下载全部并拼接为完整版（推荐）") {
                startMergedDownload()
            }
            Button("仅下载当前分集") {
                beginSingleDownload()
            }
            Button("取消", role: .cancel) {
                pendingURL = nil
                partProbe = nil
            }
        } message: {
            if let probe = partProbe {
                Text("「\(probe.title)」共 \(probe.partCount) 个分集。拼接为完整版会依次下载全部分集，并无损合并成一个 MP4 文件。")
            }
        }
    }

    /// 格式选择弹窗的引导文案
    private var formatDialogMessage: String {
        var lines: [String] = []
        if !pendingPlatform.isEmpty {
            lines.append("来源：\(pendingPlatform)")
        }
        lines.append("要看视频选「视频 MP4」；只要音乐选「仅音频 MP3」。首次生成伴奏会自动下载本机分离组件，约需 1 GB 空间。")
        if pendingPlatform == "Bilibili" {
            lines.append("选择视频格式后，可继续选择清晰度并保存弹幕。")
        }
        return lines.joined(separator: "\n")
    }

    private var formatSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("选择下载格式")
                .font(BauhausFont.title(20))
            Text(formatDialogMessage)
                .font(BauhausFont.body(12))
                .foregroundStyle(Bauhaus.inkSecondary)

            ForEach(DownloadFormat.downloadMenuOrder, id: \.self) { format in
                Button(format.dialogLabel) {
                    chooseFormat(format)
                }
                .frame(maxWidth: .infinity)
            }
            Button("下载并生成伴奏（保留原曲）") {
                chooseFormat(.audioMP3, createInstrumental: true)
            }
            .frame(maxWidth: .infinity)

            Button("取消") {
                pendingURL = nil
                showFormatSheet = false
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .padding(24)
        .frame(width: 480)
    }

    private var bilibiliOptionsSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("B 站视频下载选项")
                .font(BauhausFont.title(20))
            if let probe = bilibiliProbe {
                Text(probe.title)
                    .font(BauhausFont.body(13))
                    .foregroundStyle(Bauhaus.ink)
                    .lineLimit(2)

                Text("清晰度")
                    .font(BauhausFont.heading(13))
                Picker("清晰度", selection: $selectedVideoQuality) {
                    ForEach(probe.qualities) { quality in
                        Text(quality.label).tag(quality)
                    }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()

                if !probe.unavailableQualities.isEmpty {
                    Text("当前账号未取得：\(probe.unavailableQualities.joined(separator: "、"))")
                        .font(BauhausFont.body(11))
                        .foregroundStyle(Bauhaus.red)
                }
                if let hint = probe.accountHint {
                    Text(hint)
                        .font(BauhausFont.body(11))
                        .foregroundStyle(Bauhaus.inkSecondary)
                }
                HStack {
                    if platformService.bilibiliAccount.isLoggedIn {
                        Image(systemName: platformService.bilibiliAccount.isPremium ? "crown.fill" : "person.fill")
                            .foregroundStyle(platformService.bilibiliAccount.isPremium ? Color.orange : Color.secondary)
                        Text("\(platformService.bilibiliAccount.nickname) · \(platformService.bilibiliAccount.membershipLabel)")
                            .font(BauhausFont.body(11))
                    } else {
                        Text("会员画质需要登录 B 站大会员账号")
                            .font(BauhausFont.body(11))
                            .foregroundStyle(Bauhaus.inkSecondary)
                    }
                    Spacer()
                    Button(platformService.bilibiliAccount.isLoggedIn ? "切换账号" : "登录 B 站") {
                        showBilibiliLogin = true
                    }
                    .controlSize(.small)
                }

                Toggle("同时保存 B 站弹幕（XML + ASS）", isOn: $writeBilibiliDanmaku)
                    .font(BauhausFont.body(12))
                Text("ASS 与视频同名，支持弹幕的播放器会自动读取。")
                    .font(BauhausFont.body(10))
                    .foregroundStyle(Bauhaus.inkSecondary)

                if probe.partCount > 1 {
                    Divider()
                    Toggle("下载全部 \(probe.partCount) 个分集并拼接为完整版", isOn: $mergeAllParts)
                        .font(BauhausFont.body(12))
                }
            }

            HStack {
                Button("取消") {
                    showBilibiliOptions = false
                    bilibiliProbe = nil
                    pendingURL = nil
                }
                Spacer()
                Button("开始下载") {
                    confirmBilibiliOptions()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .buttonStyle(.bordered)
        .padding(24)
        .frame(width: 520)
        .sheet(isPresented: $showBilibiliLogin, onDismiss: handleBilibiliLoginDismiss) {
            BilibiliLoginView()
        }
    }

    private func handleBilibiliLoginDismiss() {
        guard platformService.bilibiliAccount.isLoggedIn else { return }
        bilibiliProbe = nil
        showBilibiliOptions = false
        startDownload()
    }

    private func chooseFormat(_ format: DownloadFormat, createInstrumental: Bool = false) {
        selectedFormat = format
        self.createInstrumental = createInstrumental
        showFormatSheet = false
        startDownload()
    }

    // MARK: - 输入栏

    private var inputBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "link")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Bauhaus.inkSecondary)
                TextField("粘贴音视频链接或视频直链（YouTube / Bilibili / .mp4 等）", text: $urlInput)
                    .textFieldStyle(.plain)
                    .font(BauhausFont.body(14))
                    .foregroundStyle(Bauhaus.ink)
                    .onSubmit { promptFormat() }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .background(Bauhaus.surface)
            .bauhausBorder(width: 2)

            Button { promptFormat() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle.fill")
                    Text("下载")
                }
                .font(BauhausFont.heading(15))
                .foregroundStyle(.white)
                .padding(.horizontal, 22)
                .padding(.vertical, 13)
                .background((urlInput.isEmpty || isBusy) ? Bauhaus.inkSecondary : Bauhaus.blue)
                .bauhausBorder(width: 2)
            }
            .buttonStyle(.plain)
            .disabled(urlInput.isEmpty || isBusy)
        }
    }

    // MARK: - 空状态（填满剩余空间）

    private var emptyState: some View {
        VStack(spacing: 18) {
            Spacer()
            ZStack {
                Circle().fill(Bauhaus.yellow)
                    .frame(width: 96, height: 96)
                    .offset(x: -22)
                    .bauhausBorder(width: 3, cornerRadius: 48)
                Rectangle().fill(Bauhaus.blue)
                    .frame(width: 82, height: 82)
                    .offset(x: 24, y: 10)
                    .bauhausBorder(width: 3, cornerRadius: 2)
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 40, weight: .bold))
                    .foregroundStyle(.white)
                    .offset(x: 24, y: 10)
            }
            .padding(.bottom, 6)
            Text("粘贴链接即可开始下载")
                .font(BauhausFont.heading(17))
                .foregroundStyle(Bauhaus.ink)
            Text("支持 YouTube / Bilibili / 网易云 等主流平台")
                .font(BauhausFont.body(12))
                .foregroundStyle(Bauhaus.inkSecondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 任务列表卡片（随窗口拉伸）

    private var taskListCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader(title: "下载任务", trailing: "\(tasks.count)")

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(tasks) { task in
                        taskRow(task)
                        Rectangle()
                            .fill(Bauhaus.ink.opacity(0.12))
                            .frame(height: 1)
                    }
                }
            }
        }
        .background(Bauhaus.surface)
        .bauhausBorder(width: 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func taskRow(_ task: DownloadTask) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(task.title.isEmpty ? task.url : task.title)
                    .font(BauhausFont.body(13))
                    .foregroundStyle(Bauhaus.ink)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if !task.platform.isEmpty { Text(task.platform) }
                    Text(task.format)
                }
                .font(BauhausFont.body(11))
                .foregroundStyle(Bauhaus.inkSecondary)
            }

            Spacer()

            if task.status == .downloading {
                HStack(spacing: 8) {
                    ProgressView(value: task.progress)
                        .progressViewStyle(.linear)
                        .tint(Bauhaus.red)
                        .frame(width: 130)
                    Text("\(Int(task.progress * 100))%")
                        .font(BauhausFont.body(11).monospacedDigit())
                        .foregroundStyle(Bauhaus.inkSecondary)
                        .frame(width: 36, alignment: .trailing)
                }
            } else if task.status == .converting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(task.phaseDescription.isEmpty ? "处理中" : task.phaseDescription)
                        .font(BauhausFont.body(12))
                        .foregroundStyle(Bauhaus.blue)
                }
            } else {
                Text(task.status.rawValue)
                    .font(BauhausFont.body(12))
                    .foregroundStyle(statusColor(task.status))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(statusColor(task.status).opacity(0.14))
                    .bauhausBorder(statusColor(task.status), width: 1.5, cornerRadius: 2)
            }
            if task.isActive {
                Button("取消") { downloadManager.cancel(task.id) }.buttonStyle(.borderless)
            } else if task.status == .failed || task.status == .cancelled {
                Button("重试") { downloadManager.retry(task.id, settings: settings) }
                    .buttonStyle(.borderless).disabled(isBusy)
            }
            if !task.originalOutputPath.isEmpty {
                Button { NSWorkspace.shared.selectFile(task.originalOutputPath, inFileViewerRootedAtPath: "") } label: {
                    Image(systemName: "folder")
                }.buttonStyle(.borderless).help("在 Finder 中显示原曲")
            }
        }
        .help(task.errorMessage ?? task.phaseDescription)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    // MARK: - 日志卡片

    private var logCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader(title: "日志", trailing: nil)

            ScrollView {
                Text(logOutput)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Bauhaus.inkSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(10)
            }
            .frame(maxHeight: 140)
        }
        .background(Bauhaus.surface)
        .bauhausBorder(width: 2)
    }

    /// 黑底反白标题条
    private func sectionHeader(title: String, trailing: String?) -> some View {
        HStack {
            Text(title.uppercased())
                .font(BauhausFont.heading(13))
                .foregroundStyle(Bauhaus.paper)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(BauhausFont.body(12).monospacedDigit())
                    .foregroundStyle(Bauhaus.paper)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Bauhaus.ink)
    }

    // MARK: - 逻辑

    /// 弹出格式选择（不再直接下载）
    private func promptFormat() {
        guard !isBusy else { return }
        let rawInput = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawInput.isEmpty else { return }
        // BT / 磁力链接暂不支持
        if PlatformDetector.isTorrentLink(rawInput) {
            downloadManager.appendLog("[提示] 暂不支持 BT / 磁力链接（magnet:、.torrent）。请粘贴平台链接或视频直链（如 https://…/video.mp4）。")
            return
        }
        guard let cleanedURL = PlatformDetector.extractURL(from: rawInput) else {
            downloadManager.appendLog("[错误] 未检测到有效 URL：\(rawInput)")
            return
        }
        // 前置拦截不支持的平台
        if let unsupported = PlatformDetector.unsupportedPlatform(url: cleanedURL) {
            downloadManager.appendLog("[错误] 不支持 \(unsupported)：该平台有 DRM 保护，yt-dlp 无法下载")
            return
        }
        // 条件支持平台检测（需要 Cookie）
        let hasCookie = settings.effectiveCookieFilePath != nil
        if let conditional = PlatformDetector.conditionalPlatform(url: cleanedURL, hasCookie: hasCookie) {
            downloadManager.appendLog("[提示] \(conditional) 需要先登录账号（在「歌单」Tab 扫码登录）或配置 Cookie 文件后才能下载")
            return
        }
        pendingURL = cleanedURL
        pendingPlatform = PlatformDetector.detect(url: cleanedURL)
        showFormatSheet = true
    }

    /// 用户选定格式后：B 站视频读取清晰度、登录态和分集信息
    private func startDownload() {
        guard let cleanedURL = pendingURL else { return }

        // 音频下载保持原有单集行为
        guard selectedFormat.isVideo, pendingPlatform == "Bilibili" else {
            beginSingleDownload()
            return
        }

        isProbingBilibili = true
        downloadManager.appendLog("[检测] 正在读取 B 站清晰度、登录态和分集信息…")
        Task {
            let probe = await downloadManager.probeBilibiliVideo(
                url: cleanedURL,
                cookieFile: settings.effectiveCookieFilePath,
                cookiesFromBrowser: settings.effectiveCookieBrowser,
                proxy: settings.useProxy ? settings.proxyAddress : nil
            )
            isProbingBilibili = false
            if let probe {
                bilibiliProbe = probe
                selectedVideoQuality = .highestAvailable
                writeBilibiliDanmaku = true
                mergeAllParts = probe.partCount > 1
                showBilibiliOptions = true
                let available = probe.qualities.filter(\.isAvailable).map(\.label).joined(separator: "、")
                downloadManager.appendLog("[检测] 可用画质：\(available)")
                if let hint = probe.accountHint {
                    downloadManager.appendLog("[提示] \(hint)")
                }
            } else {
                downloadManager.appendLog("[提示] 清晰度探测失败，继续检测分集并按最高可用画质下载")
                let legacyProbe = await downloadManager.probeParts(
                    url: cleanedURL,
                    cookieFile: settings.effectiveCookieFilePath,
                    cookiesFromBrowser: settings.effectiveCookieBrowser,
                    proxy: settings.useProxy ? settings.proxyAddress : nil
                )
                if let legacyProbe {
                    downloadManager.appendLog("[检测] 「\(legacyProbe.title)」共 \(legacyProbe.partCount) 个分集")
                    partProbe = legacyProbe
                    showMergeSheet = true
                } else {
                    beginSingleDownload()
                }
            }
        }
    }

    private func confirmBilibiliOptions() {
        guard let probe = bilibiliProbe, let cleanedURL = pendingURL, canStartDownload() else { return }
        let merge = mergeAllParts && probe.partCount > 1
        downloadManager.start(
            url: cleanedURL,
            platform: pendingPlatform,
            format: selectedFormat,
            mergedTitle: merge ? probe.title : nil,
            partCount: merge ? probe.partCount : 0,
            maxVideoHeight: selectedVideoQuality.height,
            writeBilibiliDanmaku: writeBilibiliDanmaku,
            settings: settings
        )
        finishPendingInput()
    }

    private func canStartDownload() -> Bool {
        if !settings.isPro && settings.isDownloadLimitReached {
            downloadManager.appendLog("[限制] 免费试下载 \(AppSettings.freeDownloadLimit) 首已用完，请升级 Pro 解锁无限下载")
            pendingURL = nil
            partProbe = nil
            bilibiliProbe = nil
            showBilibiliOptions = false
            NotificationCenter.default.post(name: .showProPurchase, object: nil)
            return false
        }
        return true
    }

    private func finishPendingInput() {
        urlInput = ""
        pendingURL = nil
        partProbe = nil
        bilibiliProbe = nil
        showBilibiliOptions = false
        createInstrumental = false
    }

    /// 下载全部分集并拼接为完整版
    private func startMergedDownload() {
        guard let cleanedURL = pendingURL, let probe = partProbe else { return }

        guard canStartDownload() else { return }

        downloadManager.start(
            url: cleanedURL,
            platform: pendingPlatform,
            format: selectedFormat,
            mergedTitle: probe.title,
            partCount: probe.partCount,
            writeBilibiliDanmaku: writeBilibiliDanmaku,
            settings: settings
        )
        finishPendingInput()
    }

    /// 单集下载（原有流程）
    private func beginSingleDownload() {
        guard let cleanedURL = pendingURL else { return }

        guard canStartDownload() else { return }

        let fmt = selectedFormat

        downloadManager.start(
            url: cleanedURL,
            platform: pendingPlatform,
            format: fmt,
            createInstrumental: createInstrumental,
            maxVideoHeight: selectedVideoQuality.height,
            writeBilibiliDanmaku: writeBilibiliDanmaku,
            settings: settings
        )
        finishPendingInput()
    }

    private func statusColor(_ status: DownloadTask.TaskStatus) -> Color {
        switch status {
        case .pending: return Bauhaus.inkSecondary
        case .downloading, .converting: return Bauhaus.blue
        case .completed: return Bauhaus.blue
        case .failed: return Bauhaus.red
        case .skipped: return Bauhaus.yellow
        case .cancelled: return Bauhaus.inkSecondary
        }
    }
}
