import SwiftUI
import AVKit
import AppKit

/// 影音库视图 - 展示已下载的视频并用复古电视框小窗播放
struct VideoLibraryView: View {
    @ObservedObject var library = MusicLibraryStore.shared
    @ObservedObject var videoPlayer = VideoPlayerService.shared
    @EnvironmentObject var settings: AppSettings

    @State private var searchText: String = ""
    @State private var pendingDelete: MusicRecord?

    private var videoRecords: [MusicRecord] {
        var records = library.records.filter { $0.isVideo }
        if !searchText.isEmpty {
            let q = searchText.lowercased()
            records = records.filter {
                $0.fileName.lowercased().contains(q) ||
                $0.displayTitle.lowercased().contains(q)
            }
        }
        return records.sorted { $0.convertedAt > $1.convertedAt }
    }

    private let columns = [GridItem(.adaptive(minimum: 180, maximum: 240), spacing: 16)]

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Rectangle().fill(Bauhaus.ink).frame(height: 2)

            if videoRecords.isEmpty {
                emptyState
            } else {
                gridView
            }

            // 复古电视框小窗
            if videoPlayer.currentRecordID != nil {
                Rectangle().fill(Bauhaus.ink).frame(height: 2)
                RetroTVFrameView()
                    .padding(16)
            }
        }
        .background(Bauhaus.paper)
        .task {
            // 进入影音库时自动补回输出目录里尚未入库的视频（只增不删）
            await library.importNewFiles(from: settings.resolvedOutputDirectory)
        }
        .onChange(of: settings.effectiveDanmakuFPS) { fps in
            videoPlayer.updateDanmakuFPS(fps)
        }
        .confirmationDialog(
            "删除「\(pendingDelete?.displayTitle ?? "")」？",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("彻底删除（含磁盘文件）", role: .destructive) {
                if let record = pendingDelete {
                    if videoPlayer.currentRecordID == record.id { videoPlayer.stop() }
                    library.deleteRecordAndFile(record)
                }
                pendingDelete = nil
            }
            Button("仅从库中移除") {
                if let record = pendingDelete {
                    if videoPlayer.currentRecordID == record.id { videoPlayer.stop() }
                    library.removeRecord(record)
                }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("“彻底删除”会从硬盘删除视频文件，不可恢复；“仅从库中移除”保留文件。")
        }
    }

    // MARK: - 工具栏

    private var toolbar: some View {
        HStack(spacing: 12) {
            Text("影音库")
                .font(BauhausFont.heading(18))
                .foregroundStyle(Bauhaus.ink)

            Circle().fill(Bauhaus.red).frame(width: 10, height: 10)

            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Bauhaus.inkSecondary)
                TextField("搜索视频...", text: $searchText)
                    .textFieldStyle(.plain)
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Bauhaus.inkSecondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 3).fill(Bauhaus.surface))
            .bauhausBorder(width: 1.5)
            .frame(maxWidth: 260)

            Spacer()

            Button {
                let path = settings.resolvedOutputDirectory
                NSWorkspace.shared.open(URL(fileURLWithPath: path))
            } label: {
                Image(systemName: "folder")
                    .foregroundStyle(Bauhaus.ink)
            }
            .buttonStyle(.plain)
            .help("打开输出目录")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - 空状态

    private var emptyState: some View {
        VStack(spacing: 20) {
            Spacer()
            // 包豪斯几何插画：电视轮廓
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Bauhaus.yellow)
                    .frame(width: 120, height: 90)
                    .bauhausBorder(width: 3, cornerRadius: 8)
                    .bauhausHardShadow()
                Circle().fill(Bauhaus.blue).frame(width: 34, height: 34)
                    .bauhausBorder(width: 3, cornerRadius: 17)
                BauhausTriangle().fill(Bauhaus.red).frame(width: 18, height: 16)
            }
            Text("还没有下载视频")
                .font(BauhausFont.heading(16))
                .foregroundStyle(Bauhaus.ink)
            Text("在「下载」页粘贴视频链接，选择「视频」格式即可入库")
                .font(BauhausFont.body(12))
                .foregroundStyle(Bauhaus.inkSecondary)
            Button {
                NotificationCenter.default.post(name: .showDownload, object: nil)
            } label: {
                Text("去下载视频")
                    .font(BauhausFont.heading(13))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(Bauhaus.red)
                    .bauhausBorder(width: 2)
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 网格

    private var gridView: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(Array(videoRecords.enumerated()), id: \.element.id) { index, record in
                    videoCard(record, accentIndex: index)
                }
            }
            .padding(16)
        }
    }

    private func videoCard(_ record: MusicRecord, accentIndex: Int) -> some View {
        let isCurrent = videoPlayer.currentRecordID == record.id
        let accent = Bauhaus.accent(accentIndex)

        return VStack(alignment: .leading, spacing: 0) {
            // 缩略图（封面抽帧 / 几何占位）+ 播放键
            ZStack {
                CoverImageView(path: record.coverPath, fallbackIcon: "film", accent: accent)
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(Bauhaus.ink)
                    .background(Circle().fill(.white).padding(4))
            }
            .frame(height: 110)
            .clipped()
            .overlay(alignment: .topTrailing) {
                Button {
                    pendingDelete = record
                } label: {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(6)
                        .background(Bauhaus.red)
                        .bauhausBorder(width: 1.5, cornerRadius: 2)
                }
                .buttonStyle(.plain)
                .padding(6)
                .help("删除视频")
            }

            Rectangle().fill(Bauhaus.ink).frame(height: 2)

            VStack(alignment: .leading, spacing: 4) {
                Text(record.displayTitle)
                    .font(BauhausFont.body(13))
                    .fontWeight(.semibold)
                    .foregroundStyle(Bauhaus.ink)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(record.convertedAt, style: .date)
                    .font(BauhausFont.body(10))
                    .foregroundStyle(Bauhaus.inkSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(Bauhaus.surface)
        }
        .bauhausBorder(width: isCurrent ? 3 : 2)
        .bauhausHardShadow(x: isCurrent ? 5 : 3, y: isCurrent ? 5 : 3)
        .contentShape(Rectangle())
        .onTapGesture {
            videoPlayer.play(record, danmakuFPS: settings.effectiveDanmakuFPS)
        }
    }
}

// MARK: - 复古 CRT 电视框播放器

/// 复古包豪斯电视框：外壳 + 旋钮 + 视频区 + 品牌条
struct RetroTVFrameView: View {
    @ObservedObject var videoPlayer = VideoPlayerService.shared
    @State private var showDanmakuSettings = false

    var body: some View {
        HStack(spacing: 0) {
            // 视频屏幕区
            VStack(spacing: 0) {
                PlayerCanvasView(videoPlayer: videoPlayer)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .frame(maxWidth: 420)
                .padding(10)
                .background(Bauhaus.ink)           // 黑色屏框
                .padding(8)
                .background(Bauhaus.yellow)         // 电视外壳
                .bauhausBorder(width: 3)

                // 品牌条
                HStack(spacing: 8) {
                    Text("BAUHAUS TV")
                        .font(BauhausFont.heading(12))
                        .foregroundStyle(.white)
                    Spacer()
                    Text(videoPlayer.currentRecord?.displayTitle ?? "")
                        .font(BauhausFont.body(11))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(maxWidth: 420)
                .background(Bauhaus.red)
                .bauhausBorder(width: 3)
            }

            // 右侧旋钮控制面板
            VStack(spacing: 16) {
                knob(color: Bauhaus.blue)
                knob(color: Bauhaus.red)

                Button {
                    videoPlayer.togglePlayPause()
                } label: {
                    Image(systemName: videoPlayer.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .foregroundStyle(Bauhaus.ink)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Bauhaus.yellow))
                        .bauhausBorder(width: 2, cornerRadius: 20)
                }
                .buttonStyle(.plain)

                Button {
                    videoPlayer.toggleDanmaku()
                } label: {
                    Image(systemName: videoPlayer.showsDanmaku ? "text.bubble.fill" : "text.bubble")
                        .font(.body)
                        .foregroundStyle(Bauhaus.ink)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Bauhaus.surface))
                        .bauhausBorder(width: 2, cornerRadius: 16)
                }
                .buttonStyle(.plain)
                .disabled(!videoPlayer.hasDanmaku)
                .help(videoPlayer.hasDanmaku ? "显示或隐藏弹幕" : "未找到同名 XML 弹幕文件")

                Button {
                    showDanmakuSettings.toggle()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.body)
                        .foregroundStyle(Bauhaus.ink)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Bauhaus.surface))
                        .bauhausBorder(width: 2, cornerRadius: 16)
                }
                .buttonStyle(.plain)
                .help("弹幕设置")
                .popover(isPresented: $showDanmakuSettings, arrowEdge: .trailing) {
                    DanmakuSettingsPanel()
                }

                HStack(spacing: 8) {
                    controlButton(
                        icon: "arrow.up.left.and.arrow.down.right",
                        help: "全屏播放"
                    ) {
                        VideoPlayerWindowManager.shared.toggleFullScreen()
                    }
                    controlButton(
                        icon: "rectangle.on.rectangle",
                        help: "在独立窗口播放"
                    ) {
                        VideoPlayerWindowManager.shared.show()
                    }
                }

                Button {
                    videoPlayer.stop()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.body)
                        .foregroundStyle(Bauhaus.ink)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Bauhaus.surface))
                        .bauhausBorder(width: 2, cornerRadius: 16)
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 16)
        }
        .padding(14)
        .background(Bauhaus.surface)
        .bauhausBorder(width: 3)
        .bauhausHardShadow(x: 5, y: 5)
    }

    private func knob(color: Color) -> some View {
        Circle()
            .fill(color)
            .frame(width: 26, height: 26)
            .overlay(
                Rectangle()
                    .fill(Bauhaus.ink)
                    .frame(width: 2, height: 12)
                    .offset(y: -3)
            )
            .bauhausBorder(width: 2, cornerRadius: 13)
    }

    private func controlButton(
        icon: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(Bauhaus.ink)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Bauhaus.surface))
                .bauhausBorder(width: 2, cornerRadius: 14)
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// 播放器内弹幕设置，和设置页共享持久化配置。
struct DanmakuSettingsPanel: View {
    @ObservedObject private var player = VideoPlayerService.shared
    @Environment(\.dismiss) private var dismiss
    @AppStorage("danmakuFollowsLowPower") private var followsLowPower = true
    @AppStorage("danmakuFPS") private var configuredFPS = 60
    @AppStorage("danmakuOpacity") private var opacity = 0.9
    @AppStorage("danmakuArea") private var area = 0.75

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("弹幕设置")
                .font(.headline)

