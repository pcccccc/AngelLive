import AppKit
internal import AVFoundation
import SwiftUI
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
#if canImport(KSPlayer)
import KSPlayer
#endif

/// The sleeper checks the latest deadline on waking. Moving the pointer only updates the deadline.
@MainActor
private final class PlayerIdleWait {
    private var deadline = ContinuousClock.now
    private var task: Task<Void, Never>?

    func extend(onIdle: @escaping @MainActor () -> Void) {
        deadline = .now + .seconds(3)
        guard task == nil else { return }
        task = Task {
            while deadline > .now {
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            }
            guard !Task.isCancelled else { return }
            task = nil
            onIdle()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

private struct FullUIPlayerCursor: NSViewRepresentable {
    let keepsVisible: Bool

    func makeNSView(context: Context) -> CursorView { CursorView() }
    func updateNSView(_ view: CursorView, context: Context) { view.keepsVisible = keepsVisible }

    final class CursorView: NSView {
        var keepsVisible = false {
            didSet { if oldValue != keepsVisible { activity() } }
        }
        private let idleWait = PlayerIdleWait()
        private var monitor: Any?
        private var pointerTrackingArea: NSTrackingArea?
        private var didHide = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if window !== newWindow {
                restoreCursor()
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
                NotificationCenter.default.removeObserver(self)
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, monitor == nil else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey(_:)),
                                                   name: NSWindow.didResignKeyNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)),
                                                   name: NSWindow.didBecomeKeyNotification, object: window)
            window.acceptsMouseMovedEvents = true
            monitor = NSEvent.addLocalMonitorForEvents(matching: [
                .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown,
                .leftMouseDragged, .rightMouseDragged, .otherMouseDragged
            ]) { [weak self] event in
                if let self, event.window === self.window { self.activity() }
                return event
            }
            activity()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let pointerTrackingArea { removeTrackingArea(pointerTrackingArea) }
            let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect,
                .mouseEnteredAndExited, .enabledDuringMouseDrag], owner: self, userInfo: nil)
            addTrackingArea(area)
            pointerTrackingArea = area
        }

        override func mouseEntered(with event: NSEvent) { activity() }
        override func mouseExited(with event: NSEvent) { restoreCursor() }

        private func activity() {
            showCursor()
            guard !keepsVisible, window?.isKeyWindow == true else {
                idleWait.cancel()
                return
            }
            idleWait.extend { [weak self] in
                guard let self, !keepsVisible, let window, window.isKeyWindow, window.isVisible,
                      bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)),
                      NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber
                else { return }
                NSCursor.hide()
                didHide = true
            }
        }

        @objc private func windowResignedKey(_ notification: Notification) { restoreCursor() }
        @objc private func windowBecameKey(_ notification: Notification) { activity() }

        private func restoreCursor() {
            idleWait.cancel()
            showCursor()
        }

        private func showCursor() {
            if didHide {
                NSCursor.unhide()
                didHide = false
            }
        }

        isolated deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
            restoreCursor()
        }
    }
}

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

@MainActor
@Observable
final class MacPlayerTimelineClock {
    var currentTime = 0.0
}

struct MacSampledPlayerProgressRow: View {
    let clock: MacPlayerTimelineClock
    let duration: Double
    let seekTarget: Double?
    let isCommitting: Bool
    let isScrubbing: Bool
    let canSeek: Bool
    let updatePosition: @MainActor @Sendable (Double) -> Void
    let onEditingChanged: (Bool) -> Void
    let onCancel: () -> Void
    let seekBy: (Double) -> Void
    var cues: [Double] = []

    var body: some View {
        MacPlayerProgressRow(
            currentTime: isCommitting ? seekTarget ?? clock.currentTime : clock.currentTime,
            duration: duration, position: Binding(get: { seekTarget ?? clock.currentTime }, set: updatePosition),
            isScrubbing: isScrubbing, canSeek: canSeek, onEditingChanged: onEditingChanged,
            onCancel: onCancel, seekBy: seekBy, cues: cues
        )
    }
}

