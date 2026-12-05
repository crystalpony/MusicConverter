import SwiftUI

/// 设置面板
struct SettingsView: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        Form {
            Section("外观") {
                Picker("外观模式", selection: $settings.appearanceMode) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("输出设置") {
                HStack {
                    TextField("输出目录", text: $settings.outputDirectory)
                    Button("选择...") {
                        chooseDirectory()
                    }
                }
            }

            Section("音频设置") {
                Picker("默认比特率", selection: $settings.defaultBitrate) {
                    ForEach(AppSettings.bitrateOptions, id: \.self) { rate in
                        Text(rate).tag(rate)
                    }
                }
            }

            Section("弹幕播放") {
                Toggle("跟随系统省电模式", isOn: $settings.danmakuFollowsLowPower)
                if settings.danmakuFollowsLowPower {
                    Text("省电模式 30 FPS，正常模式 60 FPS")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Picker("弹幕帧率", selection: $settings.danmakuFPS) {
                    ForEach(AppSettings.danmakuFrameRateOptions, id: \.self) { fps in
                        Text("\(fps) FPS").tag(fps)
                    }
                }
                .disabled(settings.danmakuFollowsLowPower)
                Text("当前有效帧率：\(settings.effectiveDanmakuFPS) FPS")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Text("弹幕不透明度")
                    Slider(value: $settings.danmakuOpacity, in: 0.15...1, step: 0.05)
                    Text("\(Int(settings.effectiveDanmakuOpacity * 100))%")
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                }
                HStack {
                    Text("弹幕覆盖范围")
                    Slider(value: $settings.danmakuArea, in: 0.25...1, step: 0.05)
                    Text("\(Int(settings.effectiveDanmakuArea * 100))%")
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                }
            }

            Section("网络设置") {
                Toggle("使用代理", isOn: $settings.useProxy)
                if settings.useProxy {
                    TextField("代理地址（如 http://127.0.0.1:7890）", text: $settings.proxyAddress)
                        .textFieldStyle(.roundedBorder)
                }
            }

            Section("Cookie") {
                Picker("从浏览器读取 Cookie", selection: $settings.cookieBrowser) {
                    ForEach(AppSettings.cookieBrowserOptions, id: \.1) { label, value in
                        Text(label).tag(value)
                    }
                }
                if !settings.cookieBrowser.isEmpty {
                    Text("下载时自动使用该浏览器的登录态（可下载 B 站会员/受限视频、解除 412）。推荐 Firefox/Chrome；Safari 受系统保护常读不到，需先在「系统设置 → 隐私与安全性 → 完全磁盘访问」给本 App 授权。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("浏览器配置（可选，如 Default / Profile 1）", text: $settings.cookieBrowserProfile)
                        .textFieldStyle(.roundedBorder)
                }
                HStack {
                    TextField("Cookie 文件路径（网易云/QQ音乐需要）", text: $settings.cookieFilePath)
                    Button("选择...") {
                        chooseCookieFile()
                    }
                }
                Toggle("优先使用平台登录 Cookie", isOn: $settings.usePlatformCookies)
            }

            Section("B 站下载账号") {
                BilibiliLoginEntryView()
            }

            Section("音乐平台账号") {
                PlatformLoginEntryView()
            }

            Section("快捷功能") {
                Toggle("启用菜单栏图标（可拖拽文件快速转换）", isOn: $settings.menuBarEnabled)
            }

            Section("Pro 版本") {
                if settings.isPro {
                    Label("已解锁 Pro", systemImage: "crown.fill")
                        .foregroundStyle(.yellow)
                } else {
                    Button("升级到 Pro") {
                        NotificationCenter.default.post(name: .showProPurchase, object: nil)
                    }
                }
            }

            Section("工具状态") {
                let status = ToolManager.shared.status()
                ForEach(status.sorted(by: { $0.key < $1.key }), id: \.key) { name, available in
                    HStack {
                        Text(name)
                        Spacer()
                        Image(systemName: available ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(available ? .green : .red)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 520)
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            settings.outputDirectory = url.path
        }
    }

    private func chooseCookieFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if panel.runModal() == .OK, let url = panel.url {
            settings.cookieFilePath = url.path
        }
    }
}
