# External dependencies

SwiftPM has no external package dependencies. Apple supplies the SDK. Install yt-dlp and FFmpeg with ffprobe separately. Optional YouTube plugin discovery checks Tools in the app resources, then ~/Library/Application Support/ReeladaCommunity/Tools for bgutil-ytdlp-pot-provider-1.3.1 and node-v22.23.2. It checks paths, not signatures. Only use verified local files. See exact layout below. None of these tools are bundled. Review exact build licenses before redistributing binaries. Site names indicate compatibility only.

# 外部依赖和标识

SwiftPM 无第三方包依赖。编译需要 Apple SDK 和 Swift 工具链；系统框架由 macOS 提供。构建与测试会使用本机系统工具。源包不分发以下工具、模型或第三方媒体：

- [yt-dlp](https://github.com/yt-dlp/yt-dlp)：外部解析和下载进程，源码与打包版本的依赖许可可能不同。
- [FFmpeg / ffprobe](https://ffmpeg.org/legal.html)：外部合并和媒体检查工具；许可取决于具体构建选项。
- [Node.js](https://nodejs.org/) 等可选 JavaScript 运行时：按下载工具需要自行安装。

版本由使用者管理，若改为捆绑分发，须重新核对每一份构建及依赖的版本、来源、许可和对应源码。站点名称仅说明兼容性。未附官方图标，代码许可不授予代表官方发行或背书的权利。

## 可选 YouTube 工具（未捆绑）

启动时依次探测应用 Contents/Resources/Tools 和 ~/Library/Application Support/ReeladaCommunity/Tools。若同一目录内存在 bgutil-ytdlp-pot-provider-1.3.1/yt-dlp-plugins、bgutil-ytdlp-pot-provider-1.3.1/server/build/generate_once.js 与可执行的 node-v22.23.2/bin/node，YouTube 请求会自动传入插件目录、Node 路径与 server_home，不启动常驻 HTTP 服务。该检测独立于 Chrome 授权，不会自动安装工具。未找到整套文件时走普通 yt-dlp 路径。

仅使用自己核验过的工具和插件，避免共享可写目录。路径存在性检查不验证签名或来源。该插件和 Node 构建不包含在源码包内，另行分发前需核对上游许可。
