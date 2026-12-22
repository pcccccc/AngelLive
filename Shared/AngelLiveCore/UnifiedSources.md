# 三端统一来源接入

以下接口均来自 `AngelLiveCore`。沿用宿主已有的 `PluginAvailabilityService(managesAPICredentialPolicy: true)`、`PluginSourceManager` 和 `HistoryModel` 实例。首次读取播放列表前可用 `await PlaylistInstanceStore.shared.warmUp()` 取得已加载快照。

## 添加来源

`UnifiedSourceInputClassifier` 是 `Sendable` 值类型。宿主可用 `init()`，或用 `init(pluginSourceManager: PluginSourceManager)` 复用当前订阅列表和健康状态。它的公开方法如下。

```swift
public func resolve(_ input: String, mode: UnifiedSourceInputMode = .auto) async -> UnifiedSourceInputResolution
public static func suggestedTitle(from url: URL) -> String
```

```swift
public enum UnifiedSourceInputMode: String, CaseIterable, Sendable {
    case auto, directStream, playlist, pluginSource
}

public enum UnifiedSourceInputResolution: Equatable, Sendable {
    case pluginSources(urls: [String])
    case playlist(url: String, preview: PlaylistPreview)
    case directStream(url: String, suggestedTitle: String)
    case failure(message: String)
}
```

| 结果 | 宿主处理 |
| --- | --- |
| `.directStream` | 确认标题后调用 `addOrUpdate(title:url:)`。返回的书签可立即转为房间。 |
| `.playlist` | 展示预览，确认后用 `PlaylistInstanceStore.shared.addAsync(name:iconURL:sourceURL:reservedNames:)` 保存，再调用 `await PlaylistPlatformService.shared.seed(preview, for: instance)`。 |
| `.pluginSources` | 管理器已保存订阅。读取其健康状态并沿用原安装同意流程。显式订阅和口令可保存为待重试状态，只有正文前缀提示 JSON 时必须先通过完整索引校验。 |
| `.failure` | 展示消息，保留输入供修改。取消任务后忽略过期结果。 |

`PlaylistPreview` 新增 `Equatable`，继续通过 `channelCount`、`groupCount`、`title` 读取预览。自动探测限制为 8 秒和 64 KiB。完整频道预览、订阅索引校验和播放清晰度探测各自独立。探测和预览保留原地址用于后续请求，日志中请省略地址和用户填写的标题。

`M3UPlaylistParser` 的三个方法均为纯函数。兼容入口 `looksLikePlaylist` 与 `looksLikeChannelPlaylist` 含义相同。

```swift
public static func looksLikeHLSStream(_ data: Data) -> Bool
public static func looksLikeChannelPlaylist(_ data: Data) -> Bool
public static func looksLikePlaylist(_ data: Data) -> Bool
```

## 书签、播放和历史

`StreamBookmarkService` 的默认构造器和 `.shared` 共用同一份本地变更记录与原有 `stream_bookmarks`。同步读取快照无需切换到主线程。URL 去除首尾空白后相同的书签复用原 ID。

```swift
nonisolated public static let shared: StreamBookmarkService
nonisolated public convenience init()
nonisolated public func currentBookmarksSnapshot() -> [StreamBookmark]
nonisolated public func bookmark(id: String) -> StreamBookmark?
@MainActor @discardableResult public func addOrUpdate(title: String, url: String) async -> StreamBookmark
```

`DirectStreamPlatformIdentity` 提供以下成员。平台标识为 `direct_streams`，显示名为「我的直链」，描述为「自定义直播与视频直链」。

```swift
public static let rawValue: String
public static let liveType: LiveType
public static let displayName: String
public static let platformDescription: String
public static var platform: LiveParseJSPlatform { get }
public static func isDirectStream(_ rawValue: String) -> Bool
public static func isDirectStream(_ liveType: LiveType) -> Bool
```

`LiveModel.directStream(from:)` 使用书签 ID 作为房间和用户标识。分类、房间、搜索、详情、直播状态和播放沿用 `LiveService` 与 `LiveParseJSPlatformManager`。读取播放地址不会改变排序。收到播放器的实际起播事件后再调用 `markPlaybackStarted`。

```swift
// LiveModel
public static func directStream(from bookmark: StreamBookmark) -> LiveModel

// DirectStreamPlatformService
public static let shared: DirectStreamPlatformService
public func originalStreamURL(roomId: String) async -> URL?
public func markPlaybackStarted(roomId: String) async

// HistoryModel
@MainActor public func migrateStandaloneHistoryIfNeeded(
    store: StandaloneHistoryStore = StandaloneHistoryStore(),
    bookmarks: [StreamBookmark] = StreamBookmarkService.shared.currentBookmarksSnapshot()
) async
```

宿主可在历史模型就绪后调用 `await history.migrateStandaloneHistoryIfNeeded()`。已有历史优先，按原规则去重并保留最多 100 条。未匹配的旧记录通过旧历史 ID 只读回放，保留原缓存。即使书签列表为空，仍可通过 `SandboxPluginCatalog.platform(for: room.liveType)` 解析这类历史房间。平台目录仅在存在书签时显示直链入口。

## 能力与同步

`ApplicationCapabilities: Equatable, Sendable` 的构造签名为 `public init(hasInstalledPlugins: Bool, hasPlaylists: Bool, hasDirectStreams: Bool, hasHomeFeed: Bool)`。四个输入均保留为公开只读属性。下面的示例从宿主已有状态构造快照。

```swift
let capabilities = ApplicationCapabilities(
    hasInstalledPlugins: availability.hasAvailablePlugins,
    hasPlaylists: !PlaylistInstanceStore.shared.all().isEmpty,
    hasDirectStreams: !StreamBookmarkService.shared.currentBookmarksSnapshot().isEmpty,
    hasHomeFeed: hasHomeFeed
)
```

目录或首页能力变化时重新计算。监听 `Notification.Name.directStreamsDidChange`（`AngelLive.DirectStreamsDidChange`）与 `.playlistInstancesDidChange` 可覆盖本地编辑和云端合并。

| 只读 Bool 属性 | 含义 |
| --- | --- |
| `hasAnyPlayableSource`、`supportsSearch` | 至少有一个已安装插件、播放列表或直链书签 |
| `supportsPluginAccounts`、`supportsPluginSilentUpdates`、`supportsPluginAPICredentials` | 至少有一个已安装 JS 插件 |
| `supportsCloudPluginRestorePrompt` | 尚无已安装 JS 插件 |

Core 根据 JS 插件安装状态更新 `PlatformAPICredentialHostPolicy.shared.allowsPluginCredentials`，并调用 `PersistentSyncRetryCoordinator.shared.setPluginSyncEnabled(_:)`。直链和播放列表均不会启用插件凭据或插件相关同步重试。局域网导入通过 `LANRoomImport.hasAvailableSources` 判断本地是否已有插件、播放列表或直链书签。

收藏同步可按用户偏好独立启动。三端统一入口调用 `await PlatformAppearanceSyncService.shared.setSyncAvailable(true)`，该调用只影响外观同步，仍遵循用户的同步偏好。直链不声明弹幕、首页、分享解析或点播能力。