            Toggle("跟随系统省电模式", isOn: $followsLowPower)
            if followsLowPower {
                Text("正常 60 FPS，省电模式 30 FPS")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Picker("弹幕帧率", selection: $configuredFPS) {
                ForEach(AppSettings.danmakuFrameRateOptions, id: \.self) { fps in
                    Text("\(fps) FPS").tag(fps)
                }
            }
            .disabled(followsLowPower)

            HStack {
                Text("不透明度")
                Slider(value: $opacity, in: 0.15...1, step: 0.05)
                Text("\(Int(opacity * 100))%")
                    .monospacedDigit()
                    .frame(width: 40, alignment: .trailing)
            }

            HStack {
                Text("覆盖范围")
                Slider(value: $area, in: 0.25...1, step: 0.05)
                Text("\(Int(area * 100))%")
                    .monospacedDigit()
                    .frame(width: 40, alignment: .trailing)
            }

            HStack {
                Button("恢复默认") {
                    followsLowPower = true
                    configuredFPS = 60
                    opacity = 0.9
                    area = 0.75
                    applyToPlayer()
                }
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 330)
        .onAppear { applyToPlayer() }
        .onChange(of: followsLowPower) { _ in applyToPlayer() }
        .onChange(of: configuredFPS) { _ in applyToPlayer() }
        .onChange(of: opacity) { _ in applyToPlayer() }
        .onChange(of: area) { _ in applyToPlayer() }
    }

