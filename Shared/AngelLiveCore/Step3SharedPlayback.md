# Step 3A shared playback and diagnostics

Stages 3B, 3C and 3D adopt the same source session in each host. These are Swift declaration excerpts. Function bodies and computed property implementations are omitted. Each host keeps its own engine, presentation, navigation, credentials flow and player controls.

## AngelLiveCore

Import `AngelLiveCore`. Create one `RoomSourceSession` and, when used, one `PlaybackRecoveryCoordinator` per player. Capture the host weakly in stored closures. The default resolution path uses the platform catalog, the shared plugin manager, saved CDN preference and `RoomPlaybackPreparer`. Direct streams and playlists use their host-provided sources.

```swift
@MainActor @Observable
public final class RoomSourceSession {
    public enum LiveReconnectPolicy: Sendable, Equatable {
        case playerManaged
        case applicationManaged
    }

    public struct Configuration {
        public var clearsMediaImmediatelyOnSwitch: Bool
        public var liveReconnectPolicy: LiveReconnectPolicy
        public var defaultPlaybackQuality: DefaultPlaybackQuality
        public var onSourceAssigned: @MainActor (LiveQualityDetail, URL, LiveReconnectPolicy) -> Void
        public var onSourceFailure: @MainActor (LiveModel, any Error) -> Void

        public init(
            clearsMediaImmediatelyOnSwitch: Bool = false,
            liveReconnectPolicy: LiveReconnectPolicy = .playerManaged,
            defaultPlaybackQuality: DefaultPlaybackQuality = PlayerSettingModel().defaultPlaybackQuality,
            onSourceAssigned: @escaping @MainActor (LiveQualityDetail, URL, LiveReconnectPolicy) -> Void = { _, _, _ in },
            onSourceFailure: @escaping @MainActor (LiveModel, any Error) -> Void = { _, _ in }
        )
    }

    public private(set) var currentRoom: LiveModel
    public private(set) var playArgs: [LiveQualityModel]?
    public var currentCDNIndex: Int { get }
    public var currentQualityIndex: Int { get }
    public private(set) var currentPlayURL: URL?
    public private(set) var currentPlayURLTitle = String(localized: "清晰度")
    public private(set) var currentQuality: LiveQualityDetail?
    public private(set) var isLoading = false
    public private(set) var isLiveEnded = false
    public private(set) var playbackError: (any Error)?
    public private(set) var authenticationRecovery: AuthenticationRecoveryRequest?
    public private(set) var lockedQualityNotice: String?
    public private(set) var requestGeneration = UUID()
    public private(set) var selectionGeneration = UUID()
    public var callbackFence: PlaybackCallbackFence { get }

    public typealias ResolvePlayArgs = @MainActor (LiveModel) async throws -> [LiveQualityModel]
    public typealias PrepareQuality = @MainActor (LiveModel, LiveQualityModel, LiveQualityDetail) async throws -> LiveQualityDetail

    public init(
        room: LiveModel,
        configuration: Configuration = .init(),
        recoveryCoordinator: PlaybackRecoveryCoordinator? = nil,
        platformForLiveType: @escaping @MainActor (LiveType) -> LiveParseJSPlatform? = SandboxPluginCatalog.platform(for:),
        resolvePlayArgs: ResolvePlayArgs? = nil,
        prepareQuality: PrepareQuality? = nil,
        markPlaybackStarted: @escaping @MainActor (String) async -> Void = {
            await DirectStreamPlatformService.shared.markPlaybackStarted(roomId: $0)
        }
    )

    public func accepts(_ fence: PlaybackCallbackFence) -> Bool
    @discardableResult
    public func beginInitialLoad() -> Task<Void, Never>?
    @discardableResult
    public func switchRoom(_ room: LiveModel) -> Task<Void, Never>?
    @discardableResult
    public func refreshCurrentRoom(preservingSelection: Bool = true) -> Task<Void, Never>?
    @discardableResult
    public func beginManualRetry() -> Task<Void, Never>?
    @discardableResult
    public func selectQuality(cdnIndex: Int, qualityIndex: Int) -> Task<Void, Never>?
    @discardableResult
    public func applyResolvedPlayArgs(
        _ playArgs: [LiveQualityModel], preferredSelection: (cdn: Int, quality: Int)? = nil
    ) -> Task<Void, Never>?

    public func clearQualityNotice()
    public func markPlaybackStartedIfNeeded() async
    public func reportPlaybackFailure(_ error: any Error, for fence: PlaybackCallbackFence)
    public func cancelActiveRequests()
    public func teardown()
}
```

