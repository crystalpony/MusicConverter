import Foundation
import AVFoundation
import Darwin

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

/// The queue runs its production implementation, with owned local URLs replacing platform URLs.
@MainActor
final class FixtureDownloadService: YtDlpService {
    let baseURL: String
    let slow: Bool
    init(baseURL: String, slow: Bool) { self.baseURL = baseURL; self.slow = slow; super.init() }

    override func download(
        url: String, outputDir: String, format: DownloadFormat = .audioMP3, bitrate: String = "320k",
        maxVideoHeight: Int? = nil, writeBilibiliDanmaku: Bool = false,
        cookieFile: String? = nil, cookiesFromBrowser: String? = nil, proxy: String? = nil,
        onProgress: @escaping (Double) -> Void = { _ in }, onProcessing: @escaping () -> Void = {},
        onOutput: @escaping (String) -> Void = { _ in }
    ) async throws -> (path: String, title: String) {
        let token = url.components(separatedBy: "id=").last ?? UUID().uuidString
        let route = token.hasPrefix("missing-batch") ? "missing-batch" : (slow ? "slow" : "fast")
        return try await super.download(
            url: "\(baseURL)/\(route)/\(token).wav", outputDir: outputDir,
            format: format, bitrate: bitrate,
            maxVideoHeight: maxVideoHeight, writeBilibiliDanmaku: writeBilibiliDanmaku,
            onProgress: onProgress,
            onProcessing: onProcessing, onOutput: onOutput
        )
    }
}

@main
struct UpgradeSmokeTests {
    @MainActor static func main() async {
        setbuf(stdout, nil)
        do {
            try await run()
            print("ALL UPGRADE INTEGRATION TESTS PASSED")
        } catch {
            print("Direct task diagnostics: \(DirectDownloadManager.shared.logOutput)")
            fputs("FAIL: \(error)\n", stderr)
            exit(1)
        }
    }