struct MacFullUIRoomControls: View {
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
    @Environment(AppFavoriteModel.self) private var favorites
    @Environment(ToastManager.self) private var toastManager: ToastManager?
    @State private var controlsVisible = true
    @State private var controlsIdleWait = PlayerIdleWait()
    @State private var pointerOverControls = false
    @State private var bottomControlsFrame = CGRect.null
    @State private var panel: Panel?
    @State private var dlnaSession: DLNACastingSession?
    @State private var showStreamer = false
    @State private var showDanmakuIssue = false
    @State private var volumeExpanded = false
    @State private var menusTracking = 0
    @State private var isFullscreen = false
    @State private var isPinned = false
    @State private var isFavoriteLoading = false
    @State private var isFavoriteHovered = false
    @State private var refreshTrigger = 0
    @State private var closeDeadline: ContinuousClock.Instant?
    @State private var playerSettings = PlayerSettingModel()
    @State private var subtitleActivationID = UUID()
    @State private var duration = 0.0
    @State private var timelineClock = MacPlayerTimelineClock()
    @State private var targetTime = 0.0
    @State private var isScrubbing = false
    @State private var resumeAfterScrub = false
    @State private var seekRequestID: UUID?
    @State private var playbackID = UUID()
    @State private var playbackRate: Float = 1
    #if canImport(KSPlayer)
    @State private var seekPreview = SeekPreviewModel()
    #endif

    enum Panel: String, Identifiable {
        case danmaku, subtitles, languages, airPlay, dlna
        var id: Self { self }
    }