### Host lifecycle

1. Call `beginInitialLoad()` when the player opens. Transitions begin synchronously. Use `await session.beginInitialLoad()?.value` when the caller needs to wait. A `nil` task means no asynchronous work remains. An assignment may have already completed synchronously.
2. Use `clearsMediaImmediatelyOnSwitch: false` on iOS and macOS. The old room and media stay visible while the replacement resolves. On tvOS use `true` and detach the old media immediately. Keep the existing host reconnect policy.
3. Use `onSourceAssigned` for every assignment, including same-URL reopens. Capture `session.callbackFence` there. Check `session.accepts(fence)` before handling each callback, including progress, completion and recovery actions. Pass the captured fence to `reportPlaybackFailure(_:for:)`. Never read a new fence to validate a delayed event.
4. Call `await session.markPlaybackStartedIfNeeded()` after the accepted clock first advances. Direct-stream history is marked once per room visit, including across quality changes, refreshes and retries.
5. Use `selectQuality(cdnIndex:qualityIndex:)` for taps. Invalid or locked selections preserve playback and its fence. Present `authenticationRecovery` or `lockedQualityNotice` as appropriate, then call `clearQualityNotice()`. After login, refresh the source. For externally resolved choices, pass the preferred indices to `applyResolvedPlayArgs(_:preferredSelection:)`.
6. A fresh load rotates both generations. An accepted selection rotates only the selection generation. A failed staged switch or silent refresh can leave old media active. Use `onSourceFailure` for the attempted room and rebind callbacks to the retained player with the current fence if playback continues. Do the same after cancelling a switch that retains the player.
7. Start the recovery coordinator when the player mounts and forward engine states and eligible finishes. The session supplies stream identity, live status and URL. Use `refreshCurrentRoom(preservingSelection: true)` for automatic source renewal. This preserves the recovery budget on an assigned stream.
8. Wire the error view's Retry action to `beginManualRetry()`. It cancels pending resolution, invalidates both generations, drops stale media, clears terminal and login state, rearms recovery and starts resolution using the preferred indices. Detach the failed engine and build fresh options for the new assignment. Keep the preference even if one retry fails.
9. `cancelActiveRequests()` invalidates pending work. `teardown()` also stops recovery, clears media and permanently ends the session. Release the engine and create a new session on the next presentation.

## AngelLiveDependencies

Import `AngelLiveDependencies` alongside `AngelLiveCore`. Resolve the Core policy through `KSPlayerLiveReconnectPolicy(policy)`. The retry factory creates a new `PlayerOptions` every time. Apply the host's defaults in `configure`. The factory then applies the resolved quality and request options through `KSPlayerSessionConfigurator`. Never carry a failed engine's input handles or options into the next attempt.

```swift
public extension KSPlayerLiveReconnectPolicy {
    init(_ policy: RoomSourceSession.LiveReconnectPolicy)
}

public enum KSPlayerRetryClassifier {
    public enum Classification: Equatable, Sendable {
        case cancelled
        case authenticationRequired
        case streamEnded
        case transientNetworkIO
        case fatalDecode
        case unknown
    }

    public static func classify(_ error: (any Error)?) -> Classification

    @MainActor
    public static func makeRetryOptions(
        quality: LiveQualityDetail,
        fallbackUserAgent: String,
        liveReconnectPolicy: KSPlayerLiveReconnectPolicy,
        configure: (PlayerOptions) -> Void = { _ in }
    ) -> PlayerOptions
}
```

