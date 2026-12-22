# Reelada Community for macOS

[简体中文](README.zh-CN.md) · **1.1.0-dev.6** · Frozen source preview · Not published · © 2026 MetaSeq Labs

Queue downloads on your Mac, choose available quality, audio and subtitles, and merge tracks locally. No account required. This build has no configured account service or Node runtime. ClipRay is the historical Swift module name.

Only save content you have permission to download under the applicable service rules. Availability depends on the site and installed tools.

## Quick start

Use macOS 14+ with Xcode providing Swift 6.2 or newer. Finish first launch before building.

```sh
brew install yt-dlp ffmpeg
./script/check-boundary.sh
swift test
./script/build_and_run.sh --verify
```

Choose a writable destination in the sidebar, add a permitted link, then review formats before downloading. If tools are missing, check their executable paths. Settings → YouTube enables Chrome only by explicit consent. The separate browser picker applies to X and Instagram. Revocation affects new requests, not running processes. The app selects a browser, not a specific profile. The tool may use your everyday session. Leave access off if unsure.

Quit the community build before rebuilding. The --release script option creates an ad hoc signed dist/ReeladaCommunity.app without installing or notarizing it. Application ID: org.reelada.community.desktop. State: ~/Library/Application Support/ReeladaCommunity.

Settings → General supports system preference and ten locales: English, 简体中文, 繁體中文, 日本語, 한국어, Deutsch, Français, Español, Português (Brasil), Русский.

## License and project guides

[GPL-3.0-only](LICENSE) for the desktop and combined application; [Shared](Shared/README.md) separately uses [Apache-2.0](Shared/LICENSE).

[Contribute / 贡献](CONTRIBUTING.md) · [Conduct / 行为](CODE_OF_CONDUCT.md) · [Security / 安全](SECURITY.md) · [Copyright / 版权](COPYRIGHT.md) · [Brand / 品牌](TRADEMARKS.md) · [Dependencies / 依赖](THIRD_PARTY.md) · [Changes / 更新](CHANGELOG.md)
