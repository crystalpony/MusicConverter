import Foundation
import Darwin

/// 通用异步 Process 执行器
/// 通过 Pipe 实时读取 stdout/stderr，支持进度解析
class ProcessRunner {
    private var process: Process?
    private(set) var wasCancelled = false

    /// 执行命令并通过 AsyncStream 实时返回完整输出行
    func run(
        launchPath: String,
        arguments: [String],
        cwd: String? = nil,
        environment: [String: String] = [:]
    ) -> AsyncStream<String> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: String.self,
            bufferingPolicy: .bufferingNewest(1024)
        )

        // 启动失败时不能沿用上一条命令的退出状态。
        process = nil
        guard !wasCancelled else {
            continuation.finish()
            return stream
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: launchPath)
        proc.arguments = arguments

        if let cwd = cwd {
            proc.currentDirectoryURL = URL(fileURLWithPath: cwd)
        }

        // 设置环境变量，确保内嵌工具可被找到
        var env = ProcessInfo.processInfo.environment
        let bundleResources = Bundle.main.resourcePath ?? ""
        env["PATH"] = "\(bundleResources)/Tools/\(ToolManager.shared.architectureDirectory):\(bundleResources):/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin"
        env.merge(environment) { _, override in override }
        proc.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        do {
            try proc.run()
            self.process = proc
            // 父进程关闭写端，读线程在子进程退出后才能收到 EOF。
            stdoutPipe.fileHandleForWriting.closeFile()
            stderrPipe.fileHandleForWriting.closeFile()

            let readers = DispatchGroup()
            for (pipe, prefix) in [(stdoutPipe, ""), (stderrPipe, "[stderr] ")] {
                readers.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    Self.readLines(from: pipe.fileHandleForReading, prefix: prefix, into: continuation)
                    readers.leave()
                }
            }
            readers.notify(queue: .global(qos: .userInitiated)) {
                continuation.finish()
            }
        } catch {
            continuation.yield("[error] \(error.localizedDescription)")
            continuation.finish()
        }

        return stream
    }

    /// 等待进程结束并返回退出码
    func waitUntilExit() async -> Int32 {
        guard let proc = process else { return -1 }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                proc.waitUntilExit()
                continuation.resume(returning: proc.terminationStatus)
            }
        }
    }

    /// 取消当前尝试，并终止它启动的工具进程（包括 yt-dlp 的后处理）。
    func terminate() {
        wasCancelled = true
        guard let proc = process, proc.isRunning else { return }
        let pid = proc.processIdentifier
        if getpgid(pid) == pid {
            kill(-pid, SIGTERM)
        } else {
            for child in Self.descendants(of: pid).reversed() { kill(child, SIGTERM) }
            proc.terminate()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            guard proc.isRunning else { return }
            if getpgid(pid) == pid {
                kill(-pid, SIGKILL)
            } else {
                for child in Self.descendants(of: pid).reversed() { kill(child, SIGKILL) }
                kill(pid, SIGKILL)
            }
        }
    }

    func checkCancellation() throws {
        if wasCancelled { throw CancellationError() }
        try Task.checkCancellation()
    }

    private static func descendants(of pid: pid_t) -> [pid_t] {
        let query = Process()
        query.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        query.arguments = ["-P", String(pid)]
        let pipe = Pipe()
        query.standardOutput = pipe
        query.standardError = FileHandle.nullDevice
        guard (try? query.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        query.waitUntilExit()
        let children = String(decoding: data, as: UTF8.self)
            .split(separator: "\n").compactMap { pid_t($0) }
        return children.flatMap { [$0] + descendants(of: $0) }
    }

    private static func readLines(
        from handle: FileHandle,
        prefix: String,
        into continuation: AsyncStream<String>.Continuation
    ) {
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            // POSIX read 会在有字节可读时返回；FileHandle.readData(ofLength:)
            // 可能攒满缓冲区，导致短进度行直到下载结束才出现在界面。
            let count = buffer.withUnsafeMutableBytes {
                Darwin.read(handle.fileDescriptor, $0.baseAddress, $0.count)
            }
            if count < 0 && errno == EINTR { continue }
            if count <= 0 { break }
            pending.append(contentsOf: buffer.prefix(count))
            while let end = pending.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                let line = String(decoding: pending[..<end], as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !line.isEmpty { continuation.yield(prefix + line) }
                pending.removeSubrange(...end)
            }
        }
        if !pending.isEmpty {
            let line = String(decoding: pending, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { continuation.yield(prefix + line) }
        }
        handle.closeFile()
    }
}
