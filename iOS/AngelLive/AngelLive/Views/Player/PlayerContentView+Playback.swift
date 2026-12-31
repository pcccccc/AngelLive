import SwiftUI
import Combine
import AngelLiveCore
import AngelLiveDependencies
import UIKit
import QuartzCore
internal import AVFoundation

extension PlayerContentView {
    var loadingScreen: some View {
        let room = portraitRoomLoadingCovered || isCoveredByEntryLoading ? nil : loadingRoom
        return ZStack {
            if let room {
                let diagnostics = room == viewModel.currentRoom
                    ? PlayerLoadingDiagnostics(viewModel: viewModel, layer: playerCoordinator.playerLayer)
                    : PlayerLoadingDiagnostics()
                PlayerLoadingScreen(
                    room: room, diagnostics: diagnostics,
                    verticalCenter: isVerticalLiveMode ? PlayerLoadingScreen.portraitCenter : PlayerLoadingScreen.detailCenter
                )
                    .ignoresSafeArea(isFullscreen || isVerticalLiveMode ? .container : [], edges: .all)
                    .allowsHitTesting(false)
                    .transition(accessibilityReduceMotion ? .identity : PlayerLoadingScreen.transition)
            }
        }
        .animation(accessibilityReduceMotion || room != nil ? nil : PlayerLoadingScreen.fade, value: room == nil)
    }

    private var loadingRoom: LiveModel? {
        guard isInitialStreamLoading else { return nil }
        return pendingLoadingRoom ?? viewModel.currentRoom
    }

    func configuredPlayerSurface(playURL: URL) -> some View {
        let revision = viewModel.playbackMediaRevision
        return ZStack {
            // KSVideoPlayerView is empty until this task assigns model.url.
            // Keep an independent view mounted so the task can start.
            Color.clear.allowsHitTesting(false)
            playerSurface
        }
            .task(id: "\(revision)_\(viewModel.selectedPlayerKernel.rawValue)") { @MainActor in
                guard !Task.isCancelled, viewModel.playbackMediaRevision == revision,
                      viewModel.currentPlayURL == playURL else { return }
                #if canImport(KSPlayer)
                if playerModel.url == playURL, playerCoordinator.playerLayer?.url == playURL {
                    // A same-URL reopen already replaced the sender on the mounted surface.
                    configureModelIfNeeded(playURL: playURL)
                    bindPlayerCallbacks(playerCoordinator)
                    return
                }
                #endif
                Logger.debug(
                    "[PlayerFlow] player task start, kernel=\(viewModel.selectedPlayerKernel.rawValue)",
                    category: .player
                )
                detectedVideoSize = nil
                #if canImport(KSPlayer)
                // Reset for every URL task before touching the player. The
                // layer can still expose the previous URL while the new one loads.
                if !keepsPortraitLayoutWhileDetecting {
                    resetVideoGeometry()
                }
                detectedVideoSource = nil
                configureModelIfNeeded(playURL: playURL)
                bindPlayerCallbacks(playerCoordinator)
                if usesVerticalPresentation { applyPendingPortraitFraming() }
                detectVideoSizeIfReady(expectedURL: playURL)
                #endif
            }
            .onChange(of: playURL) { _, _ in
                Logger.debug("[PlayerFlow] playURL changed, reset detect states", category: .player)
                // 切换视频时重置为默认 16:9 比例并重新检测
                if !keepsPortraitLayoutWhileDetecting {
                    videoAspectRatio = 16.0 / 9.0
                    isVideoPortrait = false
                    isVerticalLiveMode = usesVerticalPresentation(forPortraitVideo: false)
                }
                #if canImport(KSPlayer)
                detectedVideoSource = nil
                #endif
                detectedVideoSize = nil
                if !keepsPortraitLayoutWhileDetecting {
                    applyVideoFillMode(isVerticalLive: usesVerticalPresentation(forPortraitVideo: false))
                }
                // 新媒体的挂载任务会自动触发重新检测。
            }
    }

