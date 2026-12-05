# Tunely macOS

SwiftUI 桌面应用。构建检查：

```bash
bash scripts/prepare-release-tools.sh
xcodebuild -project MusicConverter.xcodeproj -scheme MusicConverter -configuration Release -destination 'generic/platform=macOS' ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build
```

2.5.1 新增最多 3 路链接并发下载；B 站番剧、电视剧、纪录片和电影系列可直接搜索名称，多选剧集或系列后加入队列；下载文件按 `音频/`、`视频/`、`剧集/剧名/` 自动整理。影音库改用稳定的原生 `AVPlayerView`，修复点击播放闪退，可从同名 XML 文件渲染滚动弹幕，并支持原生全屏和独立播放器窗口。播放器内可直接调整弹幕帧率、不透明度与覆盖范围；帧率可设 30/60/90/120 FPS，默认正常 60、系统省电模式 30；无弹幕、暂停时自动降低刷新和观察开销。

2.5.0 新增 B 站视频清晰度选择、最高可用画质、多分集完整版拼接和 XML/ASS 弹幕下载。可在“设置 → B 站下载账号”或下载选项中直接扫码登录，App 会验证大会员状态并将 Cookie 保存到本机 Keychain 与受保护的 yt-dlp Cookie 文件，用于解锁会员画质。

2.4.0 新增本地音频生成伴奏、MP3 / M4A / WAV / FLAC 导出和跨页面本地串行队列。转换、解密、伴奏与下载任务支持取消及失败重试；歌单支持暂停后续歌曲并继续。原曲成功后仅重试伴奏，下载计数不重复；重名输出另存。伴奏在本机分离人声，原曲和伴奏分别保存；分离效果取决于音源。伴奏功能需要 Apple 芯片 Mac、macOS 14 或更新版本。首次使用需联网安装约 1 GB 的本机组件，后续复用；Intel Mac 仍可使用原有下载、转换等功能。网易云歌曲在应用代理关闭时直连，避免系统代理导致的歌曲信息 502 错误；完整音源仍取决于平台授权和账号权限。

改动范围、验证结果与已知限制见 [CHANGES.md](./CHANGES.md)。

Pro 购买按钮打开 `https://gettunely.cn/purchase/`，并预填本机识别码。激活码由支付服务器在确认支付宝异步通知后签发；本应用只内置 Ed25519 公钥，离线验证激活码与本机 UUID 的绑定。私钥仅在服务器环境变量 `ACTIVATION_PRIVATE_KEY` 中，不得放入应用或仓库。

推送 `v*` 标签会触发 `.github/workflows/release.yml` 构建 Universal DMG 并上传 GitHub Release 草稿；检查安装包后再公开发布。当前流程使用临时签名，尚未配置 Developer ID 签名与苹果公证。

内置 FFmpeg 和 NCM 工具已改为独立发行构建，无需 Homebrew；来源、许可证和编译参数见 `MusicConverter/Resources/Tools/README.md`。运行 `bash scripts/test-upgrade.sh` 可验证真实编码、合成 NCM、伴奏模型和可控 HTTP 队列；`scripts/build-dmg.sh` 与 CI 使用 `scripts/verify-release-tools.sh` 检查工具架构和外部依赖。

Intel FFmpeg 在构建前从固定上游版本下载，并校验压缩包与二进制 SHA256；正式 App 完整内置该文件，用户无需下载工具。

2026-10-04 已公开 [v2.4.0](https://github.com/crystalpony/MusicConverter/releases/tag/v2.4.0)。Actions `37212515584` 成功，19 项集成回归通过，实际云端 DMG 的版本（2.4.0 / 4）、双架构、签名和工具检查通过；SHA256 `7f04fc01980750ea915527046b5f0cb19ae96c67125fdcd9860d4a60ce31b3ee`。更新检查可识别新版，官网已同步部署。