    private func applyToPlayer() {
        let fps: Int
        if followsLowPower {
            fps = ProcessInfo.processInfo.isLowPowerModeEnabled ? 30 : 60
        } else {
            fps = min(120, max(30, configuredFPS))
        }
        player.updateDanmakuFPS(fps)
        player.updateDanmakuStyle(
            opacity: min(1, max(0.15, opacity)),
            area: min(1, max(0.25, area))
        )
    }
}

/// 播放器画面：原生 AVPlayerView + 可选 Canvas 弹幕层。
struct PlayerCanvasView: View {
    @ObservedObject var videoPlayer: VideoPlayerService

    var body: some View {
        ZStack {
            Color.black
            StableAVPlayerView(player: videoPlayer.player)
            if videoPlayer.showsDanmaku && videoPlayer.hasDanmaku {
                DanmakuOverlay(
                    comments: videoPlayer.danmakuComments,
                    currentTime: videoPlayer.currentTime,
                    anchorDate: videoPlayer.playbackAnchorDate,
                    isPlaying: videoPlayer.isPlaying,
                    fps: videoPlayer.danmakuFPS,
                    opacity: videoPlayer.danmakuOpacity,
                    area: videoPlayer.danmakuArea
                )
                .allowsHitTesting(false)
            }
            if let error = videoPlayer.errorMessage {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Bauhaus.yellow)
                    Text(error)
                        .font(BauhausFont.body(12))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            }
        }
    }
}

/// 独立播放器窗口。共享同一 AVPlayer，不复制解码器或视频数据。
@MainActor
final class VideoPlayerWindowManager: NSObject, NSWindowDelegate {
    static let shared = VideoPlayerWindowManager()

    private var window: NSWindow?

    private override init() {
        super.init()
    }