    var isInitialStreamLoading: Bool {
        if let pendingLoadingRoom, pendingLoadingRoom != viewModel.currentRoom { return true }
        if viewModel.isLoading { return true }
        guard let playURL = viewModel.currentPlayURL else { return true }
        #if canImport(KSPlayer)
        let layerURL = playerCoordinator.playerLayer?.url
        guard layerURL == playURL else { return true }
        switch playerCoordinator.state {
        case .paused, .playedToTheEnd:
            return false
        default:
            return !viewModel.hasPlaybackProgress(for: layerURL)
        }
        #else
        return false
        #endif
    }

    func activatePlaybackSurface() -> Bool {
        guard let surfaceID = viewModel.playbackSurfaceID else { return false }
        return PlaybackSessionRegistry.shared.activate(surfaceID)
    }

    var controlBridge: PlayerControlBridge {
        PlayerControlBridge(
            isPlaying: viewModel.isPlaying || playerCoordinator.state.isPlaying,
            isBuffering: playerCoordinator.playerLayer?.player.playbackState == .seeking
                || (viewModel.engineState == .buffering && !viewModel.isPlaying
                    && !viewModel.playbackDiagnostics.isClockAdvancing),
            isInitialLoading: isInitialStreamLoading,
            supportsPictureInPicture: playerCoordinator.playerLayer is KSComplexPlayerLayer,
            togglePlayPause: {
                guard activatePlaybackSurface() else { return }
                if viewModel.isPlaying || playerCoordinator.state.isPlaying {
                    playerCoordinator.playerLayer?.pause()
                } else {
                    playerCoordinator.playerLayer?.play()
                }
            },
            refreshPlayback: {
                guard activatePlaybackSurface() else { return }
                viewModel.refreshPlayback()
            },
            togglePictureInPicture: toggleKSPictureInPicture,
            applyScaleMode: { _ in
                applyVideoFillMode(isVerticalLive: usesVerticalPresentation)
            },
            isMaskShow: Binding(
                get: { playerModel.config.isMaskShow },
                set: { playerModel.config.mask(show: $0) }
            ),
            isLocked: Binding(
                get: { playerModel.isLocked },
                set: { playerModel.isLocked = $0 }
            )
        )
    }

    #if canImport(KSPlayer)
    func probePendingVideoSize(on layer: KSPlayerLayer) {
        guard layer === playerCoordinator.playerLayer else { return }
        detectVideoSizeIfReady(expectedURL: layer.url)
    }

    @MainActor
    private func resetVideoGeometry() {
        detectedVideoSize = nil
        videoAspectRatio = 16.0 / 9.0
        isVideoPortrait = false
        isVerticalLiveMode = usesVerticalPresentation(forPortraitVideo: false)
        applyVideoFillMode(isVerticalLive: isVerticalLiveMode)
    }