    private var room: LiveModel { viewModel.currentRoom }
    private var isFavorite: Bool { favorites.roomList.contains(room) }
    private var inset: CGFloat { MacPlayerChrome.inset }
    private var isOnDemand: Bool {
        #if canImport(KSPlayer)
        viewModel.isOnDemand
        #else
        false
        #endif
    }
    private var canSeek: Bool {
        #if canImport(KSPlayer)
        isOnDemand && duration > 0 && coordinator.playerLayer?.player.seekable == true
        #else
        false
        #endif
    }
    private var chromeVisible: Bool { controlsVisible && !isScrubbing }
    private var holdsControls: Bool {
        panel != nil || showStreamer || showDanmakuIssue || roomSwitcherVisible || showVideoInfo
            || volumeExpanded || menusTracking > 0 || voiceOverEnabled || isScrubbing || seekRequestID != nil
            || (viewModel.displayState == .playing && coordinator.state == .paused)
    }
    private var airPlayPlayer: AVPlayer? {
        #if canImport(KSPlayer)
        guard viewModel.isHLSStream, let source = coordinator.playerLayer?.player as? KSAVPlayer,
              source.player.allowsExternalPlayback else { return nil }
        return source.player
        #else
        return nil
        #endif
    }
    private var canOpenDLNA: Bool {
        dlnaSession?.activeDevice != nil || dlnaSession?.state == .settingURI || viewModel.dlnaCastResource != nil
    }
    private var qualityTitle: String {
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
                VStack {
                    topRow(width: geometry.size.width)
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
                    MacPlayerScrubPreview(position: targetTime, duration: duration, state: seekPreview.state)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                #endif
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
        .background(FullUIPlayerCursor(keepsVisible: holdsControls || pointerOverControls))
        .macPlayerWindowState(window) {
            isFullscreen = window?.styleMask.contains(.fullScreen) == true
            isPinned = window?.level == .floating
        }
        .focusedSceneValue(\.macPlayerCommands, acceptsCommands && panel == nil ? commandActions : nil)
        .macPlayerEscapeKey(isEnabled: acceptsCommands && menusTracking == 0, action: handleEscape)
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
        .onChange(of: viewModel.currentPlayURL) { resetTimeline() }
        .onChange(of: viewModel.danmakuConnectionIssue) {
            if viewModel.danmakuConnectionIssue == nil { showDanmakuIssue = false }
        }
        .onChange(of: viewModel.subtitlePlayback.activationID) {
            if panel == .languages { panel = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            if window?.isKeyWindow == true { menusTracking += 1 }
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
        .task(id: isOnDemand && controlsVisible) {
            guard isOnDemand, controlsVisible else { return }
            await sampleTimeline()
        }
    }

    private var commandActions: MacPlayerCommandActions {
        let canControlPlayback = !roomSwitcherVisible && !showVideoInfo && !showStreamer && !showDanmakuIssue
            && panel == nil && !isScrubbing && seekRequestID == nil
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

    private func topRow(width: CGFloat) -> some View {
        let titleWidth = width * MacPlayerChrome.titleWidthFraction
        return HStack(alignment: .center, spacing: MacPlayerChrome.topControlSpacing) {
            MacPlayerCloseButton(action: closePlayer)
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
            Spacer(minLength: 0)
            MacPlayerGlassGroup {
                if isOnDemand {
                    #if canImport(KSPlayer)
                    if let layer = coordinator.playerLayer { MacPlayerSubtitlesMenu(layer: layer) }
                    #endif
                    settingsMenu
                } else {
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
                    favoriteButton
                    settingsMenu
                }
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
    }

    private func bottomRow(width: CGFloat) -> some View {
        let usableWidth = width - 2 * inset
        let qualityWidth: CGFloat = viewModel.currentRoomPlayArgs?.isEmpty == false ? 114 : 0
        let rightWidth = (viewModel.supportsDanmu ? 88.0 : 44.0) + qualityWidth
        let sliderRoom = usableWidth - rightWidth - 3 * MacPlayerChrome.controlSize - 24
        let includesPercentage = sliderRoom >= 80 + 64
        return HStack(spacing: 12) {
            MacPlayerGlassGroup {
                Button(action: togglePlayback) { macPlayerIcon(viewModel.isPlaying ? "pause.fill" : "play.fill") }
                    .accessibilityLabel(viewModel.isPlaying ? "暂停" : "播放")
                Button {
                    refreshTrigger += 1
                    viewModel.refreshPlayback()
                } label: {
                    KubaiLineIcon(.rotateCw, trigger: refreshTrigger, size: 17, strokeWidth: 2, color: .white)
                        .frame(width: MacPlayerChrome.controlSize, height: MacPlayerChrome.controlSize)
                        .contentShape(Rectangle())
                }
                .onHover { if $0 && !viewModel.isLoading { refreshTrigger += 1 } }
                .accessibilityLabel("刷新")
                .disabled(viewModel.isLoading)
                volumeControl(width: includesPercentage ? 80 : min(80, max(40, sliderRoom)), showsPercentage: includesPercentage)
            }
            .fixedSize()
            Spacer(minLength: 0)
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
        VStack(spacing: 0) {
            if duration > 0 {
                MacSampledPlayerProgressRow(
                    clock: timelineClock, duration: duration,
                    seekTarget: isScrubbing || seekRequestID != nil ? targetTime : nil, isCommitting: seekRequestID != nil,
                    isScrubbing: isScrubbing, canSeek: canSeek && seekRequestID == nil, updatePosition: updateScrub,
                    onEditingChanged: seekEditingChanged, onCancel: cancelScrubbing, seekBy: seekBy
                )
                .padding(.bottom, MacPlayerProgressRow.buttonGap)
                .opacity(controlsVisible ? 1 : 0)
                .animation(chromeAnimation, value: controlsVisible)
            }
            HStack(spacing: 12) {
                MacPlayerGlassGroup {
                    Button(action: togglePlayback) { macPlayerIcon(viewModel.isPlaying ? "pause.fill" : "play.fill") }
                        .accessibilityLabel(viewModel.isPlaying ? "暂停" : "播放")
                    volumeControl(width: 80, showsPercentage: width >= 380)
                }
                .fixedSize()
                Spacer(minLength: 0)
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

    private var favoriteButton: some View {
        Button { Task { await toggleFavorite() } } label: {
            KubaiLineIcon(.heart, isActive: isFavorite, size: 17, strokeWidth: 2,
                          variant: isFavorite ? .fill : .outline,
                          color: isFavorite ? SharedAssets.Colors.appAccent : .white)
                .scaleEffect(isFavoriteHovered && !reduceMotion ? 1.1 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFavoriteHovered)
                .frame(width: MacPlayerChrome.controlSize, height: MacPlayerChrome.controlSize)
                .contentShape(Rectangle())
                .opacity(isFavoriteLoading ? 0.4 : 1)
        }
        .onHover { isFavoriteHovered = $0 }
        .disabled(isFavoriteLoading)
        .accessibilityLabel(isFavorite ? "取消收藏" : "收藏")
        .help(isFavorite ? "取消收藏" : "收藏")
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

    private func qualityMenu(_ lines: [LiveQualityModel]) -> some View {
        Menu {
            lineOptions(lines)
        } label: {
            MacPlayerName(qualityTitle, font: .systemFont(ofSize: 15, weight: .semibold), maximumWidth: 90)
                .padding(.horizontal, 12)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .accessibilityLabel(Text("清晰度，\(qualityTitle)"))
    }

    @ViewBuilder
    private func lineOptions(_ lines: [LiveQualityModel]) -> some View {
        if lines.count == 1, let line = lines.first {
            qualityOptions(line, index: 0, lines: lines)
        } else {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                let title = PlaybackDisplay.lineTitle(for: line, index: index)
                Menu(index == viewModel.currentCdnIndex ? "\(title)（当前）" : title) {
                    qualityOptions(line, index: index, lines: lines)
                }
            }
        }
    }

    private func qualityOptions(_ line: LiveQualityModel, index: Int, lines: [LiveQualityModel]) -> some View {
        ForEach(Array(line.qualitys.enumerated()), id: \.offset) { offset, quality in
            let title = PlaybackDisplay.qualityTitle(quality, in: lines)
            Button {
                viewModel.changePlayUrl(cdnIndex: index, urlIndex: offset, selectionOrigin: .user)
            } label: {
                if RoomPlaybackResolver.isLocked(quality) {
                    Label("\(title)（登录后可用）", systemImage: "lock.fill")
                } else if index == viewModel.currentCdnIndex, offset == viewModel.currentQualityIndex {
                    Label(title, systemImage: "checkmark")
                } else {
                    Text(title)
                }
            }
        }
    }

    private var settingsMenu: some View {
        @Bindable var settings = playerSettings
        return Menu {
            Section("常用") {
                if !isOnDemand, viewModel.supportsDanmu {
                    Button { panel = .danmaku } label: { Label("弹幕", systemImage: "captions.bubble") }
                }
                if !isOnDemand {
                    Menu {
                        LiveSubtitleQuickControls(playback: viewModel.subtitlePlayback) {
                            subtitleActivationID = viewModel.subtitlePlayback.activationID
                            panel = .languages
                        }
                        Button("翻译与字幕设置…") { panel = .subtitles }
                    } label: {
                        Label("字幕与翻译", systemImage: "captions.bubble")
                    }
                }
                MacPlayerSleepTimerMenu(deadline: $closeDeadline)
            }
            if airPlayPlayer != nil || canOpenDLNA {
                Section("投屏") {
                    Menu {
                        if airPlayPlayer != nil {
                            Button("AirPlay 投屏…") { panel = .airPlay }
                        }
                        if canOpenDLNA {
                            Button("DLNA 投屏…") {
                                if dlnaSession == nil { dlnaSession = DLNACastingSession() }
                                panel = .dlna
                            }
                        }
                    } label: {
                        Label("投屏", systemImage: "airplay.video")
                    }
                }
            }
            Section("更多") {
                Menu {
                    if isOnDemand, let lines = viewModel.currentRoomPlayArgs, !lines.isEmpty {
                        Menu("清晰度") { lineOptions(lines) }
                    }
                    Picker("默认画质", selection: $settings.defaultPlaybackQuality) {
                        ForEach(DefaultPlaybackQuality.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                } label: {
                    Label("播放设置", systemImage: "slider.horizontal.3")
                }
                Button { showVideoInfo = true } label: { Label("视频信息", systemImage: "info.circle") }
            }
        } label: { macPlayerIcon("gearshape") }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .accessibilityLabel("播放器设置")
            .help("播放器设置")
    }

    @ViewBuilder
    private func panelContent(_ panel: Panel) -> some View {
        switch panel {
        case .danmaku:
            DanmakuSettingsPanel(viewModel: viewModel, usesFullUI: true)
        case .subtitles:
            NavigationStack {
                TranslationSettingView(usesFullUI: true)
            }
            .macSettingsSheetPresentation()
            .labelStyle(MacTranslationSettingLabelStyle())
            .frame(minWidth: 600, minHeight: 480, idealHeight: 580)
        case .languages:
            LiveSubtitleLanguageSelectionSheet(playback: viewModel.subtitlePlayback, activationID: subtitleActivationID)
                .macSettingsSheetPresentation()
        case .airPlay:
            MacPlayerAirPlaySheet(player: airPlayPlayer)
        case .dlna:
            if let dlnaSession {
                MacDLNADevicePickerSheet(session: dlnaSession, resource: viewModel.dlnaCastResource)
            }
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

    private func sampleTimeline() async {
        #if canImport(KSPlayer)
        while !Task.isCancelled {
            if !isScrubbing, seekRequestID == nil, let player = coordinator.playerLayer?.player {
                let total = player.duration
                let position = player.currentPlaybackTime
                duration = total.isFinite ? max(0, total) : 0
                timelineClock.currentTime = position.isFinite ? min(duration, max(0, position)) : 0
            }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        }
        #endif
    }

    private func resetTimeline() {
        playbackID = UUID()
        seekRequestID = nil
        isScrubbing = false
        duration = 0
        timelineClock.currentTime = 0
        targetTime = 0
        #if canImport(KSPlayer)
        seekPreview.cancel()
        #endif
    }

    private func updateScrub(_ value: Double) {
        guard isScrubbing else { return }
        targetTime = value
        #if canImport(KSPlayer)
        if let url = viewModel.currentPlayURL,
           let selection = RoomPlaybackResolver.selection(
               in: viewModel.currentRoomPlayArgs,
               cdnIndex: viewModel.currentCdnIndex,
               qualityIndex: viewModel.currentQualityIndex
           ) {
            seekPreview.update(id: playbackID, url: url, quality: selection.quality, targetTime: value)
        }
        #endif
    }

    private func seekEditingChanged(_ editing: Bool) {
        #if canImport(KSPlayer)
        guard let layer = coordinator.playerLayer else { return }
        if editing {
            guard canSeek, seekRequestID == nil, !isScrubbing else { return }
            isScrubbing = true
            targetTime = timelineClock.currentTime
            resumeAfterScrub = layer.player.isPlaying
            if resumeAfterScrub { layer.pause() }
        } else {
            guard isScrubbing else { return }
            isScrubbing = false
            seekPreview.endScrubbing()
            commitSeek(targetTime, layer: layer, resume: resumeAfterScrub)
        }
        #endif
    }

    private func seekBy(_ offset: Double) {
        #if canImport(KSPlayer)
        guard canSeek, seekRequestID == nil, !isScrubbing, let layer = coordinator.playerLayer else { return }
        let currentTime = timelineClock.currentTime
        let target = min(duration, max(0, currentTime + offset))
        guard target != currentTime else { return }
        commitSeek(target, layer: layer, resume: layer.player.isPlaying)
        #endif
    }

    private func cancelScrubbing() {
        guard isScrubbing else { return }
        isScrubbing = false
        #if canImport(KSPlayer)
        seekPreview.endScrubbing()
        #endif
        if resumeAfterScrub { coordinator.playerLayer?.play() }
        revealControls()
    }

    #if canImport(KSPlayer)
    private func commitSeek(_ target: Double, layer: KSPlayerLayer, resume: Bool) {
        let requestID = UUID()
        targetTime = target
        revealControls()
        seekRequestID = requestID
        layer.player.seek(time: target) { [weak layer] didSeek in
            guard seekRequestID == requestID else { return }
            seekRequestID = nil
            guard let layer, coordinator.playerLayer === layer else { return }
            if didSeek { timelineClock.currentTime = target }
            else {
                toastManager?.show(icon: "exclamationmark.triangle", message: "未能调整播放进度，请重试", type: .info)
            }
            if resume { layer.play() }
            revealControls()
        }
    }
    #endif

    private func revealControls() {
        if !controlsVisible { controlsVisible = true }
        if holdsControls || pointerOverControls {
            controlsIdleWait.cancel()
        } else {
            controlsIdleWait.extend { controlsVisible = false }
        }
    }

    private func togglePlayback() {
        guard !isScrubbing, seekRequestID == nil else { return }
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

    private func toggleFavorite() async {
        guard !isFavoriteLoading else { return }
        let target = room
        let wasFavorite = isFavorite
        isFavoriteLoading = true
        defer { isFavoriteLoading = false }
        do {
            if wasFavorite { try await favorites.removeFavoriteRoom(room: target) }
            else { try await favorites.addFavorite(room: target) }
            toastManager?.show(
                icon: wasFavorite ? "heart.slash.fill" : "heart.fill",
                message: wasFavorite ? "已取消收藏" : "收藏成功", type: wasFavorite ? .info : .success
            )
        } catch {
            toastManager?.show(
                icon: "xmark.circle.fill",
                message: "收藏操作失败：\(FavoriteService.formatErrorCode(error: error))", type: .error
            )
        }
    }
}
