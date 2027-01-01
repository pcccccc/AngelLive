import AppKit
internal import AVFoundation
import SwiftUI
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
#if canImport(KSPlayer)
import KSPlayer
#endif

private extension View {
    @ViewBuilder
    func playerPopoverBackground(for colorScheme: ColorScheme) -> some View {
        if colorScheme == .light {
            presentationBackground(Color(.sRGB, red: 246 / 255, green: 246 / 255, blue: 248 / 255))
        } else {
            presentationBackground(Color(.sRGB, red: 28 / 255, green: 28 / 255, blue: 30 / 255))
        }
    }
}

struct MacRoomControls: View {
    @Bindable var viewModel: RoomInfoViewModel
    @ObservedObject var coordinator: KSVideoPlayer.Coordinator
    @Binding var volume: Float
    @Binding var isMuted: Bool
    @Binding var showVideoInfo: Bool
    @Binding var roomSwitcherVisible: Bool
    let window: NSWindow?
    let onClose: (() -> Void)?
    let onExitFullscreen: (() -> Bool)?

    @Environment(\.colorScheme) private var hostColorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.macPlayerAcceptsCommands) private var acceptsCommands
    @Environment(ToastManager.self) var toastManager: ToastManager?
    @State private var guideVisible = false
    @State var controlsVisible = true
    @State private var controlsIdleWait = PlayerIdleWait()
    @State private var pointerOverControls = false
    @State private var bottomControlsFrame = CGRect.null
    @State var panel: Panel?
    @State var dlnaSession: DLNACastingSession?
    @State private var showStreamer = false
    @State private var showDanmakuIssue = false
    @State private var volumeExpanded = false
    @State private var menusTracking = 0
    @State private var isFullscreen = false
    @State private var isPinned = false
    @State private var refreshTrigger = 0
    @State var closeDeadline: ContinuousClock.Instant?
    @State var playerSettings = PlayerSettingModel()
    @State var subtitleActivationID = UUID()
    @State var timeline = MacPlayerTimeline()
    @State var activeSeek: TimelineSeek?
    @State var playbackID = UUID()
    @State private var playbackRate: Float = 1
    #if canImport(KSPlayer)
    @State var seekPreview = SeekPreviewModel()
    #endif

    enum Panel: String, Identifiable {
        case danmaku, subtitles, languages, airPlay, dlna
        var id: Self { self }
    }

    struct TimelineSource: Equatable {
        let fence: PlaybackCallbackFence
        let options: ObjectIdentifier
    }

    struct TimelineSeek {
        let id = UUID()
        let source: TimelineSource
        let resume: Bool
    }

    var timelineSource: TimelineSource? {
        guard isOnDemand, let fence = viewModel.assignedFence, let options = viewModel.playerOption else { return nil }
        return TimelineSource(fence: fence, options: ObjectIdentifier(options))
    }

    private var samplingSource: TimelineSource? { controlsVisible ? timelineSource : nil }
    private var room: LiveModel { viewModel.currentRoom }
    var isScrubbing: Bool { timeline.scrub.isScrubbing }
    var seekCommitInFlight: Bool { activeSeek != nil && !isScrubbing }
    private var inset: CGFloat { MacPlayerChrome.inset }
    var isOnDemand: Bool {
        #if canImport(KSPlayer)
        viewModel.isOnDemand
        #else
        false
        #endif
    }
    var canSeek: Bool {
        #if canImport(KSPlayer)
        isOnDemand && timeline.clock.hasDuration && coordinator.playerLayer?.player.seekable == true
        #else
        false
        #endif
    }
    private var chromeVisible: Bool { controlsVisible && !isScrubbing }
    private var holdsControls: Bool {
        panel != nil || showStreamer || showDanmakuIssue || guideVisible || roomSwitcherVisible || showVideoInfo
            || volumeExpanded || menusTracking > 0 || voiceOverEnabled || activeSeek != nil
            || (viewModel.displayState == .playing && coordinator.state == .paused)
    }
    var airPlayPlayer: AVPlayer? {
        #if canImport(KSPlayer)
        guard viewModel.isHLSStream, let source = coordinator.playerLayer?.player as? KSAVPlayer,
              source.player.allowsExternalPlayback else { return nil }
        return source.player
        #else
        return nil
        #endif
    }
    var canOpenDLNA: Bool {
        dlnaSession?.activeDevice != nil || dlnaSession?.state == .settingURI || viewModel.dlnaCastResource != nil
    }
    var qualityTitle: String {
        let title = viewModel.currentPlayQualityString.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? String(localized: "清晰度") : title
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(TapGesture(count: 2).onEnded { toggleFullscreen() }
                        .exclusively(before: TapGesture().onEnded { toggleControls() }))
                    .allowsHitTesting(viewModel.displayState != .error && !roomSwitcherVisible && !showVideoInfo && !isScrubbing)
                    .accessibilityHidden(true)
                if !isFullscreen {
                    WindowDragArea()
                        .frame(height: inset + MacPlayerChrome.controlSize)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .accessibilityHidden(true)
                }
                let usableWidth = max(0, geometry.size.width - 2 * inset)
                VStack {
                    topRow(width: geometry.size.width, usableWidth: usableWidth)
                        .frame(width: usableWidth)
                        .opacity(chromeVisible ? 1 : 0)
                        .animation(chromeAnimation, value: chromeVisible)
                        .allowsHitTesting(chromeVisible)
                        .accessibilityHidden(!chromeVisible)
                    Spacer(minLength: 0)
                    Group {
                        if isOnDemand {
                            onDemandBottom(width: geometry.size.width)
                        } else {
                            bottomRow(width: geometry.size.width)
                                .opacity(chromeVisible ? 1 : 0)
                                .animation(chromeAnimation, value: chromeVisible)
                        }
                    }
                    .frame(width: usableWidth)
                    .onGeometryChange(for: CGRect.self) { [hoverSpace = MacPlayerChrome.hoverSpace] in
                        $0.frame(in: .named(hoverSpace))
                    } action: {
                        bottomControlsFrame = $0
                    }
                }
                .padding(inset)
                .allowsHitTesting(controlsVisible && !roomSwitcherVisible && !showVideoInfo)
                .accessibilityHidden(!controlsVisible || roomSwitcherVisible || showVideoInfo)

                if !viewModel.isPlaying, viewModel.displayState == .playing, coordinator.state == .paused {
                    MacPlayerCenterPlayButton(title: "继续播放", action: togglePlayback)
                        .opacity(chromeVisible ? 1 : 0)
                        .animation(chromeAnimation, value: chromeVisible)
                        .allowsHitTesting(chromeVisible && !roomSwitcherVisible && !showVideoInfo)
                        .accessibilityHidden(!chromeVisible || roomSwitcherVisible || showVideoInfo)
                }

                if !isOnDemand {
                    MacPlayerDanmakuStatus(
                        status: viewModel.danmakuConnectionStatus,
                        controlsVisible: controlsVisible,
                        controlBottomInset: inset
                    )
                }
                #if canImport(KSPlayer)
                if isScrubbing {
                    MacPlayerTimelinePreview(scrub: timeline.scrub, seekPreview: seekPreview)
                }
                #endif
                if guideVisible, let channel = room.playlistChannel {
                    MacPlayerGuideInspector(channel: channel) { guideVisible = false }
                        .id(channel)
                        .foregroundStyle(Color.primary)
                        .environment(\.colorScheme, hostColorScheme)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                        .transition(reduceMotion ? .identity : .move(edge: .trailing))
                }
                if showVideoInfo {
                    MacPlayerVideoInfoDrawer(
                        coordinator: coordinator, qualityTitle: qualityTitle,
                        streamURL: viewModel.currentPlayURL, onClose: { showVideoInfo = false }
                    )
                }
            }
            .coordinateSpace(name: MacPlayerChrome.hoverSpace)
            .onContinuousHover(coordinateSpace: .named(MacPlayerChrome.hoverSpace)) { phase in
                switch phase {
                case .active(let point):
                    let overControls = MacPlayerChrome.isPointerOverControls(
                        point, inset: inset, bottomFrame: bottomControlsFrame
                    )
                    if pointerOverControls != overControls { pointerOverControls = overControls }
                    revealControls()
                case .ended:
                    pointerOverControls = false
                    controlsIdleWait.cancel()
                    if !holdsControls { controlsVisible = false }
                }
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .background(MacPlayerCursor(keepsVisible: holdsControls || pointerOverControls))
        .macPlayerWindowState(window) {
            isFullscreen = window?.styleMask.contains(.fullScreen) == true
            isPinned = window?.level == .floating
        }
        .focusedSceneValue(\.macPlayerCommands, acceptsCommands && panel == nil ? commandActions : nil)
        .macPlayerEscapeKey(isEnabled: acceptsCommands && menusTracking == 0, action: handleEscape)
        .onChange(of: room.playlistChannel) { guideVisible = false }
        .onAppear { revealControls() }
        .onDisappear {
            controlsIdleWait.cancel()
            resetTimeline()
            if let dlnaSession {
                dlnaSession.cancelDiscovery()
                if dlnaSession.state != .stopping,
                   dlnaSession.activeDevice != nil || dlnaSession.state == .settingURI {
                    dlnaSession.stopCasting()
                }
            }
        }
        .onChange(of: holdsControls) { revealControls() }
        .onChange(of: room) { showStreamer = false; showDanmakuIssue = false }
        .onChange(of: timelineSource, timelineSourceChanged)
        .onChange(of: viewModel.danmakuConnectionIssue) {
            if viewModel.danmakuConnectionIssue == nil { showDanmakuIssue = false }
        }
        .onChange(of: viewModel.subtitlePlayback.activationID) {
            if panel == .languages { panel = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            guard window?.isKeyWindow == true else { return }
            menusTracking += 1
            viewModel.revalidateDLNACastResource()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            menusTracking = max(0, menusTracking - 1)
        }
        .sheet(item: $panel) { selection in
            panelContent(selection)
        }
        .task(id: closeDeadline) {
            guard let closeDeadline else { return }
            do { try await Task.sleep(until: closeDeadline, clock: .continuous) } catch { return }
            closePlayer()
        }
        .task(id: samplingSource) { [samplingSource] in
            guard let samplingSource else { return }
            await sampleTimeline(for: samplingSource)
        }
    }

    private var commandActions: MacPlayerCommandActions {
        let canControlPlayback = !guideVisible && !roomSwitcherVisible && !showVideoInfo && !showStreamer && !showDanmakuIssue
            && panel == nil && activeSeek == nil
        let seek: ((Double) -> Void)? = canSeek ? { offset in seekBy(offset) } : nil
        return MacPlayerCommandActions(
            isPlaying: viewModel.isPlaying, isMuted: isMuted, isFullscreen: isFullscreen,
            togglePlayback: togglePlayback, toggleMute: toggleMute, toggleFullscreen: toggleFullscreen,
            changeVolume: { setVolume((isMuted ? 0 : volume) + $0) },
            seek: seek, escape: handleEscape, canControlPlayback: canControlPlayback
        )
    }

    private var chromeAnimation: Animation {
        MacPlayerChrome.visibilityAnimation(reduceMotion: reduceMotion)
    }

    private func topRow(width: CGFloat, usableWidth: CGFloat) -> some View {
        let rightButtonCount = isOnDemand ? 3 : (room.playlistChannel == nil ? 4 : 5)
        let reservedWidth = MacPlayerChrome.controlSize
            + CGFloat(rightButtonCount) * MacPlayerChrome.controlSize
            + 2 * MacPlayerChrome.topControlSpacing
        let availableTitleWidth = max(0, usableWidth - reservedWidth)
        let titleWidth = min(width * MacPlayerChrome.titleWidthFraction, availableTitleWidth)
        let showsTitle = titleWidth >= 56
        return HStack(alignment: .center, spacing: MacPlayerChrome.topControlSpacing) {
            MacPlayerCloseButton(action: closePlayer)
            if showsTitle {
                if isOnDemand {
                    MacPlayerTitle(
                        title: room.roomTitle.isEmpty ? room.userName.orDash : room.roomTitle,
                        maximumWidth: titleWidth
                    )
                } else {
                    Button { showStreamer = true } label: {
                        MacPlayerName(
                            room.userName.orDash, font: .systemFont(ofSize: 13, weight: .semibold),
                            maximumWidth: max(0, titleWidth - 2 * MacPlayerChrome.titleHorizontalPadding)
                        )
                        .macPlayerTitleCapsule(interactive: true)
                    }
                    .buttonStyle(.plain)
                    .help("查看主播信息")
                    .popover(isPresented: $showStreamer, arrowEdge: .bottom) {
                        StreamerInfoPopover(room: room)
                            .playerPopoverBackground(for: hostColorScheme)
                            .foregroundStyle(Color.primary)
                            .environment(\.colorScheme, hostColorScheme)
                    }
                }
            }
            Spacer(minLength: 0)
            MacPlayerGlassGroup {
                if isOnDemand {
                    #if canImport(KSPlayer)
                    if let layer = coordinator.playerLayer { MacPlayerSubtitlesMenu(layer: layer) }
                    #endif
                    settingsMenu
                } else {
                    if room.playlistChannel != nil {
                        Button {
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) { guideVisible.toggle() }
                        } label: { macPlayerIcon("calendar.badge.clock") }
                        .keyboardShortcut("i", modifiers: [.control, .command])
                        .accessibilityLabel(guideVisible ? "收起节目单" : "节目单")
                        .help("节目单")
                    }
                    Button { roomSwitcherVisible = true } label: { macPlayerIcon("rectangle.stack") }
                        .accessibilityLabel("快速换台")
                        .help("快速换台")
                }
                Button {
                    guard let window else { return }
                    isPinned.toggle()
                    window.level = isPinned ? .floating : .normal
                } label: { macPlayerIcon(isPinned ? "pin.fill" : "pin") }
                    .accessibilityLabel(isPinned ? "取消置顶" : "置顶")
                    .help(isPinned ? "取消置顶" : "置顶")
                if !isOnDemand {
                    MacRoomFavoriteButton(viewModel: viewModel)
                    settingsMenu
                }
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
    }

    private func bottomRow(width: CGFloat) -> some View {
        let usableWidth = width - 2 * inset
        let showsPercentage = usableWidth >= 400
        let sliderWidth: CGFloat = min(80, max(40, usableWidth - 200))
        let expandedWidth = sliderWidth + (showsPercentage ? 64 : 12)
        return MacPlayerControlGroupsLayout(
            additionalLeadingWidth: volumeExpanded ? 0 : expandedWidth
        ) {
            MacPlayerGlassGroup {
                Button(action: togglePlayback) { macPlayerIcon(viewModel.isPlaying ? "pause.fill" : "play.fill") }
                    .accessibilityLabel(viewModel.isPlaying ? "暂停" : "播放")
                Button {
                    refreshTrigger += 1
                    viewModel.refreshPlayback()
                } label: {
                    macPlayerLineIcon { size, strokeWidth in
                        KubaiLineIcon(.sync, trigger: refreshTrigger, size: size, strokeWidth: strokeWidth, color: .white)
                    }
                }
                .onHover { if $0 && !viewModel.isLoading { refreshTrigger += 1 } }
                .accessibilityLabel("刷新")
                .disabled(viewModel.isLoading)
                volumeControl(width: sliderWidth, showsPercentage: showsPercentage)
            }
            .fixedSize()
            MacPlayerGlassGroup {
                if viewModel.supportsDanmu { danmakuButton }
                if let lines = viewModel.currentRoomPlayArgs, !lines.isEmpty { qualityMenu(lines) }
                fullscreenButton
            }
            .fixedSize()
        }
        .buttonStyle(.plain)
    }

    private func onDemandBottom(width: CGFloat) -> some View {
        let usableWidth = width - 2 * inset
        let showsPercentage = usableWidth >= 400
        let sliderWidth: CGFloat = min(80, max(40, usableWidth - 200))
        let expandedWidth = sliderWidth + (showsPercentage ? 64 : 12)
        return VStack(spacing: 0) {
            if timeline.clock.hasDuration {
                MacSampledPlayerProgressRow(
                    timeline: timeline, canSeek: canSeek && !seekCommitInFlight, updatePosition: updateScrub,
                    onEditingChanged: seekEditingChanged, onCancel: cancelScrubbing, seekBy: seekBy
                )
                .padding(.bottom, MacPlayerProgressRow.buttonGap)
                .opacity(controlsVisible ? 1 : 0)
                .animation(chromeAnimation, value: controlsVisible)
            }
            MacPlayerControlGroupsLayout(
                additionalLeadingWidth: volumeExpanded ? 0 : expandedWidth
            ) {
                MacPlayerGlassGroup {
                    Button(action: togglePlayback) { macPlayerIcon(viewModel.isPlaying ? "pause.fill" : "play.fill") }
                        .accessibilityLabel(viewModel.isPlaying ? "暂停" : "播放")
                    volumeControl(width: sliderWidth, showsPercentage: showsPercentage)
                }
                .fixedSize()
                MacPlayerGlassGroup {
                    MacPlayerRateMenu(rate: $playbackRate)
                    fullscreenButton
                }
                .fixedSize()
            }
            .buttonStyle(.plain)
            .opacity(chromeVisible ? 1 : 0)
            .animation(chromeAnimation, value: chromeVisible)
            .allowsHitTesting(chromeVisible)
            .accessibilityHidden(!chromeVisible)
        }
        .onChange(of: playbackRate) { coordinator.playerLayer?.player.playbackRate = playbackRate }
        .onChange(of: coordinator.state) {
            if coordinator.state == .readyToPlay { coordinator.playerLayer?.player.playbackRate = playbackRate }
        }
    }

    private func volumeControl(width: CGFloat, showsPercentage: Bool) -> some View {
        MacPlayerVolumeControl(
            volume: Binding(get: { isMuted ? 0 : volume }, set: setVolume),
            isMuted: isMuted, sliderWidth: width, showsPercentage: showsPercentage,
            toggleMute: toggleMute, onExpansionChanged: { volumeExpanded = $0 }
        )
    }

    private var fullscreenButton: some View {
        Button(action: toggleFullscreen) {
            macPlayerIcon(isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
        }
        .accessibilityLabel(isFullscreen ? "退出全屏" : "进入全屏")
    }

    private var danmakuButton: some View {
        Button {
            if viewModel.danmakuConnectionIssue != nil { showDanmakuIssue = true }
            else { viewModel.toggleDanmuDisplay() }
        } label: {
            macPlayerIcon(viewModel.danmuSettings.showDanmu ? "captions.bubble.fill" : "captions.bubble")
                .overlay(alignment: .topTrailing) {
                    if viewModel.danmakuConnectionIssue != nil {
                        Circle().fill(.orange).frame(width: 5, height: 5).padding(9)
                    }
                }
        }
        .accessibilityLabel(viewModel.danmakuConnectionIssue == nil
            ? (viewModel.danmuSettings.showDanmu ? "隐藏弹幕" : "显示弹幕") : "弹幕连接状态")
        .popover(isPresented: $showDanmakuIssue) {
            VStack(alignment: .leading, spacing: 12) {
                Text("弹幕连接状态")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(viewModel.danmakuConnectionIssue ?? "")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button(viewModel.danmuSettings.showDanmu ? "隐藏弹幕" : "显示弹幕") {
                        showDanmakuIssue = false
                        viewModel.toggleDanmuDisplay()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }
            }
            .padding(16)
            .frame(width: 280)
            .playerPopoverBackground(for: hostColorScheme)
            .foregroundStyle(Color.primary)
            .environment(\.colorScheme, hostColorScheme)
        }
    }

    private func toggleControls() {
        guard !holdsControls else { return }
        if controlsVisible {
            controlsIdleWait.cancel()
            controlsVisible = false
        } else {
            revealControls()
        }
    }

    func revealControls() {
        if !controlsVisible { controlsVisible = true }
        if holdsControls || pointerOverControls {
            controlsIdleWait.cancel()
        } else {
            controlsIdleWait.extend { controlsVisible = false }
        }
    }

    private func togglePlayback() {
        guard activeSeek == nil else { return }
        if viewModel.isPlaying { coordinator.playerLayer?.pause() }
        else { coordinator.playerLayer?.play() }
        revealControls()
    }

    private func toggleFullscreen() {
        window?.toggleFullScreen(nil)
        revealControls()
    }

    private func handleEscape() {
        if panel != nil { panel = nil }
        else if showStreamer { showStreamer = false }
        else if showDanmakuIssue { showDanmakuIssue = false }
        else if guideVisible { guideVisible = false }
        else if roomSwitcherVisible { roomSwitcherVisible = false }
        else if showVideoInfo { showVideoInfo = false }
        else if isScrubbing { cancelScrubbing() }
        else if onExitFullscreen?() == true { return }
        else if isFullscreen { toggleFullscreen() }
        else { closePlayer() }
    }

    private func setVolume(_ value: Float) {
        volume = min(1, max(0, value))
        if volume > 0 { isMuted = false }
        applyVolume()
    }

    private func toggleMute() {
        isMuted.toggle()
        if !isMuted && volume == 0 { volume = 1 }
        applyVolume()
    }

    private func applyVolume() {
        coordinator.playerLayer?.player.isMuted = isMuted
        coordinator.playerLayer?.player.playbackVolume = volume
        revealControls()
    }

    private func closePlayer() {
        if let onClose { onClose() } else { dismiss() }
    }
}
