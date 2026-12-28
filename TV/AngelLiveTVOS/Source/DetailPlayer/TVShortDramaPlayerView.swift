import SwiftUI
import SharedAssets
import Observation
import AngelLiveCore
import AngelLiveDependencies

/// Enable this route only when the selected installed plugin declares both fields.
@MainActor
enum TVShortDramaRoute {
    static func matches(room: LiveModel, appViewModel: AppState) -> Bool {
        #if canImport(KSPlayer)
        guard appViewModel.capabilities.hasInstalledPlugins,
              !DirectStreamPlatformIdentity.isDirectStream(room.liveType),
              !PlaylistPlatformIdentity.isPlaylist(room.liveType),
              let platform = SandboxPluginCatalog.platform(for: room.liveType),
              appViewModel.pluginAvailability.isPluginInstalled(for: platform.pluginId),
              let behavior = try? LiveParsePlugins.shared.resolveManifest(pluginId: platform.pluginId).manifest.hostBehavior else {
            return false
        }
        return behavior.contentKind == "shortDrama" && behavior.episodeSelection == "qualityList"
        #else
        return false
        #endif
    }
}

#if canImport(KSPlayer)

/// Television playback uses the existing control capsules and right-hand selection panel.
struct TVShortDramaPlayerView: View {
    let room: LiveModel
    @Environment(AppState.self) private var app
    let onExit: () -> Void

    @State private var model: ShortDramaPlaybackModel
    @State private var controller = KSShortDramaPlayerController()
    @StateObject private var playbackSession = KSPlayerPlaybackSession(
        role: .primary, supportedGlobalCapabilities: [.audioFocus]
    )
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @FocusState private var focusedControl: Control?
    @State private var lastBottomControl: Control = .playPause
    @State private var panel: TVShortDramaPanelKind?
    @State private var panelSourceControl: Control = .settings
    @State private var panelPage: TVEpisodePanelPage = .main
    @State private var panelGeneration = UUID()
    @State private var showsControls = true
    @State private var playbackRate: Float = 1
    @State private var pictureMode: TVPlayerAspectMode = .fit
    @State private var sleepTimer: TVPlaybackSleepTimer?
    @State private var isPlaying = false
    @State private var didLoadInitialCatalog = false
    @State private var isPreparing = true
    @State private var wantsPreparedPlayback = true
    @State private var timeline = TVEpisodeTimeline()
    @State private var activeSeek: TVEpisodeSeek?
    @State private var seekPreview = SeekPreviewModel()
    @State private var seekTask: Task<Void, Never>?
    @State private var showsFeedback = false
    @State private var feedbackMessage = ""
    @State private var resumeAfterBackground = false
    @State private var isSuspended = false
    @State private var didCleanup = false
    @State private var operation: Task<Void, Never>?
    @State private var panelOperation: Task<Void, Never>?
    @State private var hideTask: Task<Void, Never>?

    private enum Control: Hashable {
        case reveal, playPause, previous, next, backward, forward, episodes, favorite, rate, settings, progress, retry, exit
    }

    init(room: LiveModel, onExit: @escaping () -> Void) {
        self.room = room
        self.onExit = onExit
        _model = State(initialValue: ShortDramaPlaybackModel(room: room))
    }

    var body: some View {
        playbackContent
            .onChange(of: scenePhase) { _, phase in updateScenePhase(phase) }
            .modifier(TVPlaybackMetadata(timeline: timeline, item: nowPlaying))
            .tvBackCommand(perform: handleBackCommand)
            .onPlayPauseCommand {
                guard panel == nil, !didCleanup else { return }
                togglePlayback()
            }
            .tvSleepTimer($sleepTimer, allowsReminder: !didCleanup && panel == nil && !showsStatus
                          && !isPreparing && activeSeek == nil && scenePhase == .active, onExpire: exit)
            .onDisappear { cleanup() }
    }

    private func nowPlaying(duration: Double, elapsed: Double) -> TVNowPlayingManager.Item? {
        guard !didCleanup, let playback = model.playback, controller.playbackID == playback.id else { return nil }
        let playing = isPlaying && controller.wantsPlayback && activeSeek == nil && !model.hasFinished && scenePhase == .active
        return .episode(id: playback.id, title: room.roomTitle.isEmpty ? room.userName : room.roomTitle,
                        episode: model.selectedEpisode?.title ?? "", liveType: room.liveType,
                        artworkURL: URL(string: room.roomCover), duration: duration, elapsed: elapsed,
                        rate: playing ? Double(playbackRate) : 0)
    }

