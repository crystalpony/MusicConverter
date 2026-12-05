import AVKit
import Combine
import Foundation
import SwiftUI

/// 解析后的弹幕。单条数据不使用 SwiftUI View，避免高密度弹幕带来视图树开销。
struct DanmakuComment: Identifiable, Sendable {
    let id: Int
    let progress: Double
    let mode: Int
    let fontSize: Double
    let color: UInt32
    let text: String
}

/// 视频播放服务：使用稳定的原生 AVPlayerView，并从同名 XML 加载弹幕。
@MainActor
final class VideoPlayerService: ObservableObject {
    static let shared = VideoPlayerService()

    @Published var player = AVPlayer()
    @Published var currentRecordID: UUID?
    @Published var isPlaying: Bool = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var playbackAnchorDate = Date()
    @Published var danmakuComments: [DanmakuComment] = []
    @Published var showsDanmaku: Bool = true
    @Published var hasDanmaku: Bool = false
    @Published private(set) var danmakuFPS: Int = 60
    @Published private(set) var danmakuOpacity: Double = 0.9
    @Published private(set) var danmakuArea: Double = 0.75
    @Published var errorMessage: String?

    private var timeObserver: Any?
    private var playerCancellables: Set<AnyCancellable> = []
    private var itemCancellables: Set<AnyCancellable> = []
    private var notificationObservers: [NSObjectProtocol] = []

    private init() {
        player.automaticallyWaitsToMinimizeStalling = false
        observePlayerState()
    }

    var currentRecord: MusicRecord? {
        guard let id = currentRecordID else { return nil }
        return MusicLibraryStore.shared.records.first { $0.id == id }
    }

    func play(_ record: MusicRecord, danmakuFPS: Int = 60) {
        self.danmakuFPS = min(120, max(30, danmakuFPS))
        syncDanmakuDisplayPreferences()
        let url = URL(fileURLWithPath: record.filePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            errorMessage = "视频文件不存在：\(record.filePath)"
            return
        }

        AudioPlayerService.shared.pause()
        removeTimeObserver()
        removeItemObservers()
        player.pause()

        let asset = AVURLAsset(
            url: url,
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: false]
        )
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        currentRecordID = record.id
        currentTime = 0
        playbackAnchorDate = Date()
        duration = 0
        errorMessage = nil
        danmakuComments = []
        hasDanmaku = false

        addTimeObserver()
        observeItem(item)
        loadDanmaku(for: url, recordID: record.id)