Classify accepted finish events before automatic recovery. Cancellation includes an engine interrupt. A `nil` finish or EOF yields `.streamEnded`. The playback plan determines whether completion is expected. Keep authentication and decoder failures separate from transient network failures. `.unknown` leaves the decision to the host.

### Timeline observation

```swift
@MainActor
@Observable
public final class PlaybackDisplayClock {
    public private(set) var elapsed: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var hasDuration = false

    public init()
    public func update(elapsed: TimeInterval, duration: TimeInterval)
    public func reset()
}

@MainActor
@Observable
public final class PlaybackScrubTransaction {
    public let clock: PlaybackDisplayClock
    public private(set) var previewTime: TimeInterval?
    public private(set) var isScrubbing = false

    public init(clock: PlaybackDisplayClock = PlaybackDisplayClock())
    public var displayTime: TimeInterval { get }
    public func beginScrub(at time: TimeInterval)
    public func updateScrub(to time: TimeInterval)
    public func commitScrub() -> TimeInterval
    public func cancelScrub()
}
```

Keep stable references in the player. Only time-label and timeline views should read `elapsed`, `duration` or `displayTime`. Send accepted ticks to `clock.update` using the current timeline's seconds. Display values round down to whole seconds. `hasDuration` distinguishes a known subsecond duration from an unknown duration.

Share the same clock with the scrub transaction. While dragging, ticks continue updating the clock and `displayTime` reads only the preview. Commit returns a full-precision target clamped to the latest known bounds. Send that target to the engine once. The next accepted tick is authoritative, so guard against pre-seek samples during an asynchronous seek. Cancel reveals the latest sample without seeking. Cancel and reset the clock on source replacement.

## AngelLiveDiagnosticsUI

Add the `AngelLiveDiagnosticsUI` library product from the existing `AngelLiveCore` package to each app target in its host stage. Add `import AngelLiveDiagnosticsUI` to Swift files using the following views, environment property or modifiers. Keep `import AngelLiveCore` for models and services. Diagnostics recording, sanitization, report data and console storage remain in Core. The extension target can continue consuming Core alone.

```swift
public extension EnvironmentValues {
    var supportDiagnosticsEnabled: Bool { get set }
}

public extension View {
    func supportDiagnosticsEnabled(_ enabled: Bool = true) -> some View
    func supportDiagnosticsHost(enabled: Bool) -> some View
}

@MainActor
public struct SupportDiagnosticsView: View {
    public init()
    public var body: some View { get }
}

@available(iOS 17.0, macOS 14.0, tvOS 17.0, *)
public struct DeveloperConsoleView: View {
    public init(onClose: (() -> Void)? = nil)
    public var body: some View { get }
}

@available(iOS 17.0, macOS 14.0, tvOS 17.0, *)
public struct PluginConsoleView: View {
    public init(
        service: PluginConsoleService = .shared,
        usesFullUIEmptyState: Bool = false,
        onClose: (() -> Void)? = nil
    )
    public var body: some View { get }
}

@available(iOS 17.0, macOS 14.0, tvOS 17.0, *)
public struct PlaybackTimelineView: View {
    public init(log: PlaybackEventLog = .shared, onClose: (() -> Void)? = nil)
    public var body: some View { get }
}
```

Keep the existing navigation container and apply `.supportDiagnosticsHost(enabled:)` at the current scene boundary. The modifier supplies the environment flag, records scene transitions and stops recording when disabled. The environment flag defaults to `false`.

| App | Swift files using the moved declarations at the Step 3A base |
| --- | --- |
| iOS | `ContentView`, `DevConsoleOverlay`, `ErrorView`, `LiveRoomNavigationState`, `SettingView`, `PlatformDetailViewController`, `RoomListViewController` |
| macOS | `AngelLiveMacOSApp`, `ContentView`, `ErrorView`, `DevConsoleScene`, `SettingView` |
| tvOS | `ContentView`, `TVUIAuditDemo`, `ErrorView`, `SettingView`, `TVVodDemo` |
