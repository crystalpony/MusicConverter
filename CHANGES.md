# Mac 客户端改动声明

## 2026-12-05 v2.5.0 B 站会员画质、清晰度选择与弹幕下载

- 修改范围：macOS 链接下载、B 站账号登录、Cookie 管理、下载页面、设置和教程；版本 2.5.0，构建号 5。
- 修改文件：`Services/YtDlpService.swift`、`Services/DirectDownloadManager.swift`、`Services/MusicPlatformService.swift`、`Models/AppSettings.swift`、`Models/MusicPlatformAccount.swift`、`Utilities/PlatformDetector.swift`、`Views/DownloadView.swift`、`Views/PlatformLoginView.swift`、`Views/SettingsView.swift`、`Views/TutorialView.swift`、`Tests/UpgradeSmokeTests.swift`、项目 README 与本文件。
- 修改原因：B 站会员视频缺少清晰度选择，旧排序可能主动降档；弹幕没有落到下载目录；会员画质依赖手动配置浏览器 Cookie，登录态失败时缺少明确诊断。
- 改动：B 站视频先探测实际可用清晰度，默认最高可用，也可选择 1080P/720P/480P/360P；分辨率优先，同分辨率再优先 H.264 与更高码率。支持多分集全部下载拼接或仅当前分集，分片重试提高至 20 次。可下载同名 XML 与 ASS 弹幕。新增 App 内 B 站扫码登录，通过 `nav` 接口验证大会员状态，Cookie 写入 Keychain 和权限 600 的 yt-dlp Cookie 文件；登录后自动重新探测画质。保留浏览器 Cookie 与浏览器配置名支持。
- 验证：双架构 Release 构建通过，App 版本 2.5.0（构建号 5），包含 arm64 / x86_64；内置工具无 Homebrew 动态依赖；19 项集成回归全部通过；B 站扫码登录页已实际加载，公开视频 360P 完整下载并生成 1,400 条弹幕，最高画质 1080P 和 720P 限制参数模拟通过。
- 发布结果：提交 `4750f164f5c0a661a12522ef45b54846b2425635` 与 `v2.5.0` 标签已推送；GitHub Actions `47473714441` 成功。公开 Release 为 <https://github.com/crystalpony/MusicConverter/releases/tag/v2.5.0>，latest 指向 v2.5.0；资产包含 `Tunely-v2.5.0.dmg` 与 `SHA256.txt`，DMG SHA256 为 `30376358b3747e5c24e0ec13c14ca5f6c52b663e3b347b70e57722df4cb7448c`。本机 `/Applications/Tunely.app` 已更新为 2.5.0（5），旧版备份为 `/Applications/Tunely-2.4.0-backup-20261205-113601.app`。
- 未验证：未使用大会员账号完成扫码，会员专属 1080P 高码率/4K/8K 实际下载、真实会员完整视频、独立 Intel Mac、macOS 13 实机和多分集真实拼接尚未验证；Tunely 内置播放器不渲染外置 ASS。
- 对现有功能的影响：保留音乐下载、歌单、本地转换、NCM、伴奏、Pro 授权和设置；B 站视频增加一次画质探测，其他平台流程不变。

## 2026-10-04 v2.4.0 正式发行