    @MainActor static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw TestFailure(description: message) }
    }

    @MainActor static func wait(_ message: String, seconds: Double = 90, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { throw TestFailure(description: "Timeout: \(message)") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    @MainActor static func verifyAudio(_ path: String, duration: Double = 8) async throws {
        let value = try await AVURLAsset(url: URL(fileURLWithPath: path)).load(.duration).seconds
        try expect(abs(value - duration) < 0.5, "Incorrect duration for \(path): \(value)")
    }

    @MainActor static func run() async throws {
        let fixture = CommandLine.arguments[1]
        let output = CommandLine.arguments[2]
        let base = CommandLine.arguments[3]
        let fm = FileManager.default
        try expect(FileUtil.isUpgradeDemo, "Tests must use isolated demo storage")
        let sample = fixture + "/sample.wav"
        let inputData = try Data(contentsOf: URL(fileURLWithPath: sample))
        try FileUtil.ensureDirectory(output)
        let settings = AppSettings()
        settings.outputDirectory = output
        settings.isPro = true
        settings.usePlatformCookies = false
        settings.cookieFilePath = ""
        settings.cookieBrowser = ""
        settings.useProxy = false
        settings.totalDownloadCount = 0
        await MusicLibraryStore.shared.scanDirectory(output)

        if CommandLine.arguments.count > 4 && CommandLine.arguments[4] == "batch-only" {
            try await verifyBatchFailureRetry(fixture: fixture, base: base, settings: settings)
            return
        }

        // Production encoders and metadata reader, including same-input/output directory protection.
        for format in AudioOutputFormat.allCases {
            let path = try await FFmpegService().convert(inputPath: sample, outputDir: output, format: format)
            try await verifyAudio(path)
            let probe = ProcessRunner()
            var encoding = ""
            for await line in probe.run(launchPath: "/usr/bin/env", arguments: [
                "ffprobe", "-v", "error", "-select_streams", "a:0", "-show_entries", "stream=codec_name",
                "-of", "default=nw=1:nk=1", path
            ]) { encoding += line }
            let probeCode = await probe.waitUntilExit()
            let expected = format == .mp3 ? "mp3" : (format == .m4a ? "aac" : format.codec)
            try expect(probeCode == 0 && encoding == expected, "Actual codec mismatch: \(encoding)")
            MusicLibraryStore.shared.addRecord(filePath: path, sourceFileName: "Owned fixture")
            try expect(FileUtil.ext(of: path) == format.fileExtension, "Wrong extension")
            print("PASS export \(format.rawValue): \(path)")
        }
        let collision = try await FFmpegService().convert(inputPath: sample, outputDir: output, format: .wav)
        try expect(collision.hasSuffix("sample (1).wav"), "Collision did not create unique filename")
        let inPlace = try await FFmpegService().convert(inputPath: sample, outputDir: fixture, format: .wav)
        try expect(inPlace != sample && (try? Data(contentsOf: URL(fileURLWithPath: sample))) == inputData,
                   "Source was overwritten")
        print("PASS same-name and same-directory source protection")

        let decrypted = try await NcmdumpService().decrypt(inputPath: fixture + "/fixture.ncm", outputDir: output)
        try await verifyAudio(decrypted.path)
        let decryptAgain = try await NcmdumpService().decrypt(inputPath: fixture + "/fixture.ncm", outputDir: output)
        try expect(decrypted.path != decryptAgain.path, "NCM collision overwrote first result")
        print("PASS owned NCM fixture decrypt and collision protection")

        let launchRunner = ProcessRunner()
        for await _ in launchRunner.run(launchPath: "/usr/bin/true", arguments: []) {}
        let successfulExit = await launchRunner.waitUntilExit()
        for await _ in launchRunner.run(launchPath: "/tmp/tunely-nonexistent-executable", arguments: []) {}
        let failedExit = await launchRunner.waitUntilExit()
        try expect(successfulExit == 0 && failedExit == -1, "Failed launch reused previous exit status")
        print("PASS failed launch does not reuse prior success")

        // Cancel a real subprocess tree and confirm its child stopped.
        let runner = ProcessRunner()
        var child: pid_t = 0
        for await line in runner.run(launchPath: "/bin/sh", arguments: ["-c", "sleep 30 & echo child=$!; wait"]) {
            if line.hasPrefix("child="), let pid = pid_t(line.dropFirst(6)) {
                child = pid
                runner.terminate()
            }
        }
        _ = await runner.waitUntilExit()
        try await Task.sleep(nanoseconds: 200_000_000)
        try expect(child > 0 && kill(child, 0) != 0, "Cancelled subprocess child is still running")
        print("PASS cancellation stops real subprocess tree")

        let local = LocalProcessingManager.shared
        let long = fixture + "/long.wav"
        local.enqueue(paths: [long, sample], kind: .convert, format: .m4a, settings: settings)
        try await wait("local conversion starts") { local.tasks.first?.status == .converting }
        let cancelledID = local.tasks[0].id
        local.cancel(cancelledID)
        try await wait("local queue finishes") { !local.isProcessing }
        try expect(local.tasks[0].status == .cancelled && local.tasks[1].status == .completed,
                   "Cancellation stopped next queued conversion")
        print("PASS local cancellation preserves next task")
        let broken = fixture + "/broken.wav"
        try Data("broken input".utf8).write(to: URL(fileURLWithPath: broken))
        local.enqueue(paths: [broken], kind: .convert, settings: settings)
        try await wait("corrupt conversion fails") { !local.isProcessing }
        let failedID = local.tasks.last!.id
        try expect(local.tasks.last?.status == .failed, "Invalid audio did not fail")
        try inputData.write(to: URL(fileURLWithPath: broken))
        local.retry(failedID, settings: settings)
        try await wait("retry local conversion") { !local.isProcessing }
        try expect(local.tasks.last?.status == .completed && local.tasks.last?.id == failedID,
                   "Retry did not retain and complete the same task")
        print("PASS local failure retry")

        // Real inference against the existing installed local model, with stage updates.
        local.enqueue(paths: [sample], kind: .instrumental, settings: settings)
        try await wait("local accompaniment", seconds: 240) { !local.isProcessing }
        let instrumental = local.tasks.last!
        try expect(instrumental.status == .completed, "Local accompaniment: \(instrumental.errorMessage ?? "unknown")")
        try await verifyAudio(instrumental.outputPath)
        try expect((try? Data(contentsOf: URL(fileURLWithPath: sample))) == inputData, "Accompaniment modified original")
        print("PASS actual local accompaniment inference: \(instrumental.outputPath)")

        // Slow owned HTTP stream gives a deterministic window for cancellation.
        let direct = DirectDownloadManager.shared
        direct.start(url: base + "/slow/cancel-test.wav", platform: "Local fixture", format: .audioMP3, settings: settings)
        try await wait("direct bytes arrive") { (direct.tasks.last?.progress ?? 0) > 0 }
        let directID = direct.tasks.last!.id
        direct.cancel(directID)
        try await wait("direct cancellation finishes") { !direct.isDownloading }
        try expect(direct.tasks.last?.status == .cancelled && settings.totalDownloadCount == 0,
                   "Cancelled download was completed or counted")
        print("PASS real HTTP download cancellation")

        let concurrentCount = settings.totalDownloadCount
        direct.start(url: base + "/medium/concurrent-one.wav", platform: "Local fixture", format: .audioMP3, settings: settings)
        direct.start(url: base + "/medium/concurrent-two.wav", platform: "Local fixture", format: .audioMP3, settings: settings)
        let concurrentIDs = Set(direct.tasks.suffix(2).map(\.id))
        try await wait("two direct downloads start together") {
            let current = direct.tasks.filter { concurrentIDs.contains($0.id) }
            return current.count == 2
                && current.allSatisfy { $0.status == .downloading && $0.progress > 0 }
                && direct.activeCount == 2
        }
        try await wait("concurrent direct downloads finish", seconds: 180) { !direct.isDownloading }
        let concurrentTasks = direct.tasks.filter { concurrentIDs.contains($0.id) }
        try expect(concurrentTasks.count == 2 && concurrentTasks.allSatisfy { $0.status == .completed },
                   "Concurrent link downloads did not complete")
        try expect(concurrentTasks.allSatisfy { $0.outputPath.contains("/音频/") },
                   "Audio downloads were not organized into the audio directory")
        try expect(settings.totalDownloadCount == concurrentCount + 2,
                   "Concurrent link downloads counted incorrectly")
        print("PASS two link downloads run concurrently")
        let seriesDirectory = FileUtil.organizedDownloadDirectory(
            baseDirectory: output,
            format: .bestVideo,
            collectionTitle: "异世界舅舅"
        )
        try expect(seriesDirectory.hasSuffix("/剧集/异世界舅舅"),
                   "Series downloads were not organized by title")
        print("PASS downloads are organized by media type and series")

        direct.start(url: base + "/fast/with-instrumental.wav", platform: "Local fixture", format: .audioMP3,
                     createInstrumental: true, settings: settings)
        try await wait("original downloaded before accompaniment") {
            !(direct.tasks.last?.originalOutputPath.isEmpty ?? true) && direct.isDownloading
        }
        let original = direct.tasks.last!.originalOutputPath
        let originalCount = settings.totalDownloadCount
        let companionID = direct.tasks.last!.id
        direct.cancel(companionID)
        try await wait("companion cancellation finishes") { !direct.isDownloading }
        try expect(direct.tasks.last?.status == .cancelled && fm.fileExists(atPath: original), "Original lost on cancel")
        direct.retry(companionID, settings: settings)
        try await wait("companion retry", seconds: 240) { !direct.isDownloading }
        try expect(direct.tasks.last?.status == .completed, "Companion retry failed: \(direct.tasks.last?.errorMessage ?? "unknown")")
        try expect(settings.totalDownloadCount == originalCount && direct.tasks.last?.originalOutputPath == original,
                   "Companion retry redownloaded or double-counted original")
        try await verifyAudio(direct.tasks.last!.instrumentalOutputPath)
        try expect(MusicLibraryStore.shared.records.filter { $0.filePath == original }.count == 1,
                   "Original duplicated in library")
        print("PASS companion retry reuses original; counter and library remain unique")

        // Cause a real separation error while retaining the already-downloaded original path.
        direct.start(url: base + "/fast/with-separation-failure.wav", platform: "Local fixture",
                     format: .audioMP3, createInstrumental: true, settings: settings)
        try await wait("failure fixture original saved") {
            !(direct.tasks.last?.originalOutputPath.isEmpty ?? true) && direct.isDownloading
        }
        let failureTaskID = direct.tasks.last!.id
        let failureOriginal = direct.tasks.last!.originalOutputPath
        let originalBytes = try Data(contentsOf: URL(fileURLWithPath: failureOriginal))
        let failureCount = settings.totalDownloadCount
        try Data("controlled invalid audio".utf8).write(to: URL(fileURLWithPath: failureOriginal))
        try await wait("actual separator failure", seconds: 120) { !direct.isDownloading }
        try expect(direct.tasks.last?.status == .failed, "Separation error was not marked failed")
        try originalBytes.write(to: URL(fileURLWithPath: failureOriginal))
        direct.retry(failureTaskID, settings: settings)
        try await wait("failed separation retry", seconds: 240) { !direct.isDownloading }
        try expect(direct.tasks.last?.status == .completed && settings.totalDownloadCount == failureCount,
                   "Failed separation retry redownloaded or failed")
        try expect(direct.tasks.last?.originalOutputPath == failureOriginal, "Retry changed original")
        try await verifyAudio(direct.tasks.last!.instrumentalOutputPath)
        print("PASS actual separation failure retries only accompaniment")

        // Fail a link attempt, make that same URL available, retry the same task.
        direct.start(url: base + "/missing/recovered.wav", platform: "Local fixture", format: .audioMP3, settings: settings)
        try await wait("failed download", seconds: 120) { !direct.isDownloading }
        let linkID = direct.tasks.last!.id
        try expect(direct.tasks.last?.status == .failed, "404 was not failed")
        // Server toggles availability via an owned fixture marker.
        try Data().write(to: URL(fileURLWithPath: fixture + "/recover-404"))
        direct.retry(linkID, settings: settings)
        try await wait("failed link retry") { !direct.isDownloading }
        try expect(direct.tasks.last?.status == .completed && direct.tasks.last?.id == linkID, "Failed link retry did not recover")
        print("PASS actual failed-link retry")

        func song(_ id: String) -> PlatformSong {
            PlatformSong(id: id, title: "Owned fixture \(id)", artist: "Test", album: "",
                         duration: 8, coverURL: "", platform: .netease)
        }
        let batch = BatchDownloadManager { FixtureDownloadService(baseURL: base, slow: false) }
        let beforeBatch = settings.totalDownloadCount
        batch.enqueue(songs: [song("queue-a"), song("queue-b"), song("queue-c")], format: .audioMP3,
                      playlistName: "Owned test playlist", settings: settings)
        try await wait("batch first task starts") { batch.tasks.first?.status == .downloading }
        batch.pause()
        batch.cancel(batch.tasks[2].id)
        try await wait("paused batch current task finishes") { batch.tasks[0].status == .completed }
        try await Task.sleep(nanoseconds: 150_000_000)
        try expect(batch.isPaused && batch.tasks[1].status == .pending && batch.tasks[2].status == .cancelled,
                   "Pause dispatched next task or waiting removal failed")
        batch.resume()
        try await wait("batch resumes") { !batch.isDownloading }
        try expect(batch.tasks[1].status == .completed && settings.totalDownloadCount == beforeBatch + 2,
                   "Resumed queue count/result incorrect")
        batch.retry(batch.tasks[2].id, settings: settings)
        try await wait("batch retries cancelled waiting item") { !batch.isDownloading }
        try expect(batch.tasks[2].status == .completed && settings.totalDownloadCount == beforeBatch + 3,
                   "Batch retry duplicated count")
        print("PASS queue pause/resume, waiting removal, same-task retry and counters")

        let activeBatch = BatchDownloadManager { FixtureDownloadService(baseURL: base, slow: true) }
        activeBatch.enqueue(songs: [song("queue-active"), song("queue-next")], format: .audioMP3,
                            playlistName: "Owned cancellation playlist", settings: settings)
        try await wait("batch active bytes") { (activeBatch.tasks.first?.progress ?? 0) > 0 }
        activeBatch.cancel(activeBatch.tasks[0].id)
        try await wait("next batch starts after cancellation") { activeBatch.tasks[1].status == .downloading }
        activeBatch.cancel(activeBatch.tasks[1].id)
        try await wait("batch cancellations finish") { !activeBatch.isDownloading }
        try expect(activeBatch.tasks.allSatisfy { $0.status == .cancelled }, "Batch cancellation states incorrect")
        print("PASS batch active cancellation continues to next task")

        let expectedIDs = Set(MusicLibraryStore.shared.records.map(\.id))
        await MusicLibraryStore.shared.scanDirectory(output)
        try expect(expectedIDs.isSubset(of: Set(MusicLibraryStore.shared.records.map(\.id))),
                   "Rescan dropped non-MP3 output")
        try expect(!((try? fm.contentsOfDirectory(atPath: output)) ?? []).contains { $0.hasPrefix(".tunely-") },
                   "Local temporary files remained")
        print("PASS rescan retains new formats and local temporary directories are cleaned")
        try await verifyBatchFailureRetry(fixture: fixture, base: base, settings: settings)
    }

    @MainActor static func verifyBatchFailureRetry(fixture: String, base: String, settings: AppSettings) async throws {
        func song(_ id: String) -> PlatformSong {
            PlatformSong(id: id, title: "Owned \(id)", artist: "Test", album: "", duration: 8,
                         coverURL: "", platform: .netease)
        }
        let batch = BatchDownloadManager { FixtureDownloadService(baseURL: base, slow: false) }
        let count = settings.totalDownloadCount
        batch.enqueue(songs: [song("missing-batch-one"), song("batch-after-failure")], format: .audioMP3,
                      playlistName: "Failure recovery", settings: settings)
        try await wait("batch failure continues", seconds: 120) { !batch.isDownloading }
        let id = batch.tasks[0].id
        try expect(batch.tasks[0].status == .failed && batch.tasks[1].status == .completed,
                   "Failed batch item stopped following song")
        try expect(settings.totalDownloadCount == count + 1 && batch.lastResult?.failed == 1,
                   "Failed batch item was counted as success")
        try Data().write(to: URL(fileURLWithPath: fixture + "/recover-batch"))
        batch.retry(id, settings: settings)
        try await wait("batch failed item retry", seconds: 120) { !batch.isDownloading }
        try expect(batch.tasks[0].status == .completed && batch.tasks[0].id == id,
                   "Failed batch task did not recover under same ID")
        try expect(settings.totalDownloadCount == count + 2 && batch.lastResult?.failed == 0 && batch.lastResult?.completed == 2,
                   "Retry statistics retained failure or duplicated count")
        print("PASS batch actual failure retry updates results and counts once")
    }
}
