# Contributing · 贡献指南

Read [the conduct guidelines](CODE_OF_CONDUCT.md) and [security policy](SECURITY.md). Discuss large changes first. Submit one focused PR with a synthetic reproduction, regression test, results and known limits. Use English or Chinese. Preserve attribution, disclose external sources and confirm you can submit under the [applicable license](COPYRIGHT.md). No secrets, personal paths, media or production endpoints.

请先阅读行为准则和安全说明。较大改动先讨论，每个 PR 聚焦一个问题，附模拟复现、回归测试、结果和已知限制。中英文均可。保留署名，说明外部来源并确认有权按相应许可提交。禁止提交凭据、个人路径、媒体或生产地址。

Shared must not import the desktop target. Update script/locale-keys.txt and all ten catalogs together. Keep numeric bundle fields and ReeladaVersion aligned.

共享层不得依赖桌面目标。同步更新词条清单和十语资源，确保数字版本、构建号与候选标识一致。

## Local checks · 本地检查

Install Xcode, yt-dlp and FFmpeg first. / 先安装 Xcode、yt-dlp 和 FFmpeg。

```sh
./script/check-boundary.sh
swift test --parallel --num-workers 4
./script/build_and_run.sh --release
codesign --verify --strict dist/ReeladaCommunity.app
```

CI checks pushes and pull requests. With Go installed, run these in a clean checkout before generating dependencies or build output. The scan covers the working tree, not all historical commits.
CI 检查推送与拉取请求。安装 Go 后在干净源码目录生成依赖和构建产物前执行以下命令。扫描当前文件，不涵盖完整历史。

```sh
go run github.com/rhysd/actionlint/cmd/actionlint@v1.7.11 .github/workflows/ci.yml
go run github.com/zricethezav/gitleaks/v8@v8.24.3 dir --redact --no-banner .
```