- 修改范围：在 v2.3.0 正式源码上合入本地伴奏、多格式导出和任务控制；版本 2.4.0，构建号 4。保留正式版支付、公钥激活和网易云直连实现。
- 修改文件：App、Models、下载/本地处理/音乐库服务及相关 Views；新增 LocalProcessingManager、Tests 和测试/工具准备及检查脚本；Resources/Tools、ncmdump、ToolManager、ProcessRunner、Xcode 工程、.gitignore 与发布 workflow；同步 README。
- 修改原因：补齐本地处理入口和队列控制，修复同名输出覆盖、主线程目录扫描及发行工具对开发机 Homebrew 的依赖。
- 验证：双架构 Release 构建通过；工具无 Homebrew 动态依赖；x86_64 工具在本机 Rosetta 下实际导出四种格式和解密通过。19 项完整回归通过；Actions `37212515584` 成功，实际云端 DMG 镜像、版本/构建号、生产标识、双架构与严格签名检查通过。安装包 SHA256 `7f04fc01980750ea915527046b5f0cb19ae96c67125fdcd9860d4a60ce31b3ee`。公开 Release 与 latest 已验证，匿名下载直链 200；应用更新服务可识别新版。
- 对现有功能的影响：保留生产设置、平台 Cookie、Pro 授权及原下载/视频流程。Intel 支持基础功能；伴奏仅 Apple 芯片 macOS 14+。
- 未验证：独立 Intel Mac 和 macOS 13 实机、全新分离组件安装、真实歌曲听感和新付款交易；应用仍为 ad-hoc 签名，未经 Apple 公证。


## 2026-09-29 v2.3.0 网易云歌曲信息请求修复

- 修改范围：`Services/YtDlpService.swift`、`Resources/yt-dlp`、项目 README。
- 原因：macOS 系统代理将网易云的 HTTP 元数据请求转到本机代理后返回 502；旧内置 yt-dlp 还提示 Python 3.9 兼容性警告。
- 改动：未在 App 中启用代理时，网易云下载明确直连；用户手动配置的代理仍优先。内置 yt-dlp 更新为官方稳定版 2026.08.19。
- 已验证：同一歌曲在系统代理下可复现 502；明确直连后，独立测试版 App 已下载完整 119 秒音频并一键生成 119 秒伴奏，两个任务均显示完成；新版 yt-dlp 没有 Python 3.9 警告。无 Cookie 的命令行请求只返回 30 秒试听，有效的 App 平台 Cookie 可取得完整音源。
- 未验证：其他网易云歌曲的完整音源可用性、不同网络和代理环境。
- 对现有功能的影响：仅改变网易云在 App 代理关闭时的连接方式；其他平台沿用原连接方式。

## 2026-09-29 v2.3.0 下载任务稳定性与伴奏生成

- 修改范围：`Views/DownloadView.swift`、`Views/DownloadStatusView.swift`、`Services/DirectDownloadManager.swift`、`Services/AudioSeparatorService.swift`、`Services/ProcessRunner.swift`、`Services/YtDlpService.swift`、`MusicConverter.xcodeproj/project.pbxproj`、`Resources/uv*`，以及项目 README。
- 原因：链接下载状态随页面重建丢失；子进程输出按数据块解析可能漏掉进度；用户需要下载歌曲后在本机生成伴奏。
- 改动：链接下载状态迁至应用级管理器；状态窗口同时显示链接和歌单任务；按完整输出行解析进度，限制日志刷新；使用 yt-dlp 的最终文件路径；新增“下载并生成伴奏”，首次使用自动安装本机分离组件，保留原曲并另存伴奏。
- 已验证：Mac Universal Release 构建包含 arm64 与 x86_64；本地签名 DMG 已完成校验、挂载、版本号及双架构检查；本地 HTTP 下载过程中切到转换页再返回，进度条仍实时显示 25% 并继续下载，统一状态窗口也显示完成记录；打包的 uv 能自动安装分离环境；测试版 App 对 12 秒合成音频执行一键下载并生成伴奏，原曲与伴奏分别保存，两者均为 12 秒 MP3，伴奏输出约 320 kbps。
- 未验证：真实歌曲的人声分离听感、Intel Mac 上原有功能的实际运行、不同 macOS 版本的实际运行。伴奏功能仅在 Apple 芯片 Mac 的 macOS 14 及以上开放。
- 对现有功能的影响：原下载和歌单下载入口保留；链接任务的会话历史限制为最近 200 条；首次生成伴奏约需 1 GB 本地空间和网络下载。