    func show() {
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Tunely 播放器"
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.delegate = self
        window.contentView = NSHostingView(rootView: DetachedVideoPlayerView())
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func toggleFullScreen() {
        guard VideoPlayerService.shared.currentRecordID != nil else { return }
        let target = window ?? mainWindow
        guard let target else { return }
        target.collectionBehavior.insert(.fullScreenPrimary)
        target.toggleFullScreen(nil)
    }

    func close() {
        window?.close()
        window = nil
    }

    nonisolated func windowWillClose(_ notification: Notification) {
        Task { @MainActor in
            self.window = nil
        }
    }

    private var mainWindow: NSWindow? {
        if let key = NSApp.keyWindow, key !== window { return key }
        return NSApp.windows.first {
            $0 !== window && $0.isVisible && !($0 is NSPanel)
        }
    }
}

/// 独立窗口内容：尽量保持轻量，只保留播放和弹幕控制。
struct DetachedVideoPlayerView: View {
    @ObservedObject private var videoPlayer = VideoPlayerService.shared
    @State private var showDanmakuSettings = false

    var body: some View {
        VStack(spacing: 0) {
            PlayerCanvasView(videoPlayer: videoPlayer)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 18) {
                Button {
                    videoPlayer.togglePlayPause()
                } label: {
                    Image(systemName: videoPlayer.isPlaying ? "pause.fill" : "play.fill")
                }
                .help(videoPlayer.isPlaying ? "暂停" : "播放")

                Button {
                    videoPlayer.toggleDanmaku()
                } label: {
                    Image(systemName: videoPlayer.showsDanmaku ? "text.bubble.fill" : "text.bubble")
                }
                .disabled(!videoPlayer.hasDanmaku)
                .help(videoPlayer.hasDanmaku ? "显示或隐藏弹幕" : "未找到同名 XML 弹幕文件")

                Button {
                    showDanmakuSettings.toggle()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .help("弹幕设置")
                .popover(isPresented: $showDanmakuSettings) {
                    DanmakuSettingsPanel()
                }

                Spacer()

                Text(videoPlayer.currentRecord?.displayTitle ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Button {
                    VideoPlayerWindowManager.shared.toggleFullScreen()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .help("全屏播放")

                Button("关闭窗口") {
                    VideoPlayerWindowManager.shared.close()
                }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 640, minHeight: 400)
        .background(Color.black)
    }
}

/// 原生 AVPlayerView 包装。替代会触发 SwiftUI/AVKit 元数据崩溃的 `VideoPlayer`。
struct StableAVPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}

/// Canvas 弹幕层：按播放时间计算位置，不创建大量 SwiftUI 文本视图。
struct DanmakuOverlay: View {
    let comments: [DanmakuComment]
    let currentTime: TimeInterval
    let anchorDate: Date
    let isPlaying: Bool
    let fps: Int
    let opacity: Double
    let area: Double

    var body: some View {
        TimelineView(
            .animation(
                minimumInterval: 1 / Double(min(120, max(30, fps))),
                paused: !isPlaying
            )
        ) { timeline in
            let playhead = currentTime
                + (isPlaying ? max(0, timeline.date.timeIntervalSince(anchorDate)) : 0)
            Canvas(opaque: false, rendersAsynchronously: true) { context, size in
                context.addFilter(.shadow(color: .black.opacity(0.9), radius: 1.2, x: 1, y: 1))
                let coverageHeight = max(60, size.height * CGFloat(min(1, max(0.25, area))))
                let laneCount = max(2, Int(10 * min(1, max(0.25, area))))
                let laneGap = coverageHeight / CGFloat(laneCount)
                let active = comments.lazy.filter { comment in
                    let lifetime = comment.mode >= 4 ? 4.0 : 8.0
                    return playhead >= comment.progress && playhead <= comment.progress + lifetime
                }.prefix(160)

                for comment in active {
                    let baseSize = min(28, max(16, comment.fontSize * 0.72))
                    let color = danmakuColor(comment.color).opacity(min(1, max(0.15, opacity)))
                    let message = Text(comment.text)
                        .font(.system(size: baseSize, weight: .semibold))
                        .foregroundColor(color)
                    let lane = abs(comment.id) % laneCount
                    let y = 16 + CGFloat(lane) * laneGap

                    if comment.mode == 4 || comment.mode == 5 {
                        let topY: CGFloat = comment.mode == 5 ? y : max(y, coverageHeight - y)
                        context.draw(message, at: CGPoint(x: size.width / 2, y: topY), anchor: .center)
                    } else {
                        let elapsed = playhead - comment.progress
                        let progress = max(0, min(1, elapsed / 8.0))
                        let estimatedWidth = min(560, max(90, CGFloat(comment.text.count) * baseSize * 0.92))
                        let x = size.width - CGFloat(progress) * (size.width + estimatedWidth)
                        context.draw(message, at: CGPoint(x: x, y: y), anchor: .leading)
                    }
                }
            }
        }
    }

    private func danmakuColor(_ value: UInt32) -> Color {
        Color(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255,
            opacity: 1
        )
    }
}
