![AngelLive 系统架构图](architecture.svg)

## 四层职责速览

| 层级 | 职责 |
| --- | --- |
| 展现层 | iOS / iPadOS 处理手势和画中画，macOS 管理播放窗口，tvOS 管理遥控器焦点。[Top Shelf 扩展](../TV/TopShelfExtension/ContentProvider.swift)优先读取 App Group 快照。 |
| 接入层 | [统一入口](../Shared/AngelLiveCore/Sources/AngelLiveCore/Services/UnifiedSourceInputClassifier.swift)识别直链、M3U 播放列表和插件订阅源。自动识别时按需探测 HTTP(S) 内容，上限为 8 秒、64 KiB。HLS 按单流播放，频道列表先预览再导入。 |
| 核心层 | [Core](../Shared/AngelLiveCore/Package.swift) 管理首页、搜索、收藏、选流、播放恢复与弹幕。同包的 DiagnosticsUI 提供诊断界面，[Dependencies](../Shared/AngelLiveDependencies/Package.swift) 适配播放器、投屏和实时字幕，[SharedAssets](../Shared/SharedAssets/Package.swift) 提供跨端资源与样式。 |
| 数据层 | CloudKit 私有库同步收藏、书签、外观和订阅。Keychain 分开保管插件会话与 API 凭据。沙盒保存插件包和历史，App Group 共享快照。 |

## 5 个 Scheme 分发矩阵

[工作区](../AngelLive.xcworkspace/contents.xcworkspacedata)的 5 个 Scheme 对应 4 个主应用 target。两个 tvOS Scheme 共用同一 target，均嵌入 Top Shelf 扩展。在四个共享库中，扩展仅直接链接 Core。

| Scheme | 平台与分发 | 构建差异 |
| --- | --- | --- |
| [AngelLive](../iOS/AngelLive.xcodeproj/xcshareddata/xcschemes/AngelLive.xcscheme) | iOS / iPadOS | iPhone 和 iPad 共用一个应用 |
| [AngelLiveMacOS](../macOS/AngelLiveMacOS.xcodeproj/xcshareddata/xcschemes/AngelLiveMacOS.xcscheme) | macOS 独立版 | 链接 Sparkle，支持应用内更新 |
| [AngelLiveMacOS-AppStore](../macOS/AngelLiveMacOS.xcodeproj/xcshareddata/xcschemes/AngelLiveMacOS-AppStore.xcscheme) | Mac App Store | 独立 target，启用 `APPSTORE` |
| [AngelLiveTVOS](../TV/AngelLiveTVOS.xcodeproj/xcshareddata/xcschemes/AngelLiveTVOS.xcscheme) | tvOS 标准版 | `Debug` / `Release` |
| [AngelLiveTVOS-SimpleLive](../TV/AngelLiveTVOS.xcodeproj/xcshareddata/xcschemes/AngelLiveTVOS-SimpleLive.xcscheme) | tvOS 独立 Bundle ID | `Debug-SimpleLive` / `Release-SimpleLive` |

据基线 `48e39b7b` 的提交记录，5 个 Scheme 构建通过，两个包共通过 1,409 项单元测试（Core 1,244 项，Dependencies 165 项）。图中“零警告”指这两个包的测试编译。

## 核心架构红线

- **仓内依赖保持单向。** 三个本地 Swift 包提供四个库。Dependencies 依赖 Core，DiagnosticsUI 依赖 Core 和 SharedAssets。Core 在仓内只依赖 SharedAssets，禁止反向引用宿主、适配层或诊断界面。
- **零插件时仍可搜索和播放直链与 M3U 频道。** 统一界面按[来源能力](../Shared/AngelLiveCore/Sources/AngelLiveCore/Services/ApplicationCapabilities.swift)开放功能。只有在沙盒中安装 JS 插件后，才能使用插件账号、插件凭据和插件静默更新。
- **每个播放器独立管理选流和恢复预算。** [RoomSourceSession](../Shared/AngelLiveCore/Sources/AngelLiveCore/Playback/RoomSourceSession.swift) 只接受[房间、请求代次和选流代次](../Shared/AngelLiveCore/Sources/AngelLiveCore/Playback/PlaybackCallbackFence.swift)都匹配的回调，防止切房后旧结果覆盖新状态。
- **界面与播放会话由 `@MainActor` 管理。** 插件统一经 `LiveParsePlugins.shared` 调用，`JSContext`、`JSValue` 只在所属 [JSRuntime](../Shared/AngelLiveCore/Sources/AngelLiveCore/LiveParse/Plugin/JSRuntime.swift) 的串行队列上访问。
- **KSPlayer 版本由仓库来源决定。** 官方仓库使用 LGPL 版，fork 和无法识别仓库的源码包使用 GPL 版。运行时再按[播放计划](../Shared/AngelLiveDependencies/Sources/KSPlayerSessionConfigurator.swift)选择 AV 或 ME 内核。
