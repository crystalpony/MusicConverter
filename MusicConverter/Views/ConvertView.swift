import SwiftUI
import UniformTypeIdentifiers

/// 统一转换 Tab：本地音频格式转换 + 网易云 NCM 解密（复古包豪斯，随窗口自适应）
struct ConvertView: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var manager = LocalProcessingManager.shared

    private var tasks: [ConvertTask] { manager.tasks }
    private var logOutput: String { manager.logOutput }
    @State private var operation: ConvertTask.TaskKind = .convert
    @State private var outputFormat: AudioOutputFormat = .mp3
    @State private var showUpgradeAlert: Bool = false
    @State private var isTargeted: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // 标题
            HStack(spacing: 10) {
                Rectangle().fill(Bauhaus.yellow).frame(width: 14, height: 14)
                Text("转换")
                    .font(BauhausFont.title(24))
                    .foregroundStyle(Bauhaus.ink)
                Spacer()
                Text("音频转换 · NCM 解密 · 本地伴奏")
                    .font(BauhausFont.body(12))
                    .foregroundStyle(Bauhaus.inkSecondary)
            }

            operationOptions

            // 拖拽区
            dropZone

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
        .alert("免费版转换次数受限", isPresented: $showUpgradeAlert) {
            Button("升级到 Pro") {
                NotificationCenter.default.post(name: .showProPurchase, object: nil)
            }
            Button("稍后再说", role: .cancel) {}
        } message: {
            Text("免费版最多同时处理 \(settings.effectiveConvertLimit) 个文件，升级 Pro 后可无限制批量转换。")
        }
    }

    // MARK: - 拖拽区（包豪斯硬边框）

    private var dropZone: some View {
        ZStack {
            Rectangle()
                .fill(isTargeted ? Bauhaus.yellow.opacity(0.18) : Bauhaus.surface)
                .bauhausBorder(isTargeted ? Bauhaus.red : Bauhaus.ink, width: 2)

            VStack(spacing: 10) {
                ZStack {
                    Circle().fill(Bauhaus.yellow).frame(width: 46, height: 46)
                        .bauhausBorder(width: 2, cornerRadius: 23)
                    Image(systemName: "arrow.down.doc.fill")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(Bauhaus.ink)
                }
                Text(operation == .instrumental ? "拖入本地音频生成伴奏（保留原曲）" : "拖拽音频 / .ncm 文件或文件夹到此处")
                    .font(BauhausFont.heading(14))
                    .foregroundStyle(Bauhaus.ink)
                Text("点击可打开文件选择")
                    .font(BauhausFont.body(11))
                    .foregroundStyle(Bauhaus.inkSecondary)
            }
        }
        .frame(height: 130)
        .contentShape(Rectangle())
        .onTapGesture { openPanel() }
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            handleProviders(providers)
            return !providers.isEmpty
        }
    }

    // MARK: - 空状态

    private var emptyState: some View {
        VStack(spacing: 16) {
            Spacer()
            ZStack {
                Circle().fill(Bauhaus.red)
                    .frame(width: 88, height: 88).offset(x: -24)
                    .bauhausBorder(width: 3, cornerRadius: 44)
                BauhausTriangle().fill(Bauhaus.yellow)
                    .frame(width: 82, height: 76).offset(x: 22, y: 8)
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(.white).offset(x: -24)
            }
            .padding(.bottom, 4)
            Text("拖入文件即可自动识别并处理")
                .font(BauhausFont.heading(16))
                .foregroundStyle(Bauhaus.ink)
            VStack(spacing: 4) {
                Text(operation == .instrumental ? "Apple 芯片 · macOS 14+ · 首次需联网准备组件" : "导出 MP3 / M4A / WAV / FLAC；NCM 自动解密还原")
                Text("任务串行处理，切换页面后仍可查看；同名文件自动另存")
            }
            .font(BauhausFont.body(12))
            .foregroundStyle(Bauhaus.inkSecondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 任务列表卡片

    private var taskListCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader(title: "处理任务", trailing: "\(tasks.count)")
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(tasks) { task in
                        taskRow(task)
                        Rectangle().fill(Bauhaus.ink.opacity(0.12)).frame(height: 1)
                    }
                }
            }
        }
        .background(Bauhaus.surface)
        .bauhausBorder(width: 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func taskRow(_ task: ConvertTask) -> some View {
        HStack(spacing: 12) {
            // 类型标签
            Text(task.kind.rawValue)
                .font(BauhausFont.body(11))
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(task.kind == .decrypt ? Bauhaus.red : Bauhaus.blue)
                .bauhausBorder(width: 1.5, cornerRadius: 2)

            VStack(alignment: .leading, spacing: 4) {
                Text(task.title.isEmpty ? task.inputPath : task.title)
                    .font(BauhausFont.body(13))
                    .foregroundStyle(Bauhaus.ink)
                    .lineLimit(1)
                if !task.format.isEmpty {
                    Text(task.format.uppercased())
                        .font(BauhausFont.body(11))
                        .foregroundStyle(Bauhaus.inkSecondary)
                }
            }

            Spacer()

            if task.isActive && task.status != .pending {
                VStack(alignment: .trailing, spacing: 3) {
                    if task.status == .converting && task.progress > 0 {
                        ProgressView(value: task.progress).frame(width: 90)
                        Text("\(Int(task.progress * 100))%")
                            .font(BauhausFont.body(11).monospacedDigit())
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Text(task.phaseDescription).font(BauhausFont.body(11))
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
                Button("取消") { manager.cancel(task.id) }
                    .buttonStyle(.borderless)
            } else if task.status == .failed || task.status == .cancelled {
                Button("重试") { manager.retry(task.id, settings: settings) }
                    .buttonStyle(.borderless)
            }
            if !task.outputPath.isEmpty {
                Button { NSWorkspace.shared.selectFile(task.outputPath, inFileViewerRootedAtPath: "") } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless).help("在 Finder 中显示")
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

    // MARK: - 拖拽/选择处理

    /// 异步收集拖入的文件 URL
    private func handleProviders(_ providers: [NSItemProvider]) {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in providers {
            guard provider.canLoadObject(ofClass: URL.self) else { continue }
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url = url {
                    lock.lock(); urls.append(url); lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            if !urls.isEmpty { routeInputs(urls) }
        }
    }

    /// 点击弹出系统文件选择面板
    private func openPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            routeInputs(panel.urls)
        }
    }

    // MARK: - 路由：按类型分发到转换 / 解密

    private func routeInputs(_ urls: [URL]) {
        var paths: [String] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                let files = (try? FileManager.default.contentsOfDirectory(
                    at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
                )) ?? []
                paths += files.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
                    .sorted { $0.path < $1.path }.map(\.path)
            } else {
                paths.append(url.path)
            }
        }
        let supported = paths.filter { LocalProcessingManager.supportedExtensions.contains(FileUtil.ext(of: $0).lowercased()) }
        let capacity = max(0, settings.effectiveConvertLimit - manager.activeCount)
        if !settings.isPro && supported.count > capacity { showUpgradeAlert = true }
        manager.enqueue(paths: paths, kind: operation, format: outputFormat, settings: settings)
    }

    private var operationOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("处理方式", selection: $operation) {
                Text("格式转换 / NCM 解密").tag(ConvertTask.TaskKind.convert)
                Text("生成伴奏").tag(ConvertTask.TaskKind.instrumental)
            }
            .pickerStyle(.segmented)
            if operation == .convert {
                HStack {
                    Picker("输出格式", selection: $outputFormat) {
                        ForEach(AudioOutputFormat.allCases) { format in
                            Text(format.rawValue).tag(format)
                        }
                    }
                    .frame(width: 175)
                    if outputFormat.supportsBitrate {
                        Picker("码率", selection: $settings.defaultBitrate) {
                            ForEach(AppSettings.bitrateOptions, id: \.self) { Text($0).tag($0) }
                        }
                        .frame(width: 150)
                    } else {
                        Text("转为无损格式不会提升原始音质")
                            .font(BauhausFont.body(11)).foregroundStyle(Bauhaus.inkSecondary)
                    }
                    Spacer()
                }
            } else {
                Text("保留原曲，另存 MP3 伴奏；NCM 文件请先解密")
                    .font(BauhausFont.body(11)).foregroundStyle(Bauhaus.inkSecondary)
            }
        }
    }

    // MARK: - Helpers

    private func statusColor(_ status: ConvertTask.TaskStatus) -> Color {
        switch status {
        case .pending: return Bauhaus.inkSecondary
        case .preparing, .converting, .decrypting, .separating: return Bauhaus.blue
        case .completed: return Bauhaus.blue
        case .failed: return Bauhaus.red
        case .cancelled: return Bauhaus.inkSecondary
        }
    }
}