        player.play()
        isPlaying = true
    }

    func togglePlayPause() {
        guard currentRecordID != nil else { return }
        if player.timeControlStatus == .playing {
            player.pause()
        } else {
            if player.currentItem?.status == .failed {
                errorMessage = player.currentItem?.error?.localizedDescription ?? "视频无法播放"
                return
            }
            player.play()
        }
    }

    func pause() {
        player.pause()
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        removeTimeObserver()
        removeItemObservers()
        isPlaying = false
        currentRecordID = nil
        currentTime = 0
        duration = 0
        danmakuComments = []
        hasDanmaku = false
        errorMessage = nil
        VideoPlayerWindowManager.shared.close()
    }

    func seek(to time: TimeInterval) {
        let clamped = max(0, min(time, duration))
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600))
        currentTime = clamped
        playbackAnchorDate = Date()
    }

    func updateDanmakuFPS(_ fps: Int) {
        danmakuFPS = min(120, max(30, fps))
    }

    func updateDanmakuStyle(opacity: Double, area: Double) {
        danmakuOpacity = min(1, max(0.15, opacity))
        danmakuArea = min(1, max(0.25, area))
    }

    func toggleDanmaku() {
        guard hasDanmaku else { return }
        showsDanmaku.toggle()
        resetTimeObserverForPowerMode()
    }

    // MARK: - 状态观察

    private func observePlayerState() {
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                self.isPlaying = status == .playing
                if status == .paused {
                    self.removeTimeObserver()
                } else if status == .playing && self.timeObserver == nil {
                    self.addTimeObserver()
                }
            }
            .store(in: &playerCancellables)
    }

    private func observeItem(_ item: AVPlayerItem) {
        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                if status == .failed {
                    self.errorMessage = item.error?.localizedDescription ?? "视频无法播放"
                    self.isPlaying = false
                } else if status == .readyToPlay, !self.duration.isFinite || self.duration <= 0 {
                    Task { @MainActor in
                        if let value = try? await item.asset.load(.duration).seconds,
                           value.isFinite {
                            self.duration = value
                        }
                    }
                }
            }
            .store(in: &itemCancellables)

        let center = NotificationCenter.default
        notificationObservers.append(center.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.isPlaying = false }
        })
        notificationObservers.append(center.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] notification in
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            Task { @MainActor in
                self?.errorMessage = error?.localizedDescription ?? "视频播放中断"
                self?.isPlaying = false
            }
        })
    }

    private func removeItemObservers() {
        itemCancellables.removeAll()
        let center = NotificationCenter.default
        notificationObservers.forEach(center.removeObserver)
        notificationObservers.removeAll()
    }

    private func addTimeObserver() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self else { return }
            Task { @MainActor in
                let seconds = time.seconds
                if seconds.isFinite {
                    self.currentTime = max(0, seconds)
                    self.playbackAnchorDate = Date()
                }
                let preferredFPS = Self.preferredDanmakuFPS()
                if self.danmakuFPS != preferredFPS {
                    self.danmakuFPS = preferredFPS
                }
                self.syncDanmakuDisplayPreferences()
                if let duration = self.player.currentItem?.duration.seconds,
                   duration.isFinite,
                   duration > 0 {
                    self.duration = duration
                }
            }
        }
    }

    private func removeTimeObserver() {
        if let observer = timeObserver {
            player.removeTimeObserver(observer)
            timeObserver = nil
        }
    }

    private func resetTimeObserverForPowerMode() {
        guard timeObserver != nil else { return }
        removeTimeObserver()
        addTimeObserver()
    }

    private static func preferredDanmakuFPS() -> Int {
        let defaults = UserDefaults.standard
        let followsLowPower = defaults.object(forKey: "danmakuFollowsLowPower") as? Bool ?? true
        if followsLowPower {
            return ProcessInfo.processInfo.isLowPowerModeEnabled ? 30 : 60
        }
        let configured = defaults.object(forKey: "danmakuFPS") as? Int ?? 60
        return min(120, max(30, configured))
    }

    private func syncDanmakuDisplayPreferences() {
        let defaults = UserDefaults.standard
        let opacity = defaults.object(forKey: "danmakuOpacity") as? Double ?? 0.9
        let area = defaults.object(forKey: "danmakuArea") as? Double ?? 0.75
        let safeOpacity = min(1, max(0.15, opacity))
        let safeArea = min(1, max(0.25, area))
        if danmakuOpacity != safeOpacity { danmakuOpacity = safeOpacity }
        if danmakuArea != safeArea { danmakuArea = safeArea }
    }

    // MARK: - 弹幕

    private func loadDanmaku(for videoURL: URL, recordID: UUID) {
        let base = videoURL.deletingPathExtension()
        let candidates = [
            base.appendingPathExtension("xml"),
            videoURL.deletingPathExtension().appendingPathExtension("danmaku.xml"),
        ]
        guard let xmlURL = candidates.first(where: {
            FileManager.default.fileExists(atPath: $0.path)
        }) else { return }

        Task {
            let comments: [DanmakuComment] = await Task.detached(priority: .utility) {
                guard let data = try? Data(contentsOf: xmlURL) else { return [] }
                let parser = DanmakuXMLParser()
                return parser.parse(data)
            }.value
            guard currentRecordID == recordID else { return }
            danmakuComments = comments
            hasDanmaku = !comments.isEmpty
            if showsDanmaku && comments.isEmpty {
                showsDanmaku = false
            }
            resetTimeObserverForPowerMode()
        }
    }
}

/// B 站标准 XML 弹幕解析器，兼容 Tunely 与 yt-dlp 生成的 `.xml`。
private final class DanmakuXMLParser: NSObject, XMLParserDelegate {
    private var comments: [DanmakuComment] = []
    private var currentAttributes: [String: String]?
    private var currentText = ""

    func parse(_ data: Data) -> [DanmakuComment] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return comments
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard elementName == "d" else { return }
        currentAttributes = attributeDict
        currentText = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentAttributes != nil {
            currentText += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        guard elementName == "d",
              let attributes = currentAttributes,
              let raw = attributes["p"] else { return }
        let values = raw.split(separator: ",")
        guard values.count >= 4,
              let progress = Double(values[0]),
              let mode = Int(values[1]),
              let fontSize = Double(values[2]),
              let color = UInt32(values[3]) else {
            currentAttributes = nil
            currentText = ""
            return
        }
        comments.append(DanmakuComment(
            id: comments.count,
            progress: progress,
            mode: mode,
            fontSize: fontSize,
            color: color,
            text: currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        ))
        currentAttributes = nil
        currentText = ""
    }
}
