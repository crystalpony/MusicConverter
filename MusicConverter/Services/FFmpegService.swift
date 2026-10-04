import Foundation
import AVFoundation

/// 每个转换尝试独立拥有执行器，临时输出成功后才移入用户目录。
@MainActor
class FFmpegService: ObservableObject {
    private let runner = ProcessRunner()
    private let toolManager = ToolManager.shared

    func cancel() { runner.terminate() }

    func convert(
        inputPath: String,
        outputDir: String,
        bitrate: String = "320k",
        format: AudioOutputFormat = .mp3,
        onProgress: @escaping (Double) -> Void = { _ in },
        onOutput: @escaping (String) -> Void = { _ in }
    ) async throws -> String {
        try runner.checkCancellation()
        try FileUtil.ensureDirectory(outputDir)
        guard FileUtil.ext(of: inputPath).lowercased() != "ncm" else {
            throw ServiceError.invalidInput("NCM 文件需要先解密")
        }
        let fm = FileManager.default
        let work = URL(fileURLWithPath: outputDir)
            .appendingPathComponent(".tunely-convert-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let temporary = work.appendingPathComponent("output.\(format.fileExtension)").path
        let asset = AVURLAsset(url: URL(fileURLWithPath: inputPath))
        let duration = (try? await asset.load(.duration).seconds) ?? 0
        try runner.checkCancellation()
        var args = ["-nostdin", "-n", "-i", inputPath, "-vn", "-map_metadata", "0",
                    "-c:a", format.codec]
        if format.supportsBitrate { args += ["-b:a", bitrate] }
        args += ["-progress", "pipe:1", "-nostats", temporary]
        let stream = runner.run(launchPath: toolManager.toolPath("ffmpeg"), arguments: args)
        for await line in stream {
            if line.hasPrefix("out_time_us="), duration > 0,
               let microseconds = Double(line.dropFirst("out_time_us=".count)) {
                onProgress(min(0.99, microseconds / 1_000_000 / duration))
            } else {
                onOutput(line)
            }
        }
        let code = await runner.waitUntilExit()
        try runner.checkCancellation()
        guard code == 0, fm.fileExists(atPath: temporary) else {
            throw ServiceError.processFailed("ffmpeg", code)
        }
        let destination = FileUtil.uniqueOutputPath(
            in: outputDir, name: FileUtil.stem(of: inputPath), extension: format.fileExtension
        )
        try fm.moveItem(atPath: temporary, toPath: destination)
        onProgress(1)
        return destination
    }
}
