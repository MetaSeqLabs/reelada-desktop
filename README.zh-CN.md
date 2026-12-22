# Reelada Community · 影达桌面社区版

[English](README.md) · 本地源码已封版，尚未发布。© 2026 MetaSeq Labs

**1.1.0-dev.6 · 2026-12-22 · 源码预览版**。包含 TCP 监听冲突恢复、独立 YouTube 授权和十语资源校验。设置 → 通用 → 界面语言。支持简体中文、繁體中文、English、日本語、한국어、Deutsch、Français、Español、Português (Brasil)、Русский，可跟随系统。仅保存你有权保存且平台允许下载的内容。

设置 → YouTube：单独允许 yt-dlp 使用本机 Chrome 登录会话，默认关闭。通用浏览器选择用于 X 和 Instagram，不会开启 YouTube 授权。关闭仅影响新请求，不会退出 Chrome 或撤销系统权限。只能选择浏览器，不能指定其中的个人配置。工具可能读取日常登录会话；不确定时请保持关闭。社区版不向节点同步会话。

macOS 14+，Swift 6.2，使用带对应 SDK 的 Xcode。无需账户即可把有权保存的视频下载到本机。支持任务队列、画质、音轨、字幕选择与合并，实际可选项取决于站点、权限及工具版本。

## 本地运行

安装 Xcode 并完成首次启动，再在此目录运行：

```sh
brew install yt-dlp ffmpeg
swift build --target ClipRayCore
./script/check-boundary.sh
swift test
./script/build_and_run.sh --verify
```

边界检查使用系统 Ruby，同时验证版本和语言资源。新增词条时更新 script/locale-keys.txt 及十份语言文件。测试使用合成数据、模拟服务与本地工具，不等同于线上站点验收。首次使用请在侧栏选择一个单独的可写目录，然后添加授权链接，解析后选择画质、音轨和字幕再下载。若提示缺少工具，确认终端可以找到 yt-dlp、ffmpeg 和 ffprobe，并安装到应用可见的路径。详见 [外部依赖](THIRD_PARTY.md)。

`./script/build_and_run.sh --release` 仅在 dist 生成本机临时签名的 ReeladaCommunity.app，不安装、不公证、不启动。退出社区版后再构建。应用标识 org.reelada.community.desktop，任务目录位于 ~/Library/Application Support/ReeladaCommunity。输出文件夹由用户选择，避免与其他应用同时写同名文件。

## 范围和许可

这是独立源码快照，不是官方联网发行包。Swift 模块保留 ClipRay 历史名称。未配置账户服务，节点入口仅提示本地模式；客户端协议与模拟测试可供开发，未附节点程序、服务端、生产配置、原生 WebRTC 二进制、浏览器扩展或离线翻译模型。不会自动连接官方环境。

除 [Shared](Shared/README.md) 外，本项目代码及组合应用按 [GPL-3.0-only](LICENSE) 提供。Shared 单独采用 Apache-2.0。修改概述：拆出共享层，移除服务运行时和生产集成，隔离本地配置并重建社区打包流程。贡献请遵守对应目录的许可，附回归测试，勿提交私有配置或媒体。请先阅读 [安全说明](SECURITY.md)。

[Contribute / 贡献](CONTRIBUTING.md) · [Conduct / 行为](CODE_OF_CONDUCT.md) · [Security / 安全](SECURITY.md) · [Copyright / 版权](COPYRIGHT.md) · [Brand / 品牌](TRADEMARKS.md) · [Dependencies / 依赖](THIRD_PARTY.md) · [Changes / 更新](CHANGELOG.md)
