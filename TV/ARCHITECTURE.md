# tvOS 宿主结构

`AngelLiveTVOS/Other/SimpleLiveTVOSApp.swift` 是应用入口，负责共享服务启动、资源配置和 deep link。`Other/ContentView.swift` 在同一个 `TabView` 中提供收藏、平台和设置，并根据 `AppState.capabilities` 的 `hasHomeFeed` 与 `supportsSearch` 分别显示推荐和搜索。

单流直链（m3u8、flv、mp4、rtmp 等）、M3U 播放列表和插件订阅源共用上述入口。未安装插件时，用户仍可添加和播放直链与播放列表、管理收藏、查看历史记录及配置来源。

只有已安装 JS 插件时，宿主才允许使用插件 API 凭据、插件专属账号、插件静默更新和插件同步重试。直链和播放列表不会开启这些能力。平台外观同步独立于插件安装状态，应用启动时调用 `PlatformAppearanceSyncService.shared.setSyncAvailable(true)`。

| 目录 | 职责 |
| --- | --- |
| `AngelLiveTVOS/Source/Home` | 插件首页与 tvOS 图片呈现 |
| `AngelLiveTVOS/Source/Favorite` | 收藏列表、直链标题及播放入口 |
| `AngelLiveTVOS/Source/Platform` | 平台列表、来源管理、插件安装与外观设置 |
| `AngelLiveTVOS/Source/DetailPlayer` | 房间 ViewModel、播放器、控制层和焦点交互 |
| `AngelLiveTVOS/Source/Setting` | 设置、登录、同步、历史记录与开发者入口 |
| `AngelLiveTVOS/Source/Tools` | 远程输入及 App Group 插件同步适配 |
| `TopShelfExtension` | 读取共享展示快照并生成 Top Shelf 内容 |

宿主依赖 `AngelLiveCore` 的插件、播放恢复、收藏、同步和领域模型；播放器及第三方库适配通过 `AngelLiveDependencies`。焦点、遥控器、半屏/全屏导航留在宿主；不要把 tvOS 视图依赖反向引入 Core。

收藏加载完成后，`listVersion` 或直链标题 `streamTitles` 变化会触发 Top Shelf 展示快照发布。列表变化不重新启动收藏网络同步。扩展优先读取快照，空快照也属于有效结果。没有发布过快照的旧安装保留原有兼容路径。宿主与扩展的插件文件通过 App Group 同步，各自运行时仍使用各自进程的 `LiveParsePlugins.shared`。

播放器复用共享恢复协调器，宿主只适配引擎状态、采样和恢复动作。遥控器操作应验证焦点与操作后的页面状态；Siri Remote Menu 与原生窗口 Escape 不能互相替代。具体回归场景见 [TVFocusAndRemoteNavigation.md](../docs/TVFocusAndRemoteNavigation.md)。
