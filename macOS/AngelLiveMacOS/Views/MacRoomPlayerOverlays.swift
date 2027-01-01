import SwiftUI
import Observation
import AngelLiveCore
import AngelLiveDependencies
import Combine
import AppKit
import SharedAssets

struct MacRoomNavigationTitle: ViewModifier {
    let room: LiveModel

    func body(content: Content) -> some View {
        content.navigationTitle(room.macDisplayTitle)
            .roomTitleTranslationTask(room.roomTitle, enabled: !room.isHostProvided)
    }
}

struct MacDanmakuAvoidanceOverlay: View {
    var overlay: DanmuView
    @ObservedObject var coordinator: KSVideoPlayer.Coordinator
    let viewModel: RoomInfoViewModel
    let roomID: String
    let playbackURL: URL?
    let showsVideo: Bool
    let window: NSWindow?
    let containerSize: CGSize
    let overlayRect: CGRect
    @Environment(\.macPlayerAcceptsCommands) private var acceptsCommands
    private var avoidanceMode: DanmakuAvoidanceMode { viewModel.danmuSettings.avoidanceMode }
    @State private var avoidance = DanmakuSmartAvoidanceController()
    @State private var windowIsOnScreen = false
    @State private var windowIsKey = false
    @State private var applicationIsActive = false
    @State private var windowHasSheet = false

    private var playerLayer: KSPlayerLayer? {
        guard let playbackURL, let layer = coordinator.playerLayer else { return nil }
        #if canImport(KSPlayer)
        guard layer.url == playbackURL else { return nil }
        #endif
        return layer
    }

    private var input: DanmakuAvoidanceInput? {
        guard avoidanceMode != .off, windowIsOnScreen, showsVideo,
              let player = playerLayer?.player, player.isPlaying else { return nil }
        let canSampleVision = applicationIsActive && windowIsKey && NSApp.keyWindow === window
            && window?.screen === NSScreen.screens.first
            && !windowHasSheet && window?.attachedSheet == nil && acceptsCommands
        let mode: DanmakuAvoidanceMode = avoidanceMode == .personPriority && !canSampleVision
            ? .centerClearance : avoidanceMode
        let displayMode: DanmakuVideoDisplayMode
        #if canImport(KSPlayer)
        switch player.contentMode {
        case .scaleAspectFill: displayMode = .fill
        case .scaleToFill: displayMode = .stretch
        default: displayMode = .fit
        }
        #else
        displayMode = .fit
        #endif
        return DanmakuAvoidanceInput(
            mode: mode,
            showDanmu: true,
            isActivelyLocallyVisible: true,
            mediaID: playbackURL.map { "\(roomID)/\($0.absoluteString)" },
            videoSize: viewModel.videoNaturalSize ?? player.naturalSize,
            containerSize: containerSize,
            displayMode: displayMode
        )
    }

    var body: some View {
        let configuration = input
        var overlay = overlay
        if let configuration {
            overlay.protectedZones = DanmakuVideoGeometry.convertVideoZones(
                avoidance.zones(for: configuration),
                danmakuRectInPlayer: overlayRect
            )
        }
        return overlay
            .onChange(of: avoidanceMode, initial: true) { updateWindowActivity() }
            .onChange(of: window) { updateWindowActivity() }
            .onReceive(windowActivityNotifications) { notification in
                if let eventWindow = notification.object as? NSWindow, eventWindow !== window { return }
                updateWindowActivity(for: notification.name)
            }
            // The input includes the decoded natural size, video mode and container geometry.
            .onChange(of: configuration, initial: true) { syncAvoidance() }
            .onChange(of: configuration == nil ? nil : playerLayer.map(ObjectIdentifier.init)) {
                syncAvoidance()
            }
            .onChange(of: coordinator.state) {
                guard avoidanceMode != .off, windowIsOnScreen else { return }
                syncAvoidance()
            }
            .onDisappear { stopAvoidance() }
    }

    private var windowActivityNotifications: Publishers.MergeMany<NotificationCenter.Publisher> {
        guard avoidanceMode != .off, let window else { return Publishers.MergeMany([]) }
        let center = NotificationCenter.default
        let windowNames: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didChangeScreenNotification,
            NSWindow.willMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.willCloseNotification,
            NSWindow.willBeginSheetNotification,
            NSWindow.didEndSheetNotification,
        ]
        return Publishers.MergeMany(
            windowNames.map { center.publisher(for: $0, object: window) } + [
                center.publisher(for: NSApplication.didBecomeActiveNotification, object: NSApp),
                center.publisher(for: NSApplication.willResignActiveNotification, object: NSApp),
                center.publisher(for: NSApplication.didChangeScreenParametersNotification, object: NSApp),
            ]
        )
    }

    private func updateWindowActivity(for notification: Notification.Name? = nil) {
        guard avoidanceMode != .off else {
            stopAvoidance()
            return
        }
        switch notification {
        case NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification:
            stopAvoidance()
            return
        case NSWindow.willBeginSheetNotification:
            windowHasSheet = true
        case NSWindow.didEndSheetNotification:
            windowHasSheet = false
        case NSApplication.willResignActiveNotification:
            applicationIsActive = false
        case NSApplication.didBecomeActiveNotification:
            applicationIsActive = true
        case nil:
            applicationIsActive = NSApp.isActive
            windowHasSheet = window?.attachedSheet != nil
        default:
            break
        }
        windowIsOnScreen = window?.isVisible == true && window?.isMiniaturized == false
            && window?.occlusionState.contains(.visible) == true
        windowIsKey = notification != NSWindow.didResignKeyNotification && window?.isKeyWindow == true
        syncAvoidance()
    }

    private func syncAvoidance() {
        guard let input else {
            MacDanmakuVisionBudget.release(avoidance)
            avoidance.stop()
            return
        }
        if input.mode == .personPriority {
            MacDanmakuVisionBudget.acquire(avoidance, with: input, layer: playerLayer)
        } else {
            MacDanmakuVisionBudget.release(avoidance)
        }
        avoidance.update(input, playerLayer: playerLayer)
    }

    private func stopAvoidance() {
        windowIsOnScreen = false
        MacDanmakuVisionBudget.release(avoidance)
        avoidance.stop()
    }
}

