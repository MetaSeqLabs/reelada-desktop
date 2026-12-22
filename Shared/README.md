# Shared core

Apache-2.0 sources and tests for ClipRayCore. Build with `swift build --target ClipRayCore` and run `swift test --filter ClipRayCoreTests`. Models, queues, media tools and client protocols live here. No Node runtime or account backend is supplied. Keep desktop-only code out of this target.

# Shared · Apache-2.0

本目录的源码和测试按 [Apache-2.0](LICENSE) 提供。根目录 SwiftPM 清单将 Sources 单独编为 ClipRayCore，不依赖桌面目标或私有包。运行 swift build --target ClipRayCore 和 swift test --filter ClipRayCoreTests 验证。

- Models / Stores：任务、下载选项、状态、持久化及队列。
- Services：媒体解析和合并、协议、传输与客户端验证。BrowserSessionPayload 保留数据校验；ScopedCookieFileProviding 由宿主实现，测试用替身代替真实凭据存储。
- 不提供节点接单、会话签发、密钥管理或账户后台。节点如要采用此版本，须在其私有工程内适配并另行验证，不能引入桌面 UI 或直接复制仅按 GPL 提供的贡献。

保留文件许可标识与第三方声明。新增共享代码须具备相应授权。
