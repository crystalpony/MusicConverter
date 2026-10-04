import Foundation

/// 本地导出格式；无损格式不使用有损编码的码率设置。
enum AudioOutputFormat: String, CaseIterable, Identifiable {
    case mp3 = "MP3"
    case m4a = "M4A"
    case wav = "WAV"
    case flac = "FLAC"

    var id: String { rawValue }
    var fileExtension: String { rawValue.lowercased() }
    var supportsBitrate: Bool { self == .mp3 || self == .m4a }
    var codec: String {
        switch self {
        case .mp3: return "libmp3lame"
        case .m4a: return "aac"
        case .wav: return "pcm_s16le"
        case .flac: return "flac"
        }
    }
}

/// 统一转换任务模型（音频格式转换 + 网易云 NCM 解密）
struct ConvertTask: Identifiable {
    let id = UUID()
    var inputPath: String
    var title: String = ""
    var kind: TaskKind = .convert
    var status: TaskStatus = .pending
    var progress: Double = 0.0
    var outputPath: String = ""
    var format: String = ""        // 输出格式（转换固定 MP3 / 解密后的原始格式）
    var fileSize: String = ""
    var bitrate: String = "320k"
    var errorMessage: String?
    var phaseDescription: String = ""

    var isActive: Bool {
        [.pending, .preparing, .converting, .decrypting, .separating].contains(status)
    }

    /// 任务类型
    enum TaskKind: String {
        case convert = "转换"
        case decrypt = "解密"
        case instrumental = "伴奏"
    }

    enum TaskStatus: String {
        case pending = "等待中"
        case preparing = "准备组件"
        case converting = "转换中"
        case decrypting = "解密中"
        case separating = "分离中"
        case completed = "已完成"
        case failed = "失败"
        case cancelled = "已取消"
    }
}