@MainActor
private enum MacDanmakuVisionBudget {
    private static weak var owner: DanmakuSmartAvoidanceController?
    private static weak var ownerLayer: KSPlayerLayer?
    private static var centerFallback: DanmakuAvoidanceInput?

    static func acquire(_ controller: DanmakuSmartAvoidanceController, with input: DanmakuAvoidanceInput,
                        layer: KSPlayerLayer?) {
        // AppKit identifies the key window. Handoff also stops the previous sampler
        // synchronously if SwiftUI delivers the two surfaces' updates out of order.
        if let previous = owner, previous !== controller, let centerFallback {
            previous.update(centerFallback, playerLayer: ownerLayer)
        }
        owner = controller
        ownerLayer = layer
        centerFallback = DanmakuAvoidanceInput(
            mode: .centerClearance, showDanmu: input.showDanmu,
            isActivelyLocallyVisible: input.isActivelyLocallyVisible,
            mediaID: input.mediaID, videoSize: input.videoSize,
            containerSize: input.containerSize, displayMode: input.displayMode
        )
    }

    static func release(_ controller: DanmakuSmartAvoidanceController) {
        guard owner === controller else { return }
        owner = nil
        ownerLayer = nil
        centerFallback = nil
    }
}

// MARK: - 直播加载指示

/// macOS 直播流加载层:细圆弧 + 数字/单位分体网速,无背景片,贴在视频画面上。
/// 网速订阅 KSPlayer 自带的 `DynamicInfo.networkSpeed`(@Published)。
struct MacStreamLoadingOverlay: View {
    let dynamicInfo: DynamicInfo?
    let stage: PlaybackStartupStage

    var body: some View {
        VStack(spacing: 14) {
            ArcSpinner(size: 34, lineWidth: 1.5).tint(.white)
            VStack(spacing: 6) {
                Text(stage.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                if let info = dynamicInfo {
                    MacStreamSpeedText(info: info)
                }
            }
        }
        .padding(.horizontal, 20)
        .shadow(color: .black.opacity(0.45), radius: 8, x: 0, y: 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(stage.title)
    }
}

private struct MacStreamSpeedText: View {
    @ObservedObject var info: DynamicInfo

    var body: some View {
        if info.networkSpeed > 0 {
            let (value, unit) = SpeedFormatter.split(bytesPerSecond: Int64(info.networkSpeed))
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(size: 22, weight: .light, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.25), value: value)
                Text(unit)
                    .font(.system(size: 11, weight: .medium))
                    .tracking(0.5)
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
    }
}

struct MacPlayerRecoveryNoticeBanner: View {
    let notice: PlaybackRecoveryNotice

    var body: some View {
        Text(notice.title)
            .font(.body.weight(.medium))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: 420)
            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityLabel(notice.title)
    }
}

struct PlayerWindowReferenceView: NSViewRepresentable {
    @Binding var window: NSWindow?

    func makeNSView(context: Context) -> WindowReferenceView {
        WindowReferenceView(window: $window)
    }

    func updateNSView(_ nsView: WindowReferenceView, context: Context) {}
}

final class WindowReferenceView: NSView {
    @Binding var windowBinding: NSWindow?

    init(window: Binding<NSWindow?>) {
        _windowBinding = window
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowBinding = self.window
    }
}

// MARK: - 共享组件

/// 网速格式化:返回 (数字, 单位) 拆分,以便分别排版。
enum SpeedFormatter {
    static func split(bytesPerSecond: Int64) -> (value: String, unit: String) {
        let bps = max(bytesPerSecond, 0)
        let kb = Double(bps) / 1024.0
        if kb < 1024 {
            return (String(format: "%.0f", kb), "KB/s")
        }
        return (String(format: "%.1f", kb / 1024.0), "MB/s")
    }
}

#Preview {
    RoomPlayerView(room: LiveModel(
        userName: "测试主播",
        roomTitle: "测试直播间",
        roomCover: "",
        userHeadImg: "",
        liveType: .placeholder,
        liveState: "live",
        userId: "",
        roomId: "preview-room",
        liveWatchedCount: "1.2万"
    ))
    .frame(width: 800, height: 600)
}
