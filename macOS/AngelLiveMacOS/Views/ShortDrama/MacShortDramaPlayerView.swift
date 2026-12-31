#if canImport(KSPlayer)
import SwiftUI
import Observation
import AngelLiveCore
import AngelLiveDependencies
import KSPlayer
import KSPlayerUI
import AppKit
import SharedAssets
internal import AVFoundation

/// Desktop controls follow the existing player; episode resolution is shared with the other hosts.
struct MacShortDramaPlayerView: View {
    let room: LiveModel
    @Environment(AppFavoriteModel.self) var favorites
    let onClose: (@MainActor () -> Void)?
    let onExitFullscreen: (@MainActor () -> Bool)?
    @Environment(\.macPlayerWindowAspectController) private var windowAspectController
    @State private(set) var model: ShortDramaPlaybackModel
    @State private var controller = KSShortDramaPlayerController()
    @StateObject private var playbackSession = KSPlayerPlaybackSession(role: .primary, supportedGlobalCapabilities: [.audioFocus])
    @State private(set) var playerWindow: NSWindow?
    @State private(set) var isPlaying = false
    @State private(set) var isReady = false
    @State private var timeline = MacPlayerTimeline()
    @State private(set) var timelineStatus = TimelineStatus.unavailable
    @State private var controlsIdleWait = PlayerIdleWait()
    @State private var seek: (id: UUID, resume: Bool)?
    @State private var seekTask: Task<Void, Never>?
    @State private var seekPreview = SeekPreviewModel()
    @State private var feedbackToast: ToastMessage?
    @State private var feedbackTask: Task<Void, Never>?
    @State private var playbackRate: Float = 1
    @State var volume: Float = 1
    @State private(set) var showsEpisodes = false
    @State private var resumeAfterPanel = false
    @State private var operation: Task<Void, Never>?
    @State private var panelHoldTask: Task<Void, Never>?
    @State private var isLeaving = false
    @State private var sleepActivity: NSObjectProtocol?
    @State private var controlsRevealed = true
    @State private var volumeExpanded = false
    @State private(set) var isFullscreen = false
    @State var isPinned = false
    @State var showVideoInfo = false
    @State var showAirPlay = false
    @State private(set) var closeDeadline: ContinuousClock.Instant?
    @State var preMuteVolume: Float = 1
    @State private var menuTrackingCount = 0
    @State private var pointerOverControls = false
    @State private var bottomControlsFrame = CGRect.null
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.dismiss) var dismiss
    @Environment(\.macPlayerAcceptsCommands) private var acceptsCommands
    @Environment(\.scenePhase) private var scenePhase

    init(room: LiveModel, onClose: (@MainActor () -> Void)? = nil, onExitFullscreen: (@MainActor () -> Bool)? = nil) {
        self.room = room
        self.onClose = onClose
        self.onExitFullscreen = onExitFullscreen
        _model = State(initialValue: ShortDramaPlaybackModel(room: room))
    }

    private var isSeekable: Bool { controller.isSeekable(for: model.playback?.id) }
    var isSeeking: Bool { seek != nil }
    var isScrubbing: Bool { timeline.scrub.isScrubbing }
    private var seekCommitInFlight: Bool { isSeeking && !isScrubbing }
    private var inset: CGFloat { MacPlayerChrome.inset }
    private var chromeVisible: Bool { controlsVisible && !isScrubbing }
    var playerLayer: KSPlayerLayer? { controller.coordinator?.playerLayer }

    private var isPaused: Bool { isReady && playerLayer?.state == .paused }

    private var controlsHeld: Bool {
        !isReady || model.isLoading || model.errorMessage != nil || model.hasFinished
            || isSeeking || volumeExpanded || showsEpisodes || showVideoInfo || showAirPlay
            || menuTrackingCount > 0 || voiceOverEnabled || isPaused
    }
    private var controlsVisible: Bool { controlsRevealed || controlsHeld }

    enum TimelineStatus { case unavailable, readOnly, seekable }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.ignoresSafeArea()
                if let playback = model.playback {
                    MacShortDramaPlayerSurface(
                        playback: playback, playbackRate: playbackRate, volume: volume,
                        desiredPlayback: controller.wantsPlayback,
                        model: model, controller: controller, playbackSession: playbackSession,
                        onReady: playbackReady,
                        onPlayingChanged: { id, playing in
                            guard model.playback?.id == id, !isLeaving else { return }
                            isPlaying = playing
                        }
                    )
                    .id(playback.id)
                }
                // This layer owns only uncovered video clicks and pointer activity.
                // Controls and the existing top window-drag strip receive their own events.
                MacShortDramaInteractionArea(onActivity: revealControls, onClick: videoClicked)
                    .allowsHitTesting(!showsEpisodes && !showVideoInfo && !isScrubbing)
                    .accessibilityHidden(true)
                if !isFullscreen {
                    WindowDragArea()
                        .frame(height: inset + MacPlayerChrome.controlSize)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(!showsEpisodes && !showVideoInfo && !isScrubbing)
                        .accessibilityHidden(true)
                }
                VStack {
                    topControls(width: geometry.size.width)
                        .opacity(chromeVisible ? 1 : 0)
                        .animation(chromeAnimation, value: chromeVisible)
                        .allowsHitTesting(chromeVisible)
                        .accessibilityHidden(!chromeVisible)
                    Spacer(minLength: 16)
                    bottomControls(availableWidth: geometry.size.width - 2 * inset)
                        .onGeometryChange(for: CGRect.self) { [hoverSpace = MacPlayerChrome.hoverSpace] in
                            $0.frame(in: .named(hoverSpace))
                        } action: {
                            bottomControlsFrame = $0
                        }
                }
                .padding(inset)
                .allowsHitTesting(controlsVisible && !showsEpisodes && !showVideoInfo)
                .accessibilityHidden(showsEpisodes || showVideoInfo || !controlsVisible)
                statusContent
                    .padding(.horizontal, inset)
                    .opacity(chromeVisible ? 1 : 0)
                    .animation(chromeAnimation, value: chromeVisible)
                    .allowsHitTesting(chromeVisible && !showsEpisodes && !showVideoInfo)
                    .accessibilityHidden(showsEpisodes || showVideoInfo || !chromeVisible)
                if isScrubbing {
                    MacPlayerTimelinePreview(scrub: timeline.scrub, seekPreview: seekPreview)
                }
                if showsEpisodes {
                    episodeOverlay(size: geometry.size)
                }
                if showVideoInfo, let coordinator = controller.coordinator {
                    MacPlayerVideoInfoDrawer(
                        coordinator: coordinator, qualityTitle: model.playback?.quality.title,
                        streamURL: model.playback?.url, onClose: { showVideoInfo = false }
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
                    guard pointerOverControls else { return }
                    pointerOverControls = false
                    revealControls()
                }
            }
        }
        .background(PlayerWindowReferenceView(window: $playerWindow))
        .background(MacPlayerCursor(keepsVisible: controlsHeld || pointerOverControls))
        .macPlayerWindowState(playerWindow) {
            isFullscreen = playerWindow?.styleMask.contains(.fullScreen) == true
            isPinned = playerWindow?.level == .floating
        }
        .environment(\.colorScheme, .dark)
        .navigationTitle(title)
        .toolbar(.hidden, for: .windowToolbar)
        .ignoresSafeArea()
        .task {
            isLeaving = false
            windowAspectController?.setPlaybackActive(true)
            await model.load()
        }
        .task(id: closeDeadline) {
            guard let closeDeadline else { return }
            do { try await Task.sleep(until: closeDeadline, clock: .continuous) } catch { return }
            closePlayer()
        }
        .task(id: model.playback?.id) {
            guard let id = model.playback?.id else { return }
            await samplePlayback(id: id)
        }
        .onChange(of: model.playback?.id) { _, _ in
            windowAspectController?.resetForMediaChange()
            seekTask?.cancel()
            seekTask = nil
            seekPreview.cancel()
            seek = nil
            isReady = false
            isPlaying = false
            timeline.reset()
            timelineStatus = .unavailable
            // Preparation must not overwrite a pause restored when an episode panel closes.
            if showsEpisodes || isLeaving { controller.setDesiredPlayback(false) }
        }
        .onChange(of: isPlaying) { _, playing in
            updateSleepActivity(playing)
            revealControls()
        }
        .onChange(of: controlsHeld) { _, _ in revealControls() }
        .onChange(of: controller.wantsPlayback) { _, wantsPlayback in
            if !wantsPlayback { persistCurrentProgress() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { persistCurrentProgress() }
        }
        .onChange(of: model.progressWarning) { _, message in
            if let message { showFeedback(message) }
        }
        .overlay(alignment: .top) {
            if let toast = feedbackToast {
                ToastView(toast: toast).padding(.top, 48)
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.7), value: feedbackToast)
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            guard playerWindow?.isKeyWindow == true else { return }
            menuTrackingCount += 1
            revealControls()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            menuTrackingCount = max(0, menuTrackingCount - 1)
            revealControls()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            guard let window = notification.object as? NSWindow, window === playerWindow else { return }
            cleanup()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            persistCurrentProgress()
        }
        .onDisappear { cleanup() }
        .sheet(isPresented: $showAirPlay) {
            MacPlayerAirPlaySheet(player: airPlayPlayer)
                .onExitCommand { showAirPlay = false }
        }
        .focusable()
        .focusEffectDisabled()
        .focusedSceneValue(\.macPlayerCommands, acceptsCommands && !showAirPlay ? commandActions : nil)
        .onKeyPress(.return) {
            guard commandActions.canControlPlayback else { return .ignored }
            toggleFullscreen()
            return .handled
        }
        .macPlayerEscapeKey(isEnabled: acceptsCommands && menuTrackingCount == 0, action: handleEscape)
    }

    private var chromeAnimation: Animation {
        MacPlayerChrome.visibilityAnimation(reduceMotion: reduceMotion)
    }

    private func bottomControls(availableWidth: CGFloat) -> some View {
        let showsPercentage = availableWidth >= 400
        let sliderWidth: CGFloat = min(80, max(40, availableWidth - 200))
        let expandedWidth = sliderWidth + (showsPercentage ? 64 : 12)
        return VStack(spacing: 0) {
            if let note = model.selectionNote {
                Text(note).font(.caption).macPlayerMediaText()
                    .padding(.bottom, 8)
                    .opacity(chromeVisible ? 1 : 0)
                    .animation(chromeAnimation, value: chromeVisible)
                    .accessibilityHidden(!chromeVisible)
            }
            if timelineStatus != .unavailable {
                MacSampledPlayerProgressRow(
                    timeline: timeline,
                    canSeek: timelineStatus == .seekable && !seekCommitInFlight && !model.isLoading,
                    updatePosition: updateScrub,
                    onEditingChanged: seekEditingChanged, onCancel: { finishSeek(commit: false) }, seekBy: seekBy
                )
                .padding(.bottom, MacPlayerProgressRow.buttonGap)
                .opacity(controlsVisible ? 1 : 0)
                .animation(chromeAnimation, value: controlsVisible)
            }
            MacPlayerControlGroupsLayout(
                additionalLeadingWidth: volumeExpanded ? 0 : expandedWidth
            ) {
                MacPlayerGlassGroup {
                    Button(action: togglePlayback) { macPlayerIcon(isPlaying ? "pause.fill" : "play.fill") }
                        .accessibilityLabel(model.hasFinished ? "重播本集" : isPlaying ? "暂停" : "播放")
                        .disabled(model.playback == nil && !model.hasFinished)
                    Button { adjacentEpisode(-1) } label: { macPlayerIcon("backward.end.fill") }
                        .keyboardShortcut(.leftArrow, modifiers: [.command])
                        .accessibilityLabel("上一集")
                        .disabled(!canMove(-1))
                    Button { adjacentEpisode(1) } label: { macPlayerIcon("forward.end.fill") }
                        .keyboardShortcut(.rightArrow, modifiers: [.command])
                        .accessibilityLabel("下一集")
                        .disabled(!canMove(1))
                    MacPlayerVolumeControl(
                        volume: $volume, isMuted: volume == 0, sliderWidth: sliderWidth, showsPercentage: showsPercentage,
                        toggleMute: toggleMute, onExpansionChanged: { volumeExpanded = $0 }
                    )
                }
                .fixedSize()
                MacPlayerGlassGroup {
                    Button(action: openEpisodes) {
                        HStack(spacing: 8) {
                            Image(systemName: "list.bullet").font(MacPlayerChrome.symbolFont)
                            Text("选集").font(.system(size: 15, weight: .semibold))
                        }
                        .padding(.horizontal, 12)
                        .frame(height: MacPlayerChrome.controlSize)
                        .contentShape(Rectangle())
                    }
                    .disabled(model.episodes.isEmpty)
                    MacPlayerRateMenu(rate: $playbackRate)
                    Button(action: toggleFullscreen) {
                        macPlayerIcon(isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    }
                    .accessibilityLabel(isFullscreen ? "退出全屏" : "进入全屏")
                }
                .fixedSize()
            }
            .buttonStyle(.plain)
            .opacity(chromeVisible ? 1 : 0)
            .animation(chromeAnimation, value: chromeVisible)
            .allowsHitTesting(chromeVisible)
            .accessibilityHidden(!chromeVisible)
        }
        .foregroundStyle(.white)
    }

    private func updateTimeline(_ sample: (current: Double, duration: Double)) {
        timeline.update(sample)
        let status: TimelineStatus = timeline.clock.hasDuration ? (isSeekable ? .seekable : .readOnly) : .unavailable
        if timelineStatus != status { timelineStatus = status }
    }

    private func samplePlayback(id: UUID) async {
        while !Task.isCancelled, !isLeaving, model.playback?.id == id {
            // Restoration and progress recording run independently of the visible timeline.
            controller.restoreIfPossible(model: model, onReady: playbackReady)
            if !seekCommitInFlight, let sample = controller.timeSample(for: id) {
                if controlsVisible { updateTimeline(sample) }
                if !isSeeking {
                    model.playbackReady(id: id, duration: sample.duration)
                    model.recordProgress(id: id, position: sample.current, duration: sample.duration)
                }
            }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        }
    }

    func revealControls() {
        if !controlsRevealed {
            if !isSeeking, let sample = controller.timeSample(for: model.playback?.id) {
                updateTimeline(sample)
            }
            controlsRevealed = true
        }
        guard !controlsHeld, !pointerOverControls, !isLeaving else {
            controlsIdleWait.cancel()
            return
        }
        controlsIdleWait.extend {
            guard !isLeaving, !controlsHeld, !pointerOverControls else { return }
            controlsRevealed = false
        }
    }

    private func videoClicked() {
        guard !controlsHeld else { return }
        if controlsVisible {
            controlsIdleWait.cancel()
            controlsRevealed = false
        } else { revealControls() }
    }

    private func run(_ action: @escaping @MainActor () async -> Void) {
        operation?.cancel()
        operation = Task { @MainActor in
            guard !isLeaving else { return }
            await action()
        }
    }

    func togglePlayback() {
        guard !showsEpisodes, !isSeeking else { return }
        revealControls()
        if model.hasFinished, let id = model.selectedEpisodeID {
            controller.setDesiredPlayback(true)
            run { await model.selectEpisode(id: id) }
        } else {
            controller.setDesiredPlayback(!controller.wantsPlayback)
        }
    }

    func retry() {
        controller.setDesiredPlayback(true)
        run {
            if let id = model.selectedEpisodeID { await model.selectEpisode(id: id) }
            else { await model.load() }
        }
    }

    private func openEpisodes() {
        guard !showsEpisodes, !isSeeking else { return }
        resumeAfterPanel = controller.wantsPlayback
        controller.setDesiredPlayback(false)
        showsEpisodes = true
        updatePanelHold(true)
    }

    func closeEpisodes() {
        guard showsEpisodes else { return }
        showsEpisodes = false
        let willAdvance = model.selectedEpisodeID.flatMap {
            ShortDramaCompletionPolicy.nextEpisode(in: model.episodes, after: $0, autoplay: model.autoplay)
        } != nil
        controller.setDesiredPlayback(
            resumeAfterPanel && (!model.hasFinished || willAdvance),
            applyImmediately: !model.hasFinished
        )
        updatePanelHold(false)
    }

    func selectEpisode(_ id: String) {
        persistCurrentProgress()
        let changesPlayback = id != model.selectedEpisodeID || model.hasFinished || model.playback == nil
        showsEpisodes = false
        controller.setDesiredPlayback(changesPlayback || resumeAfterPanel)
        run {
            // Select first so a deferred EOF cannot advance past the explicitly chosen episode.
            await model.selectEpisode(id: id)
            guard !Task.isCancelled, !isLeaving, !showsEpisodes else { return }
            updatePanelHold(false)
        }
    }

    private func updatePanelHold(_ presented: Bool) {
        // Modal updates have their own ordered task; opening a panel never cancels episode preparation.
        let previous = panelHoldTask
        panelHoldTask = Task { @MainActor in
            await previous?.value
            guard !Task.isCancelled, !isLeaving else { return }
            await model.setEpisodesPresented(presented)
        }
    }

    private func canMove(_ offset: Int) -> Bool {
        guard let index = model.episodes.firstIndex(where: { $0.id == model.selectedEpisodeID }) else { return false }
        return model.episodes.indices.contains(index + offset)
    }

    private func adjacentEpisode(_ offset: Int) {
        guard !showsEpisodes, !isSeeking else { return }
        revealControls()
        guard let index = model.episodes.firstIndex(where: { $0.id == model.selectedEpisodeID }), canMove(offset) else { return }
        controller.setDesiredPlayback(true)
        persistCurrentProgress()
        let id = model.episodes[index + offset].id
        run { await model.selectEpisode(id: id) }
    }

    private func updateScrub(_ position: Double) {
        guard isScrubbing, let playback = model.playback, playback.id == seek?.id else { return }
        timeline.scrub.updateScrub(to: position)
        if let target = timeline.scrub.previewTime {
            seekPreview.update(id: playback.id, url: playback.url, quality: playback.quality, targetTime: target)
        }
    }

    private func seekEditingChanged(_ editing: Bool) {
        if editing {
            guard !isSeeking, let id = model.playback?.id, isSeekable,
                  model.beginScrubbing(playbackID: id) else { return }
            timeline.scrub.beginScrub(at: timeline.position)
            seek = (id, controller.wantsPlayback && !model.hasFinished)
            controller.pause()
        } else {
            finishSeek(commit: true)
        }
    }

    func seekBy(_ offset: Double) {
        guard !isSeeking else { return }
        if !controlsVisible, let sample = controller.timeSample(for: model.playback?.id) {
            updateTimeline(sample)
        }
        let target = min(timeline.maximum, max(0, timeline.position + offset))
        guard target != timeline.position else { return }
        revealControls()
        seekEditingChanged(true)
        guard isScrubbing else { return }
        timeline.scrub.updateScrub(to: target)
        seekEditingChanged(false)
    }

    func finishSeek(commit: Bool) {
        guard let seek, isScrubbing, model.playback?.id == seek.id else { return }
        let sample = timeline.sample
        let target: Double?
        if commit {
            target = timeline.commitScrub()
        } else {
            timeline.scrub.cancelScrub()
            target = nil
        }
        seekPreview.endScrubbing()
        seekTask = Task { @MainActor in
            guard !Task.isCancelled, !isLeaving, model.playback?.id == seek.id else { return }
            let succeeded: Bool
            if let target { succeeded = await controller.seek(to: target, playbackID: seek.id) }
            else { succeeded = false }
            guard !Task.isCancelled, !isLeaving, model.playback?.id == seek.id else { return }
            let canResume = seek.resume && !controller.playbackHasFailed(for: seek.id)
            controller.setDesiredPlayback(canResume && !showsEpisodes, applyImmediately: false)
            // Releasing the hold can start the next episode. Don't cancel its preparation on the ID change.
            seekTask = nil
            await model.completeScrubbing(
                playbackID: seek.id, targetTime: target, duration: sample.duration,
                seekSucceeded: succeeded, resumePlayback: canResume
            )
            guard !Task.isCancelled, !isLeaving, model.playback?.id == seek.id else { return }
            if target != nil, model.hasFinished { controller.pause() }
            self.seek = nil
            if target != nil, !succeeded {
                timeline.update(sample)
                showFeedback("未能调整播放进度，请重试")
            }
            if canResume, !showsEpisodes, !model.hasFinished { controller.play() }
            revealControls()
        }
    }

    private func playbackReady(_ id: UUID) {
        guard model.playback?.id == id, !isLeaving else { return }
        model.playbackReady(id: id, duration: controller.timeSample(for: id)?.duration ?? 0)
        isReady = true
    }

    private func persistCurrentProgress() {
        if !isSeeking, let id = model.playback?.id, let sample = controller.timeSample(for: id) {
            model.recordProgress(id: id, position: sample.current, duration: sample.duration)
        }
        model.flushProgress()
    }

    private func showFeedback(_ message: String) {
        feedbackTask?.cancel()
        let toast = ToastMessage(icon: "exclamationmark.triangle.fill", message: message, type: .info)
        feedbackToast = toast
        feedbackTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            if feedbackToast == toast { feedbackToast = nil }
        }
    }

    private func cleanup() {
        guard !isLeaving else { return }
        persistCurrentProgress()
        isLeaving = true
        seekTask?.cancel()
        seekTask = nil
        seekPreview.cancel()
        timeline.reset()
        feedbackTask?.cancel()
        feedbackTask = nil
        feedbackToast = nil
        controlsIdleWait.cancel()
        operation?.cancel()
        operation = nil
        panelHoldTask?.cancel()
        panelHoldTask = nil
        model.cancel()
        Task {
            do { try await ShortDramaProgressStore.shared.flushPendingWrites() }
            catch { Logger.warning("短剧播放进度写入失败", category: .player) }
        }
        controller.stop()
        playbackSession.invalidate()
        updateSleepActivity(false)
    }

    private func updateSleepActivity(_ playing: Bool) {
        if playing && !isLeaving && sleepActivity == nil {
            sleepActivity = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled], reason: "短剧播放")
        } else if !playing || isLeaving {
            if let activity = sleepActivity { ProcessInfo.processInfo.endActivity(activity) }
            sleepActivity = nil
        }
    }
}
#endif