    /// KSMEPlayer 在媒体未就绪时会以窗口尺寸作为 naturalSize，不能据此决定直播画幅。
    @MainActor
    @discardableResult
    func detectVideoSizeIfReady(expectedURL: URL, framingChanged: Bool = false) -> Bool {
        guard viewModel.currentPlayURL == expectedURL,
              let playerLayer = playerCoordinator.playerLayer,
              playerLayer.url == expectedURL else { return false }

        let source = VideoGeometrySource(revision: viewModel.playbackMediaRevision, player: ObjectIdentifier(playerLayer.player))
        if !framingChanged, detectedVideoSource == source { return true }
        guard let naturalSize = PlayerVideoGeometry.readyNaturalSize(of: playerLayer) else { return false }

        // 已校正旋转的显示尺寸决定画幅；新媒体或新内核必须重新确认。
        let ratio = naturalSize.width / naturalSize.height
        let isPortrait = ratio < 1
        let verticalLayout = usesVerticalPresentation(forPortraitVideo: isPortrait)
        if let mode = portraitContentMode(size: naturalSize, isVerticalLive: verticalLayout) {
            // A replacement player can have the same dimensions and a different content mode.
            applyContentMode(mode, isVerticalLive: verticalLayout)
        } else {
            applyContentMode(preferredContentMode, isVerticalLive: verticalLayout)
        }
        if detectedVideoSource == source, detectedVideoSize == naturalSize { return true }

        withAnimation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.2)) {
            videoAspectRatio = ratio
            isVideoPortrait = isPortrait
            detectedVideoSource = source
            detectedVideoSize = naturalSize
        }
        onEntryVideoSize?(naturalSize)
        Logger.debug("视频画幅已确认: \(naturalSize.width) x \(naturalSize.height), vertical=\(isPortrait)", category: .player)
        return true
    }
    #endif

    @MainActor
    func applyVideoFillMode(isVerticalLive: Bool) {
        let mode = portraitContentMode(size: detectedVideoSize, isVerticalLive: isVerticalLive) ?? preferredContentMode
        applyContentMode(mode, isVerticalLive: isVerticalLive)
    }

    @MainActor
    func applyPendingPortraitFraming() {
        guard !viewModel.isOnDemand else { return }
        if let mode = portraitContentMode(size: nil, isVerticalLive: true) {
            applyContentMode(mode, isVerticalLive: true)
        }
    }

    private func portraitContentMode(size: CGSize?, isVerticalLive: Bool) -> UIView.ContentMode? {
        if viewModel.isOnDemand { return isVerticalLive ? .scaleAspectFill : nil }
        let framing = LivePlaybackVideoFraming.resolve(aspectRatio: size.map { Double($0.width / $0.height) },
                                                      portraitPresentation: isVerticalLive,
                                                      hint: viewModel.currentVideoFraming)
        return framing.map { $0 == .fill ? .scaleAspectFill : .scaleAspectFit }
    }

    private var preferredContentMode: UIView.ContentMode {
        let setting = PlayerSettingModel()
        guard setting.hasUserSetVideoScaleMode else { return .scaleAspectFit }
        switch setting.videoScaleMode {
        case .fit: return .scaleAspectFit
        case .stretch: return .scaleToFill
        case .fill: return .scaleAspectFill
        }
    }

    @MainActor
    private func applyContentMode(_ mode: UIView.ContentMode, isVerticalLive: Bool) {
        let fills = mode == .scaleAspectFill
        let shouldClip = isVerticalLive || fills
        guard let playerLayer = playerCoordinator.playerLayer else { return }
        let contentModeChanged = playerLayer.player.contentMode != mode
        let playerView = playerLayer.player.view
        let clipsChanged = playerView.clipsToBounds != shouldClip
        if contentModeChanged { playerLayer.player.contentMode = mode }
        if clipsChanged { playerView.clipsToBounds = shouldClip }
        if contentModeChanged || clipsChanged { playerView.setNeedsLayout() }
        #if canImport(KSPlayer)
        if playerLayer.subtitleView.contentMode != mode { playerLayer.subtitleView.contentMode = mode }
        updateDanmakuKSPresentation(from: playerLayer)
        #endif
    }

    /// 确保播放器模型只创建一次并与全局 coordinator / options 对齐
    private func configureModelIfNeeded(playURL: URL) {
        // 让模型使用外部的 coordinator 和当前 options
        if playerModel.config !== playerCoordinator {
            playerModel.config = playerCoordinator
        }
        guard let options = viewModel.playerOption else { return }
        playerModel.options = options

        // 仅当 URL 变化时才更新，避免重复创建/重置
        if playerModel.url != playURL {
            playerModel.url = playURL
        }
    }

    #if canImport(KSPlayer)
    @MainActor
    func logForegroundLifecycleSnapshot(event: String) {
        guard let player = playerCoordinator.playerLayer?.player else {
            Logger.debug(
                "[PlayerFlow] lifecycle event=\(event) player=nil intendedPlaying=\(String(describing: wasPlayingBeforeBackground))",
                category: .player
            )
            return
        }

        let info = player.dynamicInfo
        let head = player.currentPlaybackTime
        let buffered = max(0, player.playableTime - head)
        var surface = "view=\(type(of: player.view)) windowAttached=\(player.view.window != nil) hidden=\(player.view.isHidden)"
        if let metalView = player.view as? MetalPlayView,
           let metalLayer = metalView.drawable as? CAMetalLayer {
            surface += " metalDrawableSize=\(metalLayer.drawableSize) " +
                "metalBounds=\(metalLayer.bounds) metalSuperlayerAttached=\(metalLayer.superlayer != nil)"
        }
        Logger.info(
            "[PlayerFlow] lifecycle event=\(event) " +
                "engineState=\(viewModel.engineState) playerState=\(player.playbackState) " +
                "isPlaying=\(player.isPlaying) intendedPlaying=\(String(describing: wasPlayingBeforeBackground)) " +
                "playhead=\(String(format: "%.2f", head)) buffered=\(String(format: "%.2f", buffered))s " +
                "bytes=\(info.bytesRead) net=\(Int64(info.networkSpeed))B/s fps=\(String(format: "%.1f", Double(info.displayFPS))) " +
                "surface=\(surface)",
            category: .player
        )
    }

    // MARK: - Bug2 回前台诊断 watchdog(纯只读现场抓取)

    /// 回前台后做一段有界采样(1/2/3/5s),把 §3 观察矩阵需要的信号
    /// (引擎态 / 是否在播 / playhead 是否推进 / 吞吐是否归零 / 显示帧率)结构化打到
    /// `[PlayerFlow] FG-watch`,末尾自动给一条 A/B/C 判定。真机复现 Bug2 时据此锁方向,
    /// 不必盯 Console 逐条人肉判读。**纯只读,不触碰播放;** 退页/再次进后台会取消。
    ///
    /// 信号全部直接读 player 实例(`dynamicInfo` / `currentPlaybackTime` / `isPlaying`),
    /// 引擎态读 VM 发布的共享 `engineState`。HLS(KSAVPlayer)是协调器无 stall 采样的盲区(F6),
    /// 这里照采,kernel 经类型名识别免去额外 import。
    @MainActor
    func startForegroundDiagnosticWatch() {
        foregroundDiagnosticTask?.cancel()
        guard let player = playerCoordinator.playerLayer?.player else {
            Logger.debug("[PlayerFlow] FG-watch skip: player nil", category: .player)
            return
        }
        let isHLS = String(describing: type(of: player)).contains("KSAVPlayer")
        let bgDuration = lastResignActiveAt.map { Date().timeIntervalSince($0) } ?? -1
        let basePlayhead = player.currentPlaybackTime
        let baseBytes = player.dynamicInfo.bytesRead
        let baseBuffered = max(0, player.playableTime - basePlayhead)
        Logger.info(
            "[PlayerFlow] FG-watch start bg=\(String(format: "%.0f", bgDuration))s " +
            "kernel=\(isHLS ? "KSAV/HLS" : "FFmpeg") state=\(viewModel.engineState) " +
            "playing=\(player.isPlaying) playhead=\(String(format: "%.2f", basePlayhead)) " +
            "buffered=\(String(format: "%.2f", baseBuffered))s " +
            "fps=\(String(format: "%.1f", Double(player.dynamicInfo.displayFPS)))",
            category: .player
        )

        foregroundDiagnosticTask = Task { @MainActor in
            let gaps: [UInt64] = [1, 1, 1, 2]   // 回前台后 1/2/3/5s 各采一次
            var elapsed = 0
            var lastPlayhead = basePlayhead
            var lastBytes = baseBytes
            // 末样信号(取最后一次采样,避开回前台瞬间 fps 抖动);verdict 全据此判。
            var lastFps = Double(player.dynamicInfo.displayFPS)
            var lastBuffered = baseBuffered
            var lastIsPlaying = player.isPlaying
            for gap in gaps {
                try? await Task.sleep(nanoseconds: gap * 1_000_000_000)
                if Task.isCancelled { return }
                guard let p = playerCoordinator.playerLayer?.player else { return }
                elapsed += Int(gap)
                let info = p.dynamicInfo
                let head = p.currentPlaybackTime
                let bytes = info.bytesRead
                let fps = Double(info.displayFPS)
                let buffered = max(0, p.playableTime - head)
                Logger.info(
                    "[PlayerFlow] FG-watch +\(elapsed)s state=\(viewModel.engineState) " +
                    "playing=\(p.isPlaying) Δplayhead=\(String(format: "%+.2f", head - lastPlayhead))s " +
                    "Δbytes=\(bytes - lastBytes) net=\(Int64(info.networkSpeed))B/s " +
                    "fps=\(String(format: "%.1f", fps)) " +
                    "drop=\(info.droppedVideoFrameCount + info.droppedVideoPacketCount) " +
                    "buffered=\(String(format: "%.2f", buffered))s",
                    category: .player
                )

                lastPlayhead = head
                lastBytes = bytes
                lastFps = fps
                lastBuffered = buffered
                lastIsPlaying = p.isPlaying
            }

            // 整窗判定:映射 Bug2 文档 §3。注意 bytesRead/networkSpeed 在 FFmpeg 内核恒为 0
            // (实测健康播放也是 0),故 verdict **不依赖吞吐**,改用 playhead 推进 + 出帧 + 缓冲走势。
            let advanced = (lastPlayhead - basePlayhead) > 0.3   // 音频/时钟推进(playhead 走)
            let fpsLive = lastFps > 0.5                          // 仍在出帧(视频没定格)
            let bufferDrained = lastBuffered < 1.0               // 缓冲耗尽 → 解复用/网络断供
            let state = viewModel.engineState
            let paused: Bool = { if case .paused = state { return true }; return false }()
            let ctx = "playhead\(advanced ? "进" : "停") fps=\(String(format: "%.1f", lastFps)) " +
                "buffered=\(String(format: "%.2f", lastBuffered))s state=\(state) " +
                "intendedPlaying=\(String(describing: wasPlayingBeforeBackground))"

            let verdict: String
            if advanced && fpsLive {
                verdict = "OK 已自行恢复(playhead 推进 + 出帧) | \(ctx)"
            } else if advanced && !fpsLive {
                // A 的典型形态:声音在走(playhead 推进)但画面定格(fps→0)。
                verdict = "A 渲染层 wedged:音频在播但视频定格(playhead 进 / fps≈0)" +
                    " → 补 GPU Frame Capture 查 currentDrawable | \(ctx)"
            } else if paused && !lastIsPlaying && wasPlayingBeforeBackground == true {
                verdict = "C 纯暂停未恢复(进后台前在播,回前台未恢复 play()) → 只补幂等 play(),禁止自动重建 | \(ctx)"
            } else if bufferDrained {
                verdict = "B 管线饿死:playhead 卡 + 缓冲耗尽(网络/解复用断供) → 先查取流/重连证据,禁止自动重建 | \(ctx)"
            } else {
                // playhead 卡死但缓冲仍在 → demuxer 填了缓冲却出不来帧,渲染/时钟 wedge。
                verdict = "A 渲染/时钟 wedged:playhead 卡但缓冲仍在(\(String(format: "%.1f", lastBuffered))s)" +
                    " → 补 GPU Frame Capture 确认 drawable | \(ctx)"
            }
            Logger.warning("[PlayerFlow] FG-watch verdict => \(verdict)", category: .player)
        }
    }
    #endif
}

// MARK: - Video Aspect Ratio Modifier

/// 视频比例修饰器
/// - 所有情况: 填满容器，无比例限制
private struct VideoAspectRatioModifier: ViewModifier {
    let aspectRatio: CGFloat?
    let isIPad: Bool
    let isLandscape: Bool

    func body(content: Content) -> some View {
        // 所有情况都填满容器，不设置 aspectRatio
        content
    }
}