    private var playbackLayout: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                if let playback = model.playback {
                    TVShortDramaPlayerSurface(
                        playback: playback, rate: playbackRate, pictureMode: pictureMode,
                        desiredPlayback: shouldPlayPreparedMedia, model: model,
                        controller: controller, playbackSession: playbackSession,
                        onReady: playbackReady,
                        onCompleted: { wantsPreparedPlayback = true }
                    )
                    .id(playback.id)
                    .tvPlayerFrame(in: geometry.size, pictureMode: pictureMode)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }

                if !didLoadInitialCatalog || model.isLoading || (model.playback != nil && isPreparing) {
                    VStack(spacing: 22) {
                        ProgressView()
                            .arcLoadingStyle(size: 64, lineWidth: 2.5)
                            .tint(.white)
                        Text(model.selectedEpisode?.title ?? "正在获取剧集")
                            .font(.title3).foregroundStyle(.white)
                    }
                    .allowsHitTesting(false)
                }

                if panel == nil {
                    if let message = model.errorMessage {
                        statusView(title: "播放失败", message: message)
                    } else if showsStatus {
                        statusView(title: "暂无可播放剧集", message: "插件尚未提供分集内容")
                    } else if showsControls {
                        TVPlayerScrim()
                        controls
                        TVEpisodeSeekReadout(scrub: timeline.scrub, preview: seekPreview)
                    } else {
                        Button { revealControls() } label: {
                            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(TVHiddenControlButtonStyle())
                        .focused($focusedControl, equals: .reveal)
                        .accessibilityLabel("显示播放控制")
                        .onMoveCommand { _ in revealControls() }
                    }
                }

                if let panel {
                    HStack {
                        Spacer()
                        TVShortDramaSelectionPanel(
                            kind: panel, model: model, rate: $playbackRate,
                            pictureMode: $pictureMode, sleepTimer: $sleepTimer, page: $panelPage,
                            onSelect: selectEpisode, onClose: handleBackCommand
                        )
                        .tvPlayerPanelFrame(in: geometry.size)
                    }
                    .transition(.tvRightDrawerTransition(reduceMotion: reduceMotion))
                    .zIndex(2)
                }
            }
        }
    }

    private var playbackContent: some View {
        playbackLayout
            .ignoresSafeArea()
            .environment(\.colorScheme, .dark)
            .task {
                await model.load()
                guard !Task.isCancelled, !didCleanup else { return }
                didLoadInitialCatalog = true
            }
            .task(id: model.playback?.id) { await observeTime() }
            .onAppear {
                playbackSession.register()
                focusedControl = defaultControl
                scheduleHide()
            }
            .onChange(of: model.playback?.id) { _, _ in
                seekTask?.cancel()
                seekTask = nil
                seekPreview.cancel()
                activeSeek = nil
                timeline.reset()
                isPlaying = false
                isPreparing = true
                if model.playback != nil {
                    controller.setDesiredPlayback(shouldPlayPreparedMedia,
                                                  applyImmediately: controller.playbackID == model.playback?.id)
                    if panel == nil, showsControls {
                        focusedControl = .playPause
                    }
                    scheduleHide()
                }
            }
            .onChange(of: controller.wantsPlayback) { _, wantsPlayback in
                if !wantsPlayback { persistCurrentProgress() }
                scheduleHide()
            }
            .onChange(of: model.progressWarning) { _, message in
                if let message { showFeedback(message) }
            }
            .onChange(of: model.selectionNote) { _, note in
                if let note { showFeedback(note) }
            }
            .simpleToast(isPresented: $showsFeedback,
                         options: SimpleToastOptions(alignment: .topLeading, hideAfter: 1.5)) {
                VStack(alignment: .leading) {
                    Label("提示", systemImage: "xmark.circle").font(.headline.bold())
                    Text(feedbackMessage)
                }
                .padding()
                .background(.black.opacity(0.6))
                .foregroundColor(.white)
                .cornerRadius(10)
            }
            .onChange(of: model.hasFinished) { _, finished in
                if finished { revealControls() }
            }
            .onChange(of: model.errorMessage) { _, message in
                if message != nil {
                    if timeline.scrub.isScrubbing { finishSeek(commit: false) }
                    revealControls()
                }
            }
            .onChange(of: showsStatus) { _, visible in
                if visible { revealControls() }
                else if panel == nil, showsControls { focusedControl = defaultControl }
            }
            .onChange(of: playbackRate) { _, rate in controller.setRate(rate) }
            .onChange(of: focusedControl) { previous, control in
                if control == .progress, let previous, previous != .reveal, previous != .progress {
                    lastBottomControl = previous
                } else if previous == .progress, control != nil, timeline.scrub.isScrubbing {
                    finishSeek(commit: false)
                }
                if control != .reveal { scheduleHide() }
            }
            .onChange(of: voiceOverEnabled) { _, _ in scheduleHide() }
    }

    private func updateScenePhase(_ phase: ScenePhase) {
        if phase != .active {
            persistCurrentProgress()
            if !isSuspended {
                resumeAfterBackground = activeSeek?.resumes ?? controller.wantsPlayback
                isSuspended = true
            }
            controller.setDesiredPlayback(false)
            if timeline.scrub.isScrubbing { finishSeek(commit: false) }
            if phase == .background { seekPreview.cancel() }
            hideTask?.cancel()
        } else {
            isSuspended = false
            if activeSeek == nil, !model.hasFinished {
                controller.setDesiredPlayback(resumeAfterBackground)
            }
            scheduleHide()
        }
    }

    private var controls: some View {
        GeometryReader { geometry in
            let inset = TVLayout.horizontalSafeArea
            let titleWidth = (geometry.size.width - 2 * inset) * 0.46
            ZStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        TVPlayerName(name: room.roomTitle.isEmpty ? room.userName : room.roomTitle,
                                     font: .systemFont(ofSize: 38, weight: .bold), maximumWidth: titleWidth)
                            .tvPlayerMediaText()
                        if let episode = model.selectedEpisode {
                            TVPlayerName(name: episode.title, font: .systemFont(ofSize: 24, weight: .medium),
                                         maximumWidth: titleWidth)
                                .foregroundStyle(.white.opacity(0.85))
                                .tvPlayerMediaText()
                        }
                    }
                    Spacer(minLength: 0)
                    bottomControls
                }
                .padding(.vertical, TVLayout.verticalSafeArea)
                .opacity(timeline.scrub.isScrubbing ? 0 : 1)
                .disabled(timeline.scrub.isScrubbing)
                .accessibilityHidden(timeline.scrub.isScrubbing)
                .animation(visibilityAnimation, value: timeline.scrub.isScrubbing)

                if timeline.clock.hasDuration {
                    progressControl
                        .padding(.bottom, TVPlayerTimeline.bottomInset)
                }
            }
            .padding(.horizontal, inset)
        }
        .foregroundStyle(.white)
        .defaultFocus($focusedControl, defaultControl)
        .transition(.opacity)
    }

    private var bottomControls: some View {
        HStack(spacing: TVPlayerControlMetrics.spacing) {
            TVPlayerControlGroup {
                controlButton("上一集", symbol: "backward.end.fill", control: .previous) { moveEpisode(-1) }
                    .disabled(adjacentEpisode(-1) == nil)
                controlButton("后退15秒", symbol: "gobackward.15", control: .backward) { seek(-15) }
                    .disabled(!canSeek)
                controlButton(model.hasFinished ? "重播本集" : controller.wantsPlayback ? "暂停" : "继续播放",
                              symbol: controller.wantsPlayback && !model.hasFinished ? "pause.fill" : "play.fill",
                              control: .playPause, action: togglePlayback)
                    .disabled(model.playback == nil)
                controlButton("前进15秒", symbol: "goforward.15", control: .forward) { seek(15) }
                    .disabled(!canSeek)
                controlButton("下一集", symbol: "forward.end.fill", control: .next) { moveEpisode(1) }
                    .disabled(adjacentEpisode(1) == nil)
            }
            Spacer(minLength: 0)
            TVPlayerControlGroup {
                OnDemandFavoriteButton(room: room, favorites: app.favoriteViewModel) { title, symbol in
                    Label(title, systemImage: symbol).font(.system(size: 26, weight: .semibold))
                }
                .modifier(TVPlayerControlButtonModifier(isFocused: focusedControl == .favorite, shape: .capsule))
                .focused($focusedControl, equals: .favorite)
                Button { presentPanel(.episodes, from: .episodes) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "list.bullet").font(.system(size: 30, weight: .bold))
                        Text("选集").font(.system(size: 26, weight: .semibold))
                    }
                }
                .modifier(TVPlayerControlButtonModifier(isFocused: focusedControl == .episodes, shape: .capsule))
                .focused($focusedControl, equals: .episodes)
                .disabled(model.episodes.isEmpty)
            }
            TVPlayerControlGroup {
                Button { presentPanel(.rate, from: .rate) } label: {
                    Text(tvPlayerRateLabel(playbackRate))
                        .font(.system(size: 26, weight: .semibold)).monospacedDigit()
                }
                .modifier(TVPlayerControlButtonModifier(isFocused: focusedControl == .rate, shape: .capsule))
                .focused($focusedControl, equals: .rate)
                .accessibilityLabel("倍速")
                .accessibilityValue(tvPlayerRateLabel(playbackRate))
                controlButton("设置", symbol: "gearshape", control: .settings) { presentPanel(.settings, from: .settings) }
            }
        }
        .frame(height: TVPlayerControlMetrics.groupHeight)
        .focusSection()
        .onMoveCommand { direction in
            scheduleHide()
            if direction == .up, canSeek {
                focusedControl = .progress
            }
        }
    }

    private var progressControl: some View {
        TVPlaybackTimelineButton(timeline: timeline, focus: $focusedControl,
                                 item: .progress, disabled: activeSeek == nil && !canSeek) {
            if timeline.scrub.isScrubbing { finishSeek(commit: true) }
        }
        .accessibilityHint(timeline.scrub.isScrubbing ? "按下选择键确认，按菜单键取消" : "左右调整进度")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: seek(15)
            case .decrement: seek(-15)
            @unknown default: break
            }
        }
        .onMoveCommand { direction in
            switch direction {
            case .left: beginAdjustingSeek(by: -15)
            case .right: beginAdjustingSeek(by: 15)
            case .down:
                if timeline.scrub.isScrubbing { finishSeek(commit: true, returnsToBottom: true) }
                else { focusedControl = lastBottomControl }
            default: break
            }
        }
    }

    private func controlButton(_ title: String, symbol: String, control: Control, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 30, weight: .bold))
                .frame(width: 40, height: 40)
        }
        .modifier(TVPlayerControlButtonModifier(isFocused: focusedControl == control,
                                                shape: .circle, isPrimary: control == .playPause))
        .focused($focusedControl, equals: control)
        .accessibilityLabel(title)
    }

    private var showsStatus: Bool {
        model.errorMessage != nil || (didLoadInitialCatalog && !model.isLoading && model.episodes.isEmpty)
    }

    private var shouldPlayPreparedMedia: Bool {
        wantsPreparedPlayback && scenePhase == .active
    }

    private var defaultControl: Control {
        if showsStatus { return .retry }
        return model.playback == nil ? .settings : .playPause
    }

    private func statusView(title: String, message: String) -> some View {
        AppEmptyStateView(icon: .film, tone: .neutral, surface: .page, title: title, message: message) {
            HStack(spacing: 30) {
                Button("重试", action: retryPlayback)
                    .focused($focusedControl, equals: .retry)
                if !model.episodes.isEmpty {
                    Button("选集") { presentPanel(.episodes, from: .episodes) }
                        .focused($focusedControl, equals: .episodes)
                }
                Button("返回", action: exit)
                    .focused($focusedControl, equals: .exit)
            }
        }
        .padding(.horizontal, TVLayout.horizontalSafeArea)
        .padding(.vertical, TVLayout.verticalSafeArea)
    }

    private var canSeek: Bool {
        activeSeek == nil && !model.isLoading && timeline.clock.hasDuration && controller.isSeekable(for: model.playback?.id)
    }

    private func seek(_ delta: Double) {
        if timeline.scrub.isScrubbing {
            beginAdjustingSeek(by: delta)
        } else if startSeek() {
            timeline.scrub.updateScrub(to: timeline.sample.current + delta)
            finishSeek(commit: true)
        }
    }

    private func startSeek() -> Bool {
        guard canSeek, let id = model.playback?.id,
              model.beginScrubbing(playbackID: id) else { return false }
        activeSeek = TVEpisodeSeek(playbackID: id, resumes: controller.wantsPlayback && !model.hasFinished)
        timeline.scrub.beginScrub(at: timeline.sample.current)
        controller.pause()
        hideTask?.cancel()
        return true
    }

    private func beginAdjustingSeek(by delta: Double) {
        guard let playback = model.playback, timeline.scrub.isScrubbing || startSeek(),
              activeSeek?.playbackID == playback.id else { return }
        timeline.scrub.updateScrub(to: timeline.scrub.displayTime + delta)
        seekPreview.update(id: playback.id, url: playback.url, quality: playback.quality,
                           targetTime: timeline.scrub.displayTime)
    }

    private func finishSeek(commit: Bool, returnsToBottom: Bool = false) {
        guard let activeSeek, activeSeek.playbackID == model.playback?.id, timeline.scrub.isScrubbing else { return }
        let id = activeSeek.playbackID
        let sample = timeline.sample
        let target = timeline.endScrub(commit: commit)
        seekPreview.endScrubbing()
        seekTask = Task { @MainActor in
            guard !Task.isCancelled, !didCleanup, model.playback?.id == id else { return }
            let succeeded: Bool
            if let target {
                succeeded = await controller.seek(to: target, playbackID: id)
            } else {
                succeeded = false
            }
            guard !Task.isCancelled, !didCleanup, model.playback?.id == id else { return }
            let canResume = activeSeek.resumes && !controller.playbackHasFailed(for: id)
            controller.setDesiredPlayback(canResume && shouldPlayPreparedMedia, applyImmediately: false)
            // Core owns any next-episode request started by settlement. A playback-ID
            // change must no longer cancel the task that is awaiting that request.
            seekTask = nil
            await model.completeScrubbing(
                playbackID: id, targetTime: target, duration: sample.duration,
                seekSucceeded: succeeded, resumePlayback: canResume
            )
            guard !Task.isCancelled, !didCleanup, model.playback?.id == id else { return }
            if model.hasFinished { controller.pause() }
            self.activeSeek = nil
            if target != nil, !succeeded {
                timeline.update(sample)
                showFeedback("未能调整播放进度，请重试")
            }
            if canResume, shouldPlayPreparedMedia, !model.hasFinished { controller.play() }
            if returnsToBottom, focusedControl == .progress { focusedControl = lastBottomControl }
            scheduleHide()
        }
    }

    private func adjacentEpisode(_ offset: Int) -> ShortDramaEpisode? {
        guard let index = model.episodes.firstIndex(where: { $0.id == model.selectedEpisodeID }),
              model.episodes.indices.contains(index + offset) else { return nil }
        return model.episodes[index + offset]
    }

    private func moveEpisode(_ offset: Int) {
        guard let target = adjacentEpisode(offset) else { return }
        selectEpisode(target.id)
    }

    private func selectEpisode(_ id: String) {
        // The model deliberately keeps the existing request for the loading target.
        // Do not cancel its parent task before taking that same-target no-op path.
        guard !didCleanup,
              !(model.isLoading && model.selectedEpisodeID == id) else { return }
        persistCurrentProgress()
        let changesPlayback = id != model.selectedEpisodeID || model.hasFinished || model.playback == nil
        let selectedPanel = panel
        let presentationToken = panelGeneration
        operation?.cancel()
        operation = Task { @MainActor in
            guard !Task.isCancelled, !didCleanup else { return }
            if changesPlayback {
                wantsPreparedPlayback = true
                controller.setDesiredPlayback(scenePhase == .active, applyImmediately: false)
                await model.selectEpisode(id: id)
            }
            guard !Task.isCancelled, !didCleanup else { return }
            if selectedPanel != nil, presentationToken == panelGeneration {
                closePanel()
            }
        }
    }

    private func togglePlayback() {
        guard activeSeek == nil else { return }
        if model.hasFinished, let id = model.selectedEpisodeID { selectEpisode(id); return }
        guard model.playback != nil || model.isLoading else { return }
        wantsPreparedPlayback = model.isLoading ? !wantsPreparedPlayback : !controller.wantsPlayback
        controller.setDesiredPlayback(wantsPreparedPlayback)
        revealControls()
    }

    private func retryPlayback() {
        guard !didCleanup, !model.isLoading else { return }
        operation?.cancel()
        operation = Task { @MainActor in
            guard !Task.isCancelled, !didCleanup else { return }
            wantsPreparedPlayback = true
            controller.setDesiredPlayback(scenePhase == .active, applyImmediately: false)
            if let id = model.selectedEpisodeID { await model.selectEpisode(id: id) }
            else { await model.load() }
            guard !Task.isCancelled, !didCleanup else { return }
            revealControls()
        }
    }

    private func presentPanel(_ kind: TVShortDramaPanelKind, from source: Control) {
        guard !didCleanup, panel == nil, activeSeek == nil else { return }
        panelPage = .main
        hideTask?.cancel()
        panelOperation?.cancel()
        panelGeneration = UUID()
        panelSourceControl = source
        focusedControl = nil
        withAnimation(TVMotion.drawerPresent(reduceMotion: reduceMotion)) { panel = kind }
        panelOperation = Task { @MainActor in
            guard !Task.isCancelled, !didCleanup else { return }
            // Hold autoplay at EOF without touching the current play/pause intent.
            await model.setEpisodesPresented(true)
        }
    }

    private func closePanel() {
        guard panel != nil, !didCleanup else { return }
        panelOperation?.cancel()
        let token = panelGeneration
        withAnimation(TVMotion.drawerDismiss(reduceMotion: reduceMotion), completionCriteria: .removed) {
            panel = nil
            showsControls = true
        } completion: {
            // A new drawer owns its own EOF hold, even if it opened mid-transition.
            guard !didCleanup, token == panelGeneration, panel == nil else { return }
            panelOperation = Task { @MainActor in
                guard !Task.isCancelled, !didCleanup, token == panelGeneration else { return }
                // Releasing a held EOF can start a new episode. Let the model own that request.
                panelOperation = nil
                await model.setEpisodesPresented(false)
            }
        }
        focusedControl = showsStatus ? .retry : panelSourceControl
        scheduleHide()
    }

    private func handleBackCommand() {
        guard !didCleanup else { return }
        if panel != nil, panelPage != .main { panelPage = .main }
        else if panel != nil { closePanel() }
        else if timeline.scrub.isScrubbing { finishSeek(commit: false) }
        else if showsControls, !showsStatus, model.playback != nil { hideControls() }
        else { exit() }
    }

    private func revealControls() {
        guard panel == nil, !didCleanup else { return }
        withAnimation(visibilityAnimation) { showsControls = true }
        if focusedControl == nil || focusedControl == .reveal || showsStatus {
            focusedControl = defaultControl
        }
        scheduleHide()
    }

    private var visibilityAnimation: Animation? {
        TVMotion.playerChrome(reduceMotion: reduceMotion)
    }

    private func hideControls() {
        hideTask?.cancel()
        withAnimation(visibilityAnimation) { showsControls = false }
        focusedControl = .reveal
    }

    private var canAutoHide: Bool {
        showsControls && panel == nil && !isPreparing && activeSeek == nil
            && focusedControl != nil && focusedControl != .progress && controller.wantsPlayback && !model.hasFinished
            && model.errorMessage == nil && model.playback != nil && scenePhase == .active && !voiceOverEnabled
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard canAutoHide else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, !didCleanup, canAutoHide else { return }
            hideControls()
        }
    }

    private func observeTime() async {
        let id = model.playback?.id
        while !Task.isCancelled, !didCleanup, id == model.playback?.id {
            controller.restoreIfPossible(model: model, onReady: playbackReady)
            let status = controller.playbackStatus(for: id)
            let playing = status.isPlaying && !status.isPreparing
            if isPlaying != playing { isPlaying = playing }
            // A preview keeps sampling. Ignore pre-seek positions until settlement.
            if activeSeek == nil || timeline.scrub.isScrubbing, let sample = controller.timeSample(for: id) {
                timeline.update(sample)
                if activeSeek == nil, let id {
                    model.playbackReady(id: id, duration: sample.duration)
                    model.recordProgress(id: id, position: sample.current, duration: sample.duration)
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private func playbackReady(_ id: UUID) {
        guard model.playback?.id == id, !didCleanup else { return }
        model.playbackReady(id: id, duration: controller.timeSample(for: id)?.duration ?? 0)
        isPreparing = false
        scheduleHide()
    }

    private func persistCurrentProgress() {
        if activeSeek == nil, let id = model.playback?.id, let sample = controller.timeSample(for: id) {
            model.recordProgress(id: id, position: sample.current, duration: sample.duration)
        }
        model.flushProgress()
    }

    private func showFeedback(_ message: String) {
        feedbackMessage = message
        showsFeedback = true
    }

    private func cleanup() {
        guard !didCleanup else { return }
        persistCurrentProgress()
        didCleanup = true
        seekTask?.cancel()
        seekTask = nil
        seekPreview.cancel()
        timeline.reset()
        hideTask?.cancel()
        operation?.cancel()
        panelOperation?.cancel()
        model.cancel()
        Task {
            do { try await ShortDramaProgressStore.shared.flushPendingWrites() }
            catch { Logger.warning("短剧播放进度写入失败", category: .player) }
        }
        controller.stop()
        playbackSession.invalidate(releasingResources: false)
    }

    private func exit() {
        guard !didCleanup else { return }
        cleanup()
        onExit()
    }
}

private enum TVShortDramaPanelKind { case episodes, rate, settings }

private struct TVShortDramaSelectionPanel: View, TVEpisodePanelRows {
    let kind: TVShortDramaPanelKind
    let model: ShortDramaPlaybackModel
    @Binding var rate: Float
    @Binding var pictureMode: TVPlayerAspectMode
    @Binding var sleepTimer: TVPlaybackSleepTimer?
    @Binding var page: TVEpisodePanelPage
    let onSelect: (String) -> Void
    let onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @FocusState private var focus: Item?
    var panelFocus: FocusState<Item?>.Binding { $focus }
    @State private var browseGroupID: String?
    @State private var didChooseGroup = false
    @State private var requestedFocus: Item?
    private static let rates: [Float] = [0.75, 1, 1.25, 1.5, 2, 3]

    @State private var episodeGroups = TVArrayProjection(ShortDramaEpisodeGroup.make)
    private var groups: [ShortDramaEpisodeGroup] { episodeGroups.values(for: model.episodes) }
    private var selectedGroup: ShortDramaEpisodeGroup? {
        groups.first { $0.id == browseGroupID }
            ?? groups.first { $0.contains(episodeID: model.selectedEpisodeID) }
            ?? groups.first
    }

    private var initialFocus: Item {
        switch kind {
        case .episodes:
            if selectedGroup?.contains(episodeID: model.selectedEpisodeID) == true,
               let id = model.selectedEpisodeID { return .episode(id) }
            return selectedGroup?.episodes.first.map { .episode($0.id) } ?? .close
        case .rate: return .rate(rate)
        case .settings: return .autoplay
        }
    }

    var body: some View {
        @Bindable var model = model
        return panelContent(title: title, subtitle: subtitle, page: page, target: requestedFocus ?? initialFocus,
                            onBack: onClose) {
            if kind == .episodes, groups.count > 1, let group = selectedGroup {
                option("区间：\(group.title)", item: .rangePicker, opensPage: true) { page = .ranges }
                    .accessibilityLabel("选择剧集区间")
                    .accessibilityValue("当前浏览\(group.title)")
                    .padding(10)
                    .tvInnerGroupSurface(cornerRadius: 16)
            }
        } rows: {
            switch kind {
            case .episodes: episodeChoices
            case .rate: rateChoices(Self.rates, rate: $rate)
            case .settings:
                playbackChoices(autoplay: $model.autoplay, pictureMode: $pictureMode,
                                sleepTimer: $sleepTimer, page: $page)
            }
        }
        .onChange(of: page) { previous, current in
            switch current {
            case .ranges:
                if let group = selectedGroup { requestedFocus = .group(group.id) }
            case .sleepTimer:
                requestedFocus = .minutes(sleepTimer?.minutes ?? 0)
            case .main:
                if previous == .sleepTimer { requestedFocus = .sleepTimer }
                else if didChooseGroup, let episode = selectedGroup?.episodes.first {
                    requestedFocus = .episode(episode.id)
                } else { requestedFocus = groups.count > 1 ? .rangePicker : initialFocus }
                didChooseGroup = false
            case .seasons: break
            }
        }
        .onChange(of: model.episodes.map(\.id)) {
            guard kind == .episodes else { return }
            if !groups.contains(where: { $0.id == browseGroupID }) {
                browseGroupID = selectedGroup?.id
                if page == .ranges, let group = selectedGroup { requestedFocus = .group(group.id) }
                else { requestedFocus = initialFocus }
            }
            if groups.count <= 1 { page = .main }
        }
    }

    @ViewBuilder
    private var episodeChoices: some View {
        if page == .ranges {
            ForEach(groups) { group in
                let selected = group.id == selectedGroup?.id
                option(group.title, item: .group(group.id), selected: selected) {
                    browseGroupID = group.id
                    didChooseGroup = true
                    page = .main
                }
                .accessibilityValue(selected ? "当前浏览区间" : group.title)
            }
        } else if let group = selectedGroup {
            ForEach(group.episodes) { episode in
                let selected = model.selectedEpisodeID == episode.id
                option(episode.title, item: .episode(episode.id), selected: selected,
                       lockTitle: RoomPlaybackResolver.lockBadgeTitle(for: episode.quality)) {
                    onSelect(episode.id)
                }
                .accessibilityValue(selected ? "当前集" : "第\(episode.number)集")
            }
        }
    }

    private var title: String {
        switch kind {
        case .episodes: page == .ranges ? "选择剧集区间" : "选集"
        case .rate: "倍速"
        case .settings: page == .sleepTimer ? "定时关闭" : "播放设置"
        }
    }

    private var subtitle: String? {
        if kind == .settings { return nil }
        if kind == .rate { return "当前：\(tvPlayerRateLabel(rate))" }
        var parts = ["\(model.episodes.count) 集", model.selectedEpisode?.title ?? "尚未选择"]
        if let episode = model.selectedEpisode {
            parts.append(PlaybackDisplay.lineTitle(for: episode.cdn, index: 0))
        }
        if let note = model.selectionNote { parts.append(note) }
        return parts.joined(separator: " · ")
    }
}

private struct TVShortDramaPlayerSurface: View {
    let playback: ShortDramaPlayback
    let rate: Float
    let pictureMode: TVPlayerAspectMode
    let desiredPlayback: Bool
    let model: ShortDramaPlaybackModel
    let controller: KSShortDramaPlayerController
    let playbackSession: KSPlayerPlaybackSession
    let onReady: (UUID) -> Void
    let onCompleted: () -> Void
    @StateObject private var coordinator = KSVideoPlayer.Coordinator()
    @StateObject private var configuration: TVEpisodePlayerConfiguration

    init(playback: ShortDramaPlayback, rate: Float, pictureMode: TVPlayerAspectMode,
         desiredPlayback: Bool, model: ShortDramaPlaybackModel,
         controller: KSShortDramaPlayerController, playbackSession: KSPlayerPlaybackSession,
         onReady: @escaping (UUID) -> Void, onCompleted: @escaping () -> Void) {
        self.playback = playback
        self.rate = rate
        self.pictureMode = pictureMode
        self.desiredPlayback = desiredPlayback
        self.model = model
        self.controller = controller
        self.playbackSession = playbackSession
        self.onReady = onReady
        self.onCompleted = onCompleted
        _configuration = StateObject(wrappedValue: TVEpisodePlayerConfiguration(
            quality: playback.quality, rate: rate, autoplay: desiredPlayback && playback.resumePosition == nil,
            accurateSeek: false
        ))
    }

    var body: some View {
        KSVideoPlayer(coordinator: coordinator, url: playback.url, options: configuration.options)
            .onStateChanged { layer, state in
                guard model.playback?.id == playback.id, controller.playbackID == playback.id,
                      layer === coordinator.playerLayer else { return }
                applyPictureMode()
                playbackSession.attach(playerLayer: layer)
                playbackSession.activate()
                layer.player.playbackRate = rate
                controller.synchronize(layer: layer, state: state)
                controller.restoreIfPossible(model: model, onReady: onReady)
                if !controller.isRestoring(for: playback.id) && (
                    state == .bufferFinished || (state == .paused && layer.player.loadState == .playable)
                        || (state == .readyToPlay && layer.player.isReadyToPlay && !controller.wantsPlayback)
                ) {
                    onReady(playback.id)
                }
            }
            .onFinish { layer, error in
                guard model.playback?.id == playback.id, controller.playbackID == playback.id,
                      layer === coordinator.playerLayer else { return }
                switch controller.handlePlaybackFinished(layer: layer, playbackID: playback.id, error: error) {
                case .ignored:
                    return
                case .forward(let playbackError):
                    if let sample = controller.timeSample(for: playback.id) {
                        model.recordProgress(id: playback.id, position: sample.current, duration: sample.duration)
                    }
                    // Completion owns the next decision after restore-related EOF is consumed.
                    controller.setDesiredPlayback(false, applyImmediately: false)
                    if playbackError == nil { onCompleted() }
                    Task { @MainActor in await model.playbackFinished(id: playback.id, error: playbackError) }
                }
            }
            .onAppear {
                guard model.playback?.id == playback.id else { return }
                coordinator.playbackRate = rate
                controller.attach(
                    coordinator, playbackID: playback.id, url: playback.url,
                    resumePosition: playback.resumePosition, desiredPlayback: desiredPlayback
                )
                applyPictureMode()
            }
            .onChange(of: rate) { _, rate in coordinator.playbackRate = rate }
            .onChange(of: pictureMode) { applyPictureMode() }
            .onDisappear { controller.release(coordinator, playbackID: playback.id) }
    }

    private func applyPictureMode() {
        guard model.playback?.id == playback.id, controller.playbackID == playback.id,
              let layer = coordinator.playerLayer else { return }
        let mode = pictureMode.contentMode
        if layer.player.contentMode != mode { layer.player.contentMode = mode }
        if layer.subtitleView.contentMode != mode { layer.subtitleView.contentMode = mode }
    }
}

#else

struct TVShortDramaPlayerView: View {
    let room: LiveModel
    let onExit: () -> Void
    var body: some View {
        VStack(spacing: 30) {
            Text("当前播放器不支持短剧播放").font(.title)
            Button("返回", action: onExit)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black)
    }
}

#endif
