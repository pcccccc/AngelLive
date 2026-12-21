import SwiftUI
import SharedAssets
import AngelLiveCore

#if canImport(KSPlayer)
import UIKit
import Observation
import AngelLiveDependencies
import KSPlayer
import KSPlayerUI
import Kingfisher

/// FullUI short-drama playback. Episode resolution and completion policy stay in the model.
struct ShortDramaPlayerView: View {
    private static let portraitDockFill = Color(.sRGB, white: 0.12)
    private static let episodeSwipeAxisRatio: CGFloat = 1.3

    let room: LiveModel
    let presentsOverSource: Bool

    @State private var model: ShortDramaPlaybackModel
    @State private var playerController = KSShortDramaPlayerController()
    @StateObject private var playbackSession = KSPlayerPlaybackSession(
        role: .primary,
        supportedGlobalCapabilities: [.audioFocus],
        allowsAudioMixing: true
    )
    @State private var isPlaying = false
    @State private var timeline = ShortDramaTimeline()
    @State private var videoNaturalSize: CGSize?
    @State private var isSeeking = false
    @State private var seekPlaybackID: UUID?
    @State private var resumeAfterSeek = false
    @State private var seekOriginTime = 0.0
    @State private var seekRequestID = UUID()
    @State private var seekCommitInFlight = false
    @State private var orientation: ShortDramaOrientationController
    @State private var controlsVisible = true
    @State private var isLocked = false
    @State private var controlsHideID = UUID()
    @State private var playbackRate: Float = 1
    @State private var panel: ShortDramaPanel?
    @State private var latestPanelMetrics: ShortDramaPanelMetrics?
    @State private var panelVisibleHeight: CGFloat = 0
    @State private var panelPresentationOpacity = 0.0
    @State private var panelTargetDetent: ShortDramaPanelDetent = .medium
    @State private var panelDragStartHeight: CGFloat?
    @State private var panelDragStartDetent: ShortDramaPanelDetent?
    @State private var resumeAfterPanel = false
    @State private var resumeSelectedEpisodeAfterPanel = false
    @State private var panelPlaybackID: UUID?
    @State private var panelTransitioning = false
    @State private var isLeavingPage = false
    @State private var wasPlayingBeforeBackground = false
    @State private var boundaryMessage: String?
    @State private var boundaryMessageToken = UUID()
    @State private var readyPlaybackID: UUID?
    @State private var episodeSwipeRegion = ShortDramaEpisodeSwipeRegion()
    @State private var episodeSwipeGesture = ShortDramaEpisodeSwipeGestureState()
    @State private var episodeSwipeSettlementOffset: CGFloat = 0
    @State private var episodeSwipeSettlementOpacity = 1.0
    @State private var episodeSwipeTransitioning = false
    @State private var episodeSwipeSelecting = false
    @State private var episodeSwipeToken = UUID()
    @State private var episodeSwipeHoldActive = false
    @State private var episodeSwipeHoldTask: Task<Void, Never>?
    @State private var panelAnimationToken = UUID()
    @ScaledMetric(relativeTo: .headline) private var titleFontSize: CGFloat = 17
    @AccessibilityFocusState private var accessibilityFocus: ShortDramaAccessibilityFocus?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.fullUIWindowContext) private var windowContext
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale

    init(room: LiveModel, presentsOverSource: Bool) {
        self.room = room
        self.presentsOverSource = presentsOverSource
        _model = State(initialValue: ShortDramaPlaybackModel(room: room))
        _orientation = State(initialValue: ShortDramaOrientationController(
            startsInLandscape: PlatformHostBehavior.declaredOrientation(for: room) == .landscape
        ))
    }

    private var exitsLandscapeFullscreen: Bool {
        verticalSizeClass == .compact && orientation.permitsOrientationRequests
    }

    private var allowsPageSwipe: Bool {
        scenePhase == .active && !isLocked && !isLeavingPage && panel == nil && !panelTransitioning && !isSeeking
    }

    var body: some View {
        GeometryReader { geometry in
            let panelMetrics = ShortDramaPanelMetrics(
                containerSize: geometry.size,
                isRegularWidth: horizontalSizeClass == .regular
            )
            let landscape = geometry.size.width > geometry.size.height
            let landscapeLayout = landscape ? FullUILandscapePlayerLayout(
                geometry: geometry, window: windowContext?.window, direction: layoutDirection
            ) : nil
            let dockInset = controlEdgeInset(geometry: geometry)
            let overlayInset = FullUIPlayerChrome.inset
            let videoCenterOffset = landscape ? (geometry.safeAreaInsets.bottom - geometry.safeAreaInsets.top) / 2 : 0
            let swipeRoute: PlayerPagePan.Route? = if allowsPageSwipe {
                { direction, start, window, back in routeSwipe(direction, start, window, back) }
            } else {
                nil
            }

            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()

                VStack(spacing: landscape ? 0 : -ShortDramaProgressSlider.hitHeight / 2) {
                    GeometryReader { videoGeometry in
                        videoRegion(
                            size: videoGeometry.size,
                            landscape: landscape,
                            centerOffset: videoCenterOffset
                        )
                    }

                    if !landscape {
                        // Straddle the video edge with the full UIKit hit region.
                        // The 16 pt gap starts at the visible track, inside that region.
                        let trackToTitle = 16 - (ShortDramaProgressSlider.hitHeight - ShortDramaProgressSlider.visibleTrackHeight) / 2
                        VStack(spacing: trackToTitle) {
                            progressControl(portraitGeometry: geometry)
                            regularControls(portraitDock(metrics: panelMetrics))
                                .padding(.horizontal, dockInset)
                        }
                        .padding(.bottom, dockInset)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)

                if let layout = landscapeLayout {
                    landscapeControls(metrics: panelMetrics, layout: layout)
                        .ignoresSafeArea(.container)
                } else {
                    regularControls(topControls(metrics: panelMetrics))
                        .padding([.top, .horizontal], overlayInset)
                }

                panelOverlay(metrics: panelMetrics, bottomInset: geometry.safeAreaInsets.bottom)
                    .frame(width: geometry.size.width, height: geometry.size.height + geometry.safeAreaInsets.bottom, alignment: .bottom)
                    .frame(height: geometry.size.height, alignment: .top)
                    .zIndex(10)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .modifier(FullUIPlayerStatusBar(isLandscapeFullscreen: landscape))
            .defersSystemGestures(on: landscapeLayout?.defersSystemGestures == true
                && model.playback != nil && model.errorMessage == nil && controlsAvailable ? .all : [])
            .background(Color.black.ignoresSafeArea())
            .background { ShortDramaWindowProbe(controller: orientation) }
            .onAppear {
                latestPanelMetrics = panelMetrics
            }
            .onChange(of: panelMetrics) { _, _ in
                latestPanelMetrics = panelMetrics
                if !landscape { isLocked = false }
                orientation.geometryDidChange()
                showControls()
                cancelSeek()
                cancelEpisodeSwipe()
                cancelPanelDetentDrag(using: panelMetrics)
            }
            .modifier(PlayerPagePan(
                route: swipeRoute,
                verticalRatio: Self.episodeSwipeAxisRatio
            ))
            .modifier(PlayerBackSwipe(
                enabled: allowsPageSwipe,
                width: geometry.size.width + geometry.safeAreaInsets.leading + geometry.safeAreaInsets.trailing,
                exitsFullscreen: exitsLandscapeFullscreen,
                revealsRoomList: presentsOverSource && !exitsLandscapeFullscreen,
                onReturn: finishSwipeReturn
            ))
        }
        .environment(\.colorScheme, .dark)
        .toolbar(.hidden, for: .navigationBar)
        .interactiveDismissDisabled()
        .onChange(of: panel?.id) { _, newValue in
            guard let newValue else { return }
            Task { @MainActor in
                await Task.yield()
                switch newValue {
                case ShortDramaPanel.episodes.id: accessibilityFocus = .episodesTitle
                case ShortDramaPanel.settings.id: accessibilityFocus = .settingsTitle
                default: break
                }
            }
        }
        .task {
            playbackSession.activate()
            if model.episodes.isEmpty, !model.isLoading, model.errorMessage == nil {
                await model.load()
            }
        }
        .task(id: PlaybackObservationKey(playbackID: model.playback?.id, isActive: scenePhase == .active)) {
            await observePlaybackTime(isActive: scenePhase == .active)
        }
        .onChange(of: playbackRate) { _, newValue in
            playerController.setRate(newValue)
            showControls()
        }
        .onChange(of: videoNaturalSize) { _, _ in
            if videoNaturalSize != nil { orientation.setLandscapeAllowed(isHorizontalVideo) }
        }
        .onChange(of: isPlaying) { _, _ in showControls() }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)) { _ in
            showControls()
        }
        .onChange(of: orientation.errorMessage) { _, message in
            if let message { showBoundary(message) }
        }
        .onChange(of: model.progressWarning) { _, message in
            if let message { showBoundary(message) }
        }
        .task(id: controlsHideID) {
            guard shouldAutoHideControls else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard !Task.isCancelled, shouldAutoHideControls else { return }
            controlsVisible = false
        }
        .onChange(of: scenePhase) { _, phase in
            handleScenePhase(phase)
            if phase == .active {
                showControls()
            } else if let latestPanelMetrics {
                cancelPanelDetentDrag(using: latestPanelMetrics)
            }
        }
        .onChange(of: model.playback?.id) { oldValue, newValue in
            if oldValue != newValue {
                seekRequestID = UUID()
                isSeeking = false
                seekCommitInFlight = false
                seekPlaybackID = nil
                timeline.preview.cancel()
                videoNaturalSize = nil
                showControls()
            }
            if readyPlaybackID != newValue {
                readyPlaybackID = nil
                isPlaying = false
            }
            if newValue == nil, model.isLoading, episodeSwipeSelecting {
                resetEpisodeSwipeVisualsAfterSelectionStarts()
            }
        }
        .onDisappear {
            persistCurrentProgress()
            isLeavingPage = true
            seekRequestID = UUID()
            timeline.preview.cancel()
            orientation.restore()
            panelAnimationToken = UUID()
            panelTransitioning = false
            panelDragStartHeight = nil
            panelDragStartDetent = nil
            panelVisibleHeight = 0
            panelPresentationOpacity = 0
            panelTargetDetent = .closed
            invalidateEpisodeSwipe()
            model.cancel()
            playerController.stop()
            playbackSession.invalidate(releasingResources: false)
        }
    }

    private func videoRegion(
        size: CGSize,
        landscape: Bool,
        centerOffset: CGFloat
    ) -> some View {
        ZStack {
            GeometryReader { mediaGeometry in
                playbackSurface(in: mediaGeometry.size)
                    .offset(y: playbackSurfaceOffset)
                    .opacity(playbackSurfaceOpacity)
                    .accessibilityHidden(panel != nil || panelTransitioning)
            }
            .ignoresSafeArea(.container, edges: .all)

            episodeInteractionLayer(
                availableHeight: size.height,
                landscape: landscape
            )
            .allowsHitTesting(
                !isLocked && panel == nil
                    && !panelTransitioning
                    && !episodeSwipeTransitioning
                    && isCurrentPlaybackReady
            )
            .accessibilityHidden(
                isLocked || panel != nil
                    || panelTransitioning
                    || !isCurrentPlaybackReady
            )

            if !landscape, isHorizontalVideo, isCurrentPlaybackReady, orientation.permitsOrientationRequests {
                GeometryReader { mediaGeometry in
                    let viewport = mediaGeometry.size
                    let videoBottom = (viewport.height + fittedVideoSize(in: viewport).height) / 2

                    regularControls(fullscreenButton)
                        .padding(.top, videoBottom + 16)
                        .frame(maxWidth: .infinity)
                        .offset(y: playbackSurfaceOffset)
                        .opacity(playbackSurfaceOpacity)
                }
                .ignoresSafeArea(.container, edges: .all)
            }

            Group {
                if !isLocked, model.errorMessage == nil,
                   let playbackID = model.playback?.id,
                   (!playerController.wantsPlayback || (readyPlaybackID == playbackID && !isPlaying)),
                   !episodeSwipeHoldActive,
                   !episodeSwipeTransitioning,
                   !isSeeking,
                   panel == nil,
                   !panelTransitioning {
                    Button(action: togglePlayback) {
                        KubaiLineIcon(.play, progress: 0, size: 26, strokeWidth: 2.2, variant: .fill, color: .white)
                            .accessibilityHidden(true)
                            .offset(x: 1)
                            .frame(width: 56, height: 56)
                            .fullUIPlayerGlass(in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(model.hasFinished ? "重播本集" : "继续播放")
                    .accessibilityHint(model.hasFinished ? "双击从头重播本集" : "双击从当前进度继续播放")
                    .transition(.opacity)
                }
            }
            .offset(y: centerOffset)
            .animation(FullUIPlayerChrome.visibilityAnimation(!isScrubbing, reduceMotion: reduceMotion), value: isScrubbing)
            .zIndex(2)

            ZStack {
                if isScrubbing {
                    ShortDramaSeekReadout(timeline: timeline, isHorizontalVideo: isHorizontalVideo)
                        .transition(.opacity)
                }
            }
            .offset(y: centerOffset)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .animation(
                FullUIPlayerChrome.visibilityAnimation(isScrubbing, reduceMotion: reduceMotion),
                value: isScrubbing
            )

            if !isLocked, let boundaryMessage {
                Text(boundaryMessage)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.black.opacity(0.66), in: Capsule())
                    .accessibilityAddTraits(.updatesFrequently)
                    .transition(reduceMotion ? .identity : .opacity)
                    .zIndex(3)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func playbackSurface(in viewport: CGSize) -> some View {
        let fittedSize = fittedVideoSize(in: viewport)

        return ZStack(alignment: playbackSurfaceAlignment) {
            coverBackground

            if let playback = model.playback {
                ShortDramaPlayerSurface(
                    playback: playback,
                    playbackRate: playbackRate,
                    desiredPlayback: playerController.wantsPlayback,
                    model: model,
                    controller: playerController,
                    playbackSession: playbackSession,
                    onReady: handlePlaybackReady,
                    onPlayingChanged: handlePlayingChanged,
                    onVideoSize: { playbackID, size in
                        guard model.playback?.id == playbackID,
                              playerController.playbackID == playbackID else { return }
                        if videoNaturalSize != size {
                            videoNaturalSize = size
                        }
                    }
                )
                .id(playback.id)
                .frame(width: fittedSize.width, height: fittedSize.height)
                .opacity(readyPlaybackID == playback.id ? 1 : 0)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: model.playback?.id)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: readyPlaybackID)
        .overlay {
            ZStack {
                if isPreparingPlayback {
                    preparingOverlay
                        .transition(reduceMotion ? .identity : .asymmetric(insertion: .identity, removal: .opacity))
                } else if model.errorMessage != nil || model.playback == nil {
                    loadState
                        .transition(.identity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isPreparingPlayback)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: playbackSurfaceAlignment)
        .background(Color.black)
    }

    private func fittedVideoSize(in viewport: CGSize) -> CGSize {
        guard let videoNaturalSize,
              videoNaturalSize.width.isFinite, videoNaturalSize.height.isFinite,
              videoNaturalSize.width > 1, videoNaturalSize.height > 1 else {
            return viewport
        }

        let aspectRatio = videoNaturalSize.width / videoNaturalSize.height
        guard aspectRatio.isFinite, aspectRatio > 0 else { return viewport }
        let width = min(viewport.width, viewport.height * aspectRatio)
        return CGSize(width: width, height: width / aspectRatio)
    }

    private var playbackSurfaceAlignment: Alignment {
        guard let videoNaturalSize,
              videoNaturalSize.width.isFinite, videoNaturalSize.height.isFinite,
              videoNaturalSize.width > 1, videoNaturalSize.height > 1,
              videoNaturalSize.width > videoNaturalSize.height else {
            return .bottom
        }
        return .center
    }

    private var isPreparingPlayback: Bool {
        guard model.errorMessage == nil else { return false }
        if model.isLoading { return true }
        guard let playbackID = model.playback?.id else { return false }
        return readyPlaybackID != playbackID
    }

    private var isCurrentPlaybackReady: Bool {
        guard model.errorMessage == nil, let playbackID = model.playback?.id else { return false }
        return readyPlaybackID == playbackID
    }

    private var preparingEpisodeMessage: String {
        if let episode = model.selectedEpisode {
            return "正在准备第 \(episode.number) 集"
        }
        return "正在加载剧集"
    }

    private var coverBackground: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                if let url = URL(string: room.roomCover), !room.roomCover.isEmpty {
                    // The dimmed background uses one pixel budget throughout rotation and window resizing.
                    let maxEdge = 1536 / displayScale
                    KFImage.fullUIDownsampled(url, size: CGSize(width: maxEdge, height: maxEdge), displayScale: displayScale)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                }
            }
            .overlay(Color.black.opacity(isPreparingPlayback ? 0.58 : 1))
        }
        .accessibilityHidden(true)
    }

    private var preparingOverlay: some View {
        VStack(spacing: 14) {
            ProgressView().tint(.white).fullUIArcLoadingStyle(size: 42, lineWidth: 1.8)
            Text(preparingEpisodeMessage)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.9))
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .background(.black.opacity(0.48), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(preparingEpisodeMessage)
        .allowsHitTesting(false)
    }

    private func episodeInteractionLayer(availableHeight: CGFloat, landscape: Bool) -> some View {
        let progressOverlap = !landscape && canInteractWithProgress ? ShortDramaProgressSlider.hitHeight / 2 : 0

        return Color.clear
            .frame(height: max(0, availableHeight - progressOverlap))
            .background {
                ShortDramaEpisodeSwipeAnchor(region: episodeSwipeRegion, availableHeight: availableHeight)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if controlsVisible { togglePlayback() }
                showControls()
            }
            .accessibilityLabel(isPlaying ? "暂停播放" : "继续播放")
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("双击暂停或继续；使用上下集无障碍操作切换剧集")
            .accessibilityAction(.default, togglePlayback)
            .accessibilityAction(named: Text("上一集")) { changeEpisode(by: -1) }
            .accessibilityAction(named: Text("下一集")) { changeEpisode(by: 1) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func routeSwipe(
        _ direction: PlayerPagePan.Direction, _ start: CGPoint, _ window: UIWindow, _ back: PlayerPanAction?
    ) -> PlayerPanAction? {
        if direction == .back { return back }
        guard direction == .vertical, isCurrentPlaybackReady, !episodeSwipeTransitioning,
              let height = episodeSwipeRegion.height(at: start, in: window) else { return nil }
        return PlayerPanAction(
            kind: .episode, axis: .vertical,
            begin: { translation in
                beginEpisodeSwipeHold()
                updateEpisodeSwipe(translation, availableHeight: height)
            },
            update: { updateEpisodeSwipe($0, availableHeight: height) },
            canEnd: { abs($0.y) > abs($0.x) * Self.episodeSwipeAxisRatio },
            end: { finishEpisodeSwipe($0, velocity: $1, availableHeight: height) },
            cancel: cancelEpisodeDrag
        )
    }

    private func updateEpisodeSwipe(_ translation: CGFloat, availableHeight: CGFloat) {
        guard episodeSwipeHoldActive, !episodeSwipeTransitioning else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            episodeSwipeGesture = ShortDramaEpisodeSwipeGestureState(
                isVerticalLocked: true,
                rawVerticalTranslation: translation,
                verticalOffset: episodeSwipeDragOffset(translation, availableHeight: availableHeight)
            )
        }
    }

    private var playbackSurfaceOffset: CGFloat {
        guard !reduceMotion else { return 0 }
        if episodeSwipeTransitioning { return episodeSwipeSettlementOffset }
        return episodeSwipeGesture.isVerticalLocked ? episodeSwipeGesture.verticalOffset : 0
    }

    private var playbackSurfaceOpacity: Double {
        if episodeSwipeTransitioning { return episodeSwipeSettlementOpacity }
        guard reduceMotion, episodeSwipeGesture.isVerticalLocked else { return 1 }
        let fade = min(abs(episodeSwipeGesture.rawVerticalTranslation) / 800, 0.15)
        return 1 - fade
    }

    private func episodeSwipeDragOffset(_ translation: CGFloat, availableHeight: CGFloat) -> CGFloat {
        guard !reduceMotion, translation != 0 else { return 0 }
        let direction = translation < 0 ? 1 : -1
        guard targetEpisode(for: direction) != nil else {
            let damped = min(32, abs(translation) * 0.22)
            return translation < 0 ? -damped : damped
        }
        let limit = max(0, availableHeight)
        return min(max(translation, -limit), limit)
    }

    private func targetEpisode(for direction: Int) -> ShortDramaEpisode? {
        guard let id = model.selectedEpisodeID,
              let index = model.episodes.firstIndex(where: { $0.id == id }) else { return nil }
        let targetIndex = index + direction
        guard model.episodes.indices.contains(targetIndex) else { return nil }
        return model.episodes[targetIndex]
    }

    private func beginEpisodeSwipeHold() {
        guard !episodeSwipeHoldActive else { return }
        episodeSwipeHoldActive = true
        let model = model
        episodeSwipeHoldTask = Task { @MainActor in
            await model.setEpisodeSwipeActive(true)
        }
    }

    private func releaseEpisodeSwipeHold() async {
        guard episodeSwipeHoldActive else { return }
        let holdTask = episodeSwipeHoldTask
        await holdTask?.value
        guard !isLeavingPage else { return }
        await model.setEpisodeSwipeActive(false)
        episodeSwipeHoldTask = nil
        episodeSwipeHoldActive = false
    }

    private func finishEpisodeSwipe(_ translation: CGFloat, velocity: CGFloat, availableHeight: CGFloat) {
        guard !isLeavingPage,
              panel == nil,
              !panelTransitioning,
              !episodeSwipeTransitioning,
              episodeSwipeGesture.isVerticalLocked else { return }
        updateEpisodeSwipe(translation, availableHeight: availableHeight)
        defer { episodeSwipeGesture = .zero }

        let direction = translation < 0 ? 1 : -1
        let magnitude = abs(translation)
        let minimumDistance = min(120, max(0, availableHeight) * 0.18)
        let sameDirectionFlick = magnitude >= 28
            && abs(velocity) >= 650
            && velocity.sign == translation.sign
        let commits = magnitude >= minimumDistance || sameDirectionFlick
        let currentOffset = episodeSwipeGesture.verticalOffset

        guard let target = targetEpisode(for: direction) else {
            if commits {
                settleEpisodeSwipeBack(
                    from: currentOffset,
                    message: direction < 0 ? "已经是第一集" : "已经是最后一集"
                )
            } else {
                settleEpisodeSwipeBack(from: currentOffset, message: nil)
            }
            return
        }

        guard commits else {
            settleEpisodeSwipeBack(from: currentOffset, message: nil)
            return
        }
        commitEpisodeSwipe(
            target: target,
            direction: direction,
            startingOffset: currentOffset,
            availableHeight: availableHeight
        )
    }

    private func cancelEpisodeDrag() {
        guard !isLeavingPage, !episodeSwipeTransitioning, episodeSwipeGesture.isVerticalLocked else { return }
        settleEpisodeSwipeBack(from: episodeSwipeGesture.verticalOffset, message: nil)
        episodeSwipeGesture = .zero
    }

    private func settleEpisodeSwipeBack(from offset: CGFloat, message: String?) {
        let startingOpacity = playbackSurfaceOpacity
        let token = UUID()
        episodeSwipeToken = token
        episodeSwipeTransitioning = true
        withTransaction(Transaction(animation: nil)) {
            episodeSwipeSettlementOffset = offset
            episodeSwipeSettlementOpacity = startingOpacity
        }
        let animation: Animation = reduceMotion
            ? .easeOut(duration: 0.12)
            : .spring(duration: 0.28, bounce: 0.08)
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            episodeSwipeSettlementOffset = 0
            episodeSwipeSettlementOpacity = 1
        } completion: {
            guard episodeSwipeToken == token, !isLeavingPage else { return }
            Task { @MainActor in
                await releaseEpisodeSwipeHold()
                guard episodeSwipeToken == token, !isLeavingPage else { return }
                episodeSwipeTransitioning = false
                if let message { showBoundary(message) }
            }
        }
    }

    private func commitEpisodeSwipe(
        target: ShortDramaEpisode,
        direction: Int,
        startingOffset: CGFloat,
        availableHeight: CGFloat
    ) {
        let token = UUID()
        episodeSwipeToken = token
        episodeSwipeTransitioning = true
        episodeSwipeSelecting = false
        let startingOpacity = playbackSurfaceOpacity
        withTransaction(Transaction(animation: nil)) {
            episodeSwipeSettlementOffset = startingOffset
            episodeSwipeSettlementOpacity = startingOpacity
        }

        let animation: Animation = reduceMotion ? .easeOut(duration: 0.15) : .easeOut(duration: 0.22)
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            if reduceMotion {
                episodeSwipeSettlementOpacity = 0
            } else {
                episodeSwipeSettlementOffset = direction > 0
                    ? -max(availableHeight, abs(startingOffset))
                    : max(availableHeight, abs(startingOffset))
            }
        } completion: {
            guard episodeSwipeToken == token, !isLeavingPage else { return }
            Task { @MainActor in
                guard episodeSwipeToken == token, !isLeavingPage else { return }
                episodeSwipeSelecting = true
                await episodeSwipeHoldTask?.value
                guard episodeSwipeToken == token, !isLeavingPage else { return }
                playerController.setDesiredPlayback(scenePhase == .active, applyImmediately: false)
                await model.selectEpisode(id: target.id)
                guard episodeSwipeToken == token, !isLeavingPage else { return }
                await releaseEpisodeSwipeHold()
                guard episodeSwipeToken == token, !isLeavingPage else { return }
                episodeSwipeSelecting = false
                episodeSwipeTransitioning = false
                withTransaction(Transaction(animation: nil)) {
                    episodeSwipeSettlementOffset = 0
                    episodeSwipeSettlementOpacity = 1
                }
            }
        }
    }

    private func resetEpisodeSwipeVisualsAfterSelectionStarts() {
        withTransaction(Transaction(animation: nil)) {
            episodeSwipeSettlementOffset = 0
            episodeSwipeSettlementOpacity = 1
        }
    }

    private func cancelEpisodeSwipe() {
        guard episodeSwipeTransitioning || episodeSwipeHoldActive || episodeSwipeGesture.isVerticalLocked else { return }
        invalidateEpisodeSwipe()
        guard episodeSwipeHoldActive else { return }
        episodeSwipeTransitioning = true
        let token = episodeSwipeToken
        Task { @MainActor in
            await releaseEpisodeSwipeHold()
            guard episodeSwipeToken == token, !isLeavingPage else { return }
            episodeSwipeTransitioning = false
        }
    }

    private func invalidateEpisodeSwipe() {
        episodeSwipeToken = UUID()
        episodeSwipeSelecting = false
        episodeSwipeTransitioning = false
        withTransaction(Transaction(animation: nil)) {
            episodeSwipeGesture = .zero
            episodeSwipeSettlementOffset = 0
            episodeSwipeSettlementOpacity = 1
        }
    }

    private func handlePlaybackReady(_ playbackID: UUID) {
        guard model.playback?.id == playbackID,
              playerController.playbackID == playbackID else { return }
        model.playbackReady(id: playbackID, duration: playerController.timeSample(for: playbackID)?.duration ?? 0)
        readyPlaybackID = playbackID
    }

    private func handlePlayingChanged(_ playbackID: UUID, isPlaying: Bool) {
        guard model.playback?.id == playbackID,
              playerController.playbackID == playbackID else { return }
        self.isPlaying = isPlaying
        if !isPlaying { persistCurrentProgress() }
    }

    @ViewBuilder
    private var loadState: some View {
        if model.isLoading {
            VStack(spacing: 14) {
                ProgressView().tint(.white).fullUIArcLoadingStyle(size: 42, lineWidth: 1.8)
                Text(model.selectedEpisode.map { "正在准备第 \($0.number) 集" } ?? "正在加载剧集")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.82))
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("正在加载短剧")
        } else if let error = model.errorMessage {
            stateMessage(
                icon: .triangleAlert,
                title: "暂时无法播放",
                message: error,
                buttonTitle: "重试",
                action: retry
            )
        } else {
            stateMessage(
                icon: .film,
                title: "暂无可播放剧集",
                message: "请稍后重试，或返回剧目列表。",
                buttonTitle: "重新加载",
                action: { Task { await model.load() } }
            )
        }
    }

    private func stateMessage(
        icon: KubaiLineName,
        title: String,
        message: String,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 14) {
            KubaiLineIcon(icon, progress: 0, size: 32, strokeWidth: 2.0, color: .white.opacity(0.72))
                .accessibilityHidden(true)
            Text(title).font(.headline).foregroundStyle(.white)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.68))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(buttonTitle, action: action)
                .font(.body.weight(.semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 20)
                .frame(minHeight: 44)
                .background(.white, in: Capsule())
                .buttonStyle(.plain)
                .padding(.top, 4)
        }
        .padding(28)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }

    private func finishSwipeReturn() {
        if exitsLandscapeFullscreen {
            orientation.exitLandscape()
            return
        }

        dismiss()
    }

    private func topControls(metrics: ShortDramaPanelMetrics, centersBackSymbol: Bool = false) -> some View {
        HStack {
            FullUIPlayerBackButton(centersSymbol: centersBackSymbol, label: exitsLandscapeFullscreen ? "退出全屏" : "返回") {
                if exitsLandscapeFullscreen {
                    orientation.exitLandscape()
                } else {
                    dismiss()
                }
            }

            Spacer()

            Menu {
                Button("播放设置", systemImage: "slider.horizontal.3") {
                    present(.settings, metrics: metrics)
                }
            } label: {
                KubaiLineIcon(.moreHorizontal, progress: 0, size: 21, strokeWidth: 2.2, color: .white)
                    .accessibilityHidden(true)
                    .fullUIPlayerCircularControl()
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放设置")
            .accessibilityFocused($accessibilityFocus, equals: .settingsTrigger)
        }
    }

    private var fullscreenButton: some View {
        Button {
            orientation.enterLandscape()
        } label: {
            Label {
                Text("全屏观看")
                    .font(.system(size: 15, weight: .semibold))
            } icon: {
                KubaiLineIcon(.maximize, progress: 0, size: 18, strokeWidth: 2.1, color: .white)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(height: FullUIPlayerChrome.controlSize)
            .fullUIPlayerGlass(in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func portraitDock(metrics: ShortDramaPanelMetrics) -> some View {
        VStack(spacing: 0) {
            episodeMetadata
                .padding(.bottom, 12)
            bottomButtons(metrics: metrics, landscape: false)
        }
        .accessibilityElement(children: .contain)
    }

    private func landscapeControls(metrics: ShortDramaPanelMetrics, layout: FullUILandscapePlayerLayout) -> some View {
        GeometryReader { geometry in
            if !isLocked {
                VStack(spacing: 0) {
                    regularControls(topControls(metrics: metrics, centersBackSymbol: true))
                    Spacer(minLength: 0)
                    VStack(spacing: FullUILandscapePlayerLayout.progressGap) {
                        progressControl()
                        regularControls(
                            bottomButtons(metrics: metrics, landscape: true)
                                .fullUIPlayerGlassContainer(spacing: 0)
                        )
                    }
                }
                .padding(layout.insets)
            }

            if isLocked || (showsControls && controlsAcceptInput) {
                FullUILandscapePlayerLock(isLocked: isLocked) {
                    isLocked.toggle()
                    showControls()
                }
                .position(x: layout.lockInset + FullUIPlayerChrome.controlSize / 2, y: geometry.size.height / 2)
            }
        }
        .overlay(alignment: .top) {
            FullUILandscapePlayerStatus(isVisible: showsControls)
        }
    }

    private func bottomButtons(metrics: ShortDramaPanelMetrics, landscape: Bool) -> some View {
        HStack(spacing: 8) {
            episodeDock(metrics: metrics, landscape: landscape)
                .frame(maxWidth: landscape ? 240 : .infinity)
            if landscape { Spacer(minLength: 8) }
            quickRateButton(landscape: landscape)
        }
        .frame(maxWidth: .infinity)
    }

    private func regularControls(_ content: some View) -> some View {
        content
            .opacity(showsControls ? 1 : 0)
            .allowsHitTesting(showsControls && controlsAcceptInput)
            .accessibilityHidden(!showsControls || !controlsAcceptInput)
            .animation(
                FullUIPlayerChrome.visibilityAnimation(showsControls, reduceMotion: reduceMotion),
                value: showsControls
            )
    }

    private func progressControl(portraitGeometry: GeometryProxy? = nil) -> some View {
        ShortDramaProgressControl(
            timeline: timeline, portraitGeometry: portraitGeometry,
            controlsAvailable: controlsAvailable, controlsVisible: controlsVisible,
            canInteractWithProgress: canInteractWithProgress, isSeeking: isSeeking, isScrubbing: isScrubbing,
            beginSeek: beginSeek, updatePreview: updateSeekPreview, commitSeek: commitSeek, cancelSeek: cancelSeek
        )
    }

    @ViewBuilder private var episodeMetadata: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    episodeTitle
                    episodeCount
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    episodeTitle
                    Spacer(minLength: 8)
                    episodeCount
                }
            }
        }
        .frame(minHeight: 24, alignment: .leading)
        .fullUIPlayerMediaText()
    }

    private var episodeTitle: some View {
            Text(room.roomTitle.isEmpty ? room.userName : room.roomTitle)
                .font(.system(size: titleFontSize, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var episodeCount: some View {
            if let episode = model.selectedEpisode {
                Text("第 \(episode.number) 集 / 可播 \(model.episodes.count) 集")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                    .accessibilityLabel("第 \(episode.number) 集，可播 \(model.episodes.count) 集")
            }
    }

    private func episodeDock(metrics: ShortDramaPanelMetrics, landscape: Bool) -> some View {
        Button {
            present(.episodes, metrics: metrics)
        } label: {
            HStack(spacing: 8) {
                Label {
                    Text("选集")
                        .font(.subheadline.weight(.semibold))
                } icon: {
                    KubaiLineIcon(.list, progress: 0, size: 19, strokeWidth: 2.1, color: .white)
                        .accessibilityHidden(true)
                }
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(landscape ? 0.74 : 1))
            }
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .frame(height: FullUIPlayerChrome.controlSize)
            .background {
                if landscape {
                    Color.clear.fullUIPlayerGlass(in: Capsule())
                } else {
                    Capsule().fill(Self.portraitDockFill)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(episodeDockAccessibilityLabel)
        .accessibilityHint("打开分集列表")
        .accessibilityFocused($accessibilityFocus, equals: .episodesTrigger)
    }

    private func quickRateButton(landscape: Bool) -> some View {
        let rateText = ShortDramaRateLabel.text(for: playbackRate)
        let nextRateText = ShortDramaRateLabel.text(for: ShortDramaRateLabel.nextCycleRate(after: playbackRate))
        let diameter = FullUIPlayerChrome.controlSize

        return Button {
            playbackRate = ShortDramaRateLabel.nextCycleRate(after: playbackRate)
        } label: {
            Text(rateText)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .contentTransition(.numericText())
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: playbackRate)
                .padding(.horizontal, 4)
                .frame(width: diameter, height: diameter)
                .background {
                    if landscape {
                        Color.clear.fullUIPlayerCircularControl()
                    } else {
                        Circle().fill(Self.portraitDockFill)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("倍速，当前\(rateText)")
        .accessibilityHint("点按切换倍速至\(nextRateText)")
        .accessibilityFocused($accessibilityFocus, equals: .speedTrigger)
    }

    private var episodeDockAccessibilityLabel: String {
        guard let episode = model.selectedEpisode else { return "选择剧集" }
        return "选集，第 \(episode.number) 集，可播 \(model.episodes.count) 集"
    }

    private var canSeek: Bool {
        !seekCommitInFlight && timeline.canSeek && playerController.isSeekable(for: model.playback?.id)
    }

    private var isHorizontalVideo: Bool {
        guard let videoNaturalSize else { return false }
        return videoNaturalSize.width > videoNaturalSize.height
    }

    private var isScrubbing: Bool { isSeeking && !seekCommitInFlight }

    private var controlsAvailable: Bool { panel == nil && !panelTransitioning }

    private var controlsAcceptInput: Bool { !episodeSwipeHoldActive && !episodeSwipeTransitioning }

    private var showsControls: Bool { controlsVisible && controlsAvailable && !isScrubbing && !isLocked }

    private var canInteractWithProgress: Bool {
        controlsVisible && controlsAvailable && controlsAcceptInput && canSeek && !isLocked
    }

    private var shouldAutoHideControls: Bool {
        controlsVisible && controlsAvailable && controlsAcceptInput
            && scenePhase == .active && isPlaying && !isSeeking && !isLocked && !UIAccessibility.isVoiceOverRunning
    }

    private func controlEdgeInset(geometry: GeometryProxy) -> CGFloat {
        if #available(iOS 27.0, *),
           let corners = geometry.concentricCornerRadii(in: CGRect(
               x: -geometry.safeAreaInsets.leading,
               y: -geometry.safeAreaInsets.top,
               width: geometry.size.width + geometry.safeAreaInsets.leading + geometry.safeAreaInsets.trailing,
               height: geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom
           )) {
            let radius = max(corners.bottomLeading, corners.bottomTrailing)
            if radius > 0 {
                // Keep the approved compact inset on displays with larger corners.
                // Exact concentricity there would leave an oversized empty border.
                return min(22, max(8, radius - FullUIPlayerChrome.controlSize / 2))
            }
        }
        return 22
    }

    private func showControls() {
        controlsVisible = true
        controlsHideID = UUID()
    }

    private func beginSeek() {
        guard !isSeeking, canSeek, let id = model.playback?.id,
              model.beginScrubbing(playbackID: id) else { return }
        seekRequestID = UUID()
        seekPlaybackID = id
        seekOriginTime = timeline.currentTime
        resumeAfterSeek = playerController.wantsPlayback && !model.hasFinished
        isSeeking = true
        playerController.pause()
        showControls()
        updateSeekPreview(timeline.seekValue)
    }

    private func updateSeekPreview(_ value: Double) {
        guard isScrubbing, let playback = model.playback, seekPlaybackID == playback.id else { return }
        timeline.preview.update(id: playback.id, url: playback.url, quality: playback.quality, targetTime: value)
    }

    private func commitSeek(_ value: Double) {
        // Accessibility adjustments commit directly without a touch-down event.
        if !isSeeking { beginSeek() }
        guard isSeeking, !seekCommitInFlight, let id = seekPlaybackID else { return }
        let sampledDuration = timeline.duration
        let target = min(max(value, 0), sampledDuration)
        let shouldResume = resumeAfterSeek
        let token = seekRequestID
        seekCommitInFlight = true
        timeline.seekValue = target
        timeline.preview.endScrubbing()
        Task { @MainActor in
            let succeeded = await playerController.seek(to: target, playbackID: id)
            guard !isLeavingPage, seekRequestID == token, model.playback?.id == id else { return }
            if scenePhase == .active { wasPlayingBeforeBackground = false }
            let canResume = shouldResume && !playerController.playbackHasFailed(for: id)
            // Completing an EOF seek may select the next episode before this await
            // returns. That new surface must inherit the saved intent immediately.
            playerController.setDesiredPlayback(canResume && scenePhase == .active, applyImmediately: false)
            await model.completeScrubbing(
                playbackID: id, targetTime: target, duration: sampledDuration,
                seekSucceeded: succeeded, resumePlayback: canResume
            )
            guard !isLeavingPage, seekRequestID == token else { return }
            if model.playback?.id == id, model.hasFinished { playerController.pause() }
            seekCommitInFlight = false
            isSeeking = false
            seekPlaybackID = nil
            if succeeded {
                timeline.currentTime = target
                timeline.seekValue = target
            } else {
                timeline.seekValue = timeline.currentTime
                showBoundary("未能调整播放进度，请重试")
            }
            if canResume, scenePhase == .active, !model.hasFinished, panel == nil {
                playerController.play()
            }
            showControls()
        }
    }

    private func cancelSeek() {
        guard isSeeking, !seekCommitInFlight, let id = seekPlaybackID else { return }
        let shouldResume = resumeAfterSeek
        let token = UUID()
        seekRequestID = token
        seekCommitInFlight = true
        isSeeking = false
        seekPlaybackID = nil
        timeline.seekValue = seekOriginTime
        timeline.preview.endScrubbing()
        Task { @MainActor in
            guard !isLeavingPage, seekRequestID == token, model.playback?.id == id else { return }
            if scenePhase == .active { wasPlayingBeforeBackground = false }
            playerController.setDesiredPlayback(shouldResume && scenePhase == .active, applyImmediately: false)
            await model.completeScrubbing(
                playbackID: id, targetTime: nil, duration: timeline.duration,
                seekSucceeded: false, resumePlayback: shouldResume
            )
            guard !isLeavingPage, seekRequestID == token else { return }
            if model.playback?.id == id, model.hasFinished { playerController.pause() }
            seekCommitInFlight = false
            if shouldResume, scenePhase == .active, !model.hasFinished, panel == nil {
                playerController.play()
            }
        }
        showControls()
    }

    @ViewBuilder
    private func panelContent(metrics: ShortDramaPanelMetrics) -> some View {
        if let selectedPanel = panel {
            HStack(spacing: 8) {
                Text(selectedPanel == .episodes ? "选集" : "播放设置")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($accessibilityFocus, equals: selectedPanel == .episodes ? .episodesTitle : .settingsTitle)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .shortDramaPanelDragRegion(
                        onChanged: { updatePanelDetentDrag($0, metrics: metrics) },
                        onEnded: { finishPanelDetentDrag($0, metrics: metrics) },
                        onCancelled: { cancelActivePanelDetentDrag(using: metrics) }
                    )
                if #available(iOS 26.0, *) {
                    Button(role: .close, action: dismissPanel)
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.large)
                } else {
                    Button("关闭", systemImage: "xmark", action: dismissPanel)
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
            switch selectedPanel {
            case .episodes:
                ShortDramaEpisodesPanelContent(
                    room: room,
                    model: model,
                    onSelect: chooseEpisode,
                    onHeaderDragChanged: { updatePanelDetentDrag($0, metrics: metrics) },
                    onHeaderDragEnded: { finishPanelDetentDrag($0, metrics: metrics) },
                    onHeaderDragCancelled: { cancelActivePanelDetentDrag(using: metrics) },
                    availableWidth: metrics.panelWidth,
                    presentationSettled: !panelTransitioning,
                    animateCurrentEpisode: resumeAfterPanel
                        && !model.hasFinished
                        && scenePhase == .active
                        && !reduceMotion
                )
                .padding(.bottom, 24)
            case .settings:
                ShortDramaSettingsPanelContent(
                    playbackRate: $playbackRate,
                    autoplay: Binding(get: { model.autoplay }, set: { model.autoplay = $0 }),
                    availableWidth: metrics.panelWidth
                )
                .padding(.bottom, 24)
            }
        }
    }

    private func panelOverlay(metrics: ShortDramaPanelMetrics, bottomInset: CGFloat) -> some View {
        let dimOpacity = panel == nil ? 0 : 0.28 * panelPresentationOpacity

        return ShortDramaDetentPanel(
            isPresented: panel != nil,
            isInteractive: !panelTransitioning,
            visibleHeight: panelVisibleHeight,
            presentationOpacity: panelPresentationOpacity,
            width: metrics.panelWidth,
            bottomInset: bottomInset,
            dimOpacity: dimOpacity,
            onDismiss: dismissPanel,
            onToggleDetent: { togglePanelDetent(using: metrics) },
            onDragChanged: { updatePanelDetentDrag($0, metrics: metrics) },
            onDragEnded: { finishPanelDetentDrag($0, metrics: metrics) },
            onDragCancelled: { cancelActivePanelDetentDrag(using: metrics) }
        ) {
            VStack(spacing: 0) { panelContent(metrics: metrics) }
        }
    }

    private func updatePanelDetentDrag(_ value: DragGesture.Value, metrics: ShortDramaPanelMetrics) {
        guard panel != nil,
              !panelTransitioning,
              !isLeavingPage else { return }

        if panelDragStartHeight == nil {
            guard abs(value.translation.height) > abs(value.translation.width) * 1.3 else { return }
            panelDragStartHeight = panelVisibleHeight
            panelDragStartDetent = panelTargetDetent
        }
        guard let startHeight = panelDragStartHeight,
              let startDetent = panelDragStartDetent else { return }
        let minimumHeight = startDetent == .large && metrics.hasDistinctDetents ? metrics.mediumHeight : 0
        let maximumHeight = metrics.largeHeight
        withTransaction(Transaction(animation: nil)) {
            panelVisibleHeight = min(maximumHeight, max(minimumHeight, startHeight - value.translation.height))
        }
    }

    private func finishPanelDetentDrag(_ value: DragGesture.Value, metrics: ShortDramaPanelMetrics) {
        guard let startingDetent = panelDragStartDetent,
              panel != nil,
              !panelTransitioning,
              !isLeavingPage else {
            panelDragStartHeight = nil
            panelDragStartDetent = nil
            return
        }

        panelDragStartHeight = nil
        panelDragStartDetent = nil
        let translation = value.translation.height
        let downwardFling = translation >= 24 && value.velocity.height >= 650
        let upwardFling = translation <= -24 && value.velocity.height <= -650
        let detentThreshold = min(100, max(1, (metrics.largeHeight - metrics.mediumHeight) * 0.35))

        switch startingDetent {
        case .medium:
            if metrics.hasDistinctDetents && (translation <= -detentThreshold || upwardFling) {
                settlePanel(at: .large, metrics: metrics)
            } else if translation >= 80 || downwardFling {
                dismissPanel()
            } else {
                settlePanel(at: .medium, metrics: metrics)
            }
        case .large:
            if metrics.hasDistinctDetents && (translation >= detentThreshold || downwardFling) {
                settlePanel(at: .medium, metrics: metrics)
            } else if !metrics.hasDistinctDetents && (translation >= 80 || downwardFling) {
                dismissPanel()
            } else {
                settlePanel(at: metrics.hasDistinctDetents ? .large : .medium, metrics: metrics)
            }
        case .closed:
            panelVisibleHeight = 0
        }
    }

    private func cancelPanelDetentDrag(using metrics: ShortDramaPanelMetrics) {
        panelDragStartHeight = nil
        panelDragStartDetent = nil
        guard panel != nil, panelTargetDetent != .closed else { return }
        withTransaction(Transaction(animation: nil)) {
            panelVisibleHeight = panelTargetDetent.height(using: metrics)
        }
    }

    private func cancelActivePanelDetentDrag(using metrics: ShortDramaPanelMetrics) {
        guard let startingDetent = panelDragStartDetent,
              panel != nil,
              !panelTransitioning,
              !isLeavingPage else { return }
        panelDragStartHeight = nil
        panelDragStartDetent = nil
        settlePanel(at: startingDetent, metrics: metrics)
    }

    private func togglePanelDetent(using metrics: ShortDramaPanelMetrics) {
        guard !panelTransitioning, metrics.hasDistinctDetents else { return }
        settlePanel(at: panelTargetDetent == .large ? .medium : .large, metrics: metrics)
    }

    private func settlePanel(at detent: ShortDramaPanelDetent, metrics: ShortDramaPanelMetrics) {
        guard panel != nil else { return }
        panelTransitioning = true
        panelTargetDetent = detent
        panelAnimationToken = UUID()
        let token = panelAnimationToken
        withAnimation(panelDetentAnimation, completionCriteria: .logicallyComplete) {
            panelVisibleHeight = detent.height(using: metrics)
        } completion: {
            guard panelAnimationToken == token, !isLeavingPage else { return }
            panelTransitioning = false
        }
    }

    private func present(_ selectedPanel: ShortDramaPanel, metrics: ShortDramaPanelMetrics) {
        guard panel == nil,
              !isSeeking,
              !panelTransitioning,
              !episodeSwipeHoldActive,
              !episodeSwipeTransitioning else { return }
        panelAnimationToken = UUID()
        panelDragStartHeight = nil
        panelDragStartDetent = nil
        panelTransitioning = true
        resumeAfterPanel = playerController.wantsPlayback && scenePhase == .active
        panelPlaybackID = model.playback?.id
        playerController.pause()
        let token = panelAnimationToken
        Task { @MainActor in
            await model.setEpisodesPresented(true)
            guard !isLeavingPage, panelAnimationToken == token else { return }
            let currentMetrics = latestPanelMetrics ?? metrics
            panel = selectedPanel
            panelTargetDetent = dynamicTypeSize.isAccessibilitySize && currentMetrics.hasDistinctDetents ? .large : .medium
            if reduceMotion {
                withTransaction(Transaction(animation: nil)) {
                    panelVisibleHeight = panelTargetDetent.height(using: currentMetrics)
                }
            }
            withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.28), completionCriteria: .logicallyComplete) {
                if !reduceMotion {
                    panelVisibleHeight = panelTargetDetent.height(using: currentMetrics)
                }
                panelPresentationOpacity = 1
            } completion: {
                guard panelAnimationToken == token, !isLeavingPage else { return }
                panelTransitioning = false
            }
        }
    }

    private func dismissPanel() {
        guard let closingPanel = panel, !panelTransitioning else { return }
        panelTransitioning = true
        panelTargetDetent = .closed
        panelDragStartHeight = nil
        panelDragStartDetent = nil
        panelAnimationToken = UUID()
        let token = panelAnimationToken
        let animation = reduceMotion ? Animation.easeOut(duration: 0.15) : .smooth(duration: 0.28)
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            panelPresentationOpacity = 0
            if !reduceMotion {
                panelVisibleHeight = 0
            }
        } completion: {
            guard panelAnimationToken == token, !isLeavingPage else { return }
            withTransaction(Transaction(animation: nil)) {
                panelVisibleHeight = 0
                panel = nil
            }
            Task { @MainActor in
                await handlePanelDismissal(closedPanel: closingPanel)
            }
        }
    }

    private func handlePanelDismissal(closedPanel: ShortDramaPanel) async {
        guard !isLeavingPage else { return }
        await model.setEpisodesPresented(false)
        panelVisibleHeight = 0
        panelTargetDetent = .closed
        panelDragStartHeight = nil
        panelDragStartDetent = nil
        panelTransitioning = false
        showControls()
        guard !isLeavingPage else { return }
        if resumeSelectedEpisodeAfterPanel {
            resumeSelectedEpisodeAfterPanel = false
            resumeAfterPanel = false
            panelPlaybackID = nil
            if scenePhase == .active {
                playerController.setDesiredPlayback(true)
                wasPlayingBeforeBackground = false
            } else {
                wasPlayingBeforeBackground = true
            }
            restoreAccessibilityFocus(for: closedPanel)
            return
        }
        let canResumeSameEpisode = resumeAfterPanel
            && panelPlaybackID == model.playback?.id
            && !model.hasFinished
            && (panelPlaybackID != nil || model.isLoading)
        let canResumeFollowingEpisode = resumeAfterPanel
            && panelPlaybackID != model.playback?.id
            && !model.hasFinished
            && model.selectedEpisodeID != nil
            && (model.playback != nil || model.isLoading)
        resumeAfterPanel = false
        panelPlaybackID = nil
        let shouldResume = canResumeSameEpisode || canResumeFollowingEpisode
        if shouldResume {
            if scenePhase == .active {
                playerController.play()
                wasPlayingBeforeBackground = false
            } else {
                wasPlayingBeforeBackground = true
            }
        } else {
            wasPlayingBeforeBackground = false
        }
        restoreAccessibilityFocus(for: closedPanel)
    }

    private func restoreAccessibilityFocus(for closedPanel: ShortDramaPanel) {
        switch closedPanel {
        case .episodes: accessibilityFocus = .episodesTrigger
        case .settings: accessibilityFocus = .settingsTrigger
        }
    }

    private func chooseEpisode(_ id: String) {
        let isSameActiveEpisode = id == model.selectedEpisodeID
            && (model.playback != nil || model.isLoading)
            && !model.hasFinished
        guard !isSameActiveEpisode else {
            dismissPanel()
            return
        }

        resumeAfterPanel = false
        resumeSelectedEpisodeAfterPanel = scenePhase == .active
        playerController.setDesiredPlayback(false, applyImmediately: false)
        dismissPanel()
        Task { @MainActor in
            await model.selectEpisode(id: id)
        }
    }

    private var panelDetentAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.28)
    }

    private func togglePlayback() {
        guard !isSeeking, !episodeSwipeHoldActive, !episodeSwipeTransitioning else { return }
        if model.hasFinished, let id = model.selectedEpisodeID {
            playerController.setDesiredPlayback(true, applyImmediately: false)
            Task { await model.selectEpisode(id: id) }
        } else if model.playback == nil, let id = model.selectedEpisodeID {
            playerController.setDesiredPlayback(true, applyImmediately: false)
            Task { await model.selectEpisode(id: id) }
        } else if isPlaying {
            playerController.pause()
        } else {
            playerController.play()
        }
    }

    private func retry() {
        playerController.setDesiredPlayback(scenePhase == .active, applyImmediately: false)
        if let id = model.selectedEpisodeID {
            Task { await model.selectEpisode(id: id) }
        } else {
            Task { await model.load() }
        }
    }

    private func changeEpisode(by offset: Int) {
        guard !isSeeking, !episodeSwipeHoldActive, !episodeSwipeTransitioning else { return }
        guard let id = model.selectedEpisodeID,
              let index = model.episodes.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard model.episodes.indices.contains(target) else {
            showBoundary(offset < 0 ? "已经是第一集" : "已经是最后一集")
            return
        }
        let next = model.episodes[target]
        guard next.id != id else { return }
        playerController.setDesiredPlayback(scenePhase == .active, applyImmediately: false)
        Task { await model.selectEpisode(id: next.id) }
    }

    private func showBoundary(_ message: String) {
        let token = UUID()
        boundaryMessageToken = token
        boundaryMessage = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard boundaryMessageToken == token else { return }
            boundaryMessage = nil
        }
    }

    private func observePlaybackTime(isActive: Bool) async {
        guard isActive, let id = model.playback?.id else {
            timeline.reset()
            isPlaying = false
            return
        }
        while !Task.isCancelled, !isLeavingPage, model.playback?.id == id {
            playerController.restoreIfPossible(model: model, onReady: handlePlaybackReady)
            if playerController.playbackID == id, let layer = playerController.coordinator?.playerLayer {
                if videoNaturalSize == nil, let size = PlayerVideoGeometry.readyNaturalSize(of: layer) {
                    videoNaturalSize = size
                }
                let status = playerController.playbackStatus(for: id)
                if isPlaying != status.isPlaying { handlePlayingChanged(id, isPlaying: status.isPlaying) }
            }
            if let sample = playerController.timeSample(for: id) {
                model.playbackReady(id: id, duration: sample.duration)
                let validDuration = sample.duration.isFinite && sample.duration > 0 ? sample.duration : 0
                let validCurrent = model.hasFinished ? validDuration
                    : (sample.current.isFinite ? max(sample.current, 0) : 0)
                if timeline.duration != validDuration { timeline.duration = validDuration }
                timeline.currentTime = validDuration > 0 ? min(validCurrent, validDuration) : validCurrent
                if !isSeeking {
                    timeline.seekValue = min(timeline.currentTime, max(validDuration, 1))
                    model.recordProgress(id: id, position: sample.current, duration: sample.duration)
                }
            }
            let seekable = timeline.duration > 0 && playerController.isSeekable(for: id)
            if timeline.canSeek != seekable { timeline.canSeek = seekable }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    private func handleScenePhase(_ phase: ScenePhase) {
        if phase != .active { persistCurrentProgress() }
        switch phase {
        case .background:
            wasPlayingBeforeBackground = isSeeking ? resumeAfterSeek : (
                (panel != nil || panelTransitioning)
                    ? resumeAfterPanel || resumeSelectedEpisodeAfterPanel
                    : playerController.wantsPlayback
            )
            cancelSeek()
            cancelEpisodeSwipe()
            playerController.pause()
        case .active:
            guard wasPlayingBeforeBackground else { return }
            guard !isSeeking else { return }
            wasPlayingBeforeBackground = false
            guard panel == nil, !model.hasFinished else { return }
            playerController.play()
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    private func persistCurrentProgress() {
        if !isSeeking, let id = model.playback?.id,
           let sample = playerController.timeSample(for: id) {
            model.recordProgress(id: id, position: sample.current, duration: sample.duration)
        }
        model.flushProgress()
    }
}

enum ShortDramaAccessibilityFocus: Hashable {
    case episodesTrigger
    case settingsTrigger
    case speedTrigger
    case episodesTitle
    case settingsTitle
}

enum ShortDramaPanel: String, Identifiable, Equatable {
    case episodes
    case settings

    var id: String { rawValue }
}

private struct PlaybackObservationKey: Equatable {
    let playbackID: UUID?
    let isActive: Bool
}

@MainActor
private final class ShortDramaEpisodeSwipeRegion {
    weak var view: UIView?
    var availableHeight: CGFloat = 0

    func height(at point: CGPoint, in window: UIWindow) -> CGFloat? {
        guard let view, view.window === window, view.bounds.contains(view.convert(point, from: window))
        else { return nil }
        return availableHeight
    }
}

private struct ShortDramaEpisodeSwipeAnchor: UIViewRepresentable {
    let region: ShortDramaEpisodeSwipeRegion
    let availableHeight: CGFloat

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        region.view = view
        region.availableHeight = availableHeight
    }
}

private struct ShortDramaEpisodeSwipeGestureState: Equatable {
    var isVerticalLocked = false
    var rawVerticalTranslation: CGFloat = 0
    var verticalOffset: CGFloat = 0

    static let zero = Self()
}

@MainActor
@Observable
private final class ShortDramaTimeline {
    var currentTime = 0.0
    var duration = 0.0
    var seekValue = 0.0
    var canSeek = false
    let preview = SeekPreviewModel()

    func reset() {
        currentTime = 0
        duration = 0
        seekValue = 0
        canSeek = false
    }
}

private struct ShortDramaSeekReadout: View {
    let timeline: ShortDramaTimeline
    let isHorizontalVideo: Bool

    var body: some View {
        FullUIPlayerSeekReadout(time: timeline.seekValue, duration: timeline.duration,
                                preview: timeline.preview.state, isHorizontalVideo: isHorizontalVideo)
    }
}

private struct ShortDramaProgressControl: View {
    let timeline: ShortDramaTimeline
    let portraitGeometry: GeometryProxy?
    let controlsAvailable: Bool
    let controlsVisible: Bool
    let canInteractWithProgress: Bool
    let isSeeking: Bool
    let isScrubbing: Bool
    let beginSeek: () -> Void
    let updatePreview: (Double) -> Void
    let commitSeek: (Double) -> Void
    let cancelSeek: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var timeline = timeline
        let landscape = portraitGeometry == nil
        let showsProgress = controlsAvailable && (controlsVisible || !landscape)
        let showsProgressControls = showsProgress && controlsVisible
        let visibilityAnimation: Animation? = !landscape && reduceMotion
            ? nil : FullUIPlayerChrome.visibilityAnimation(showsProgressControls, reduceMotion: reduceMotion)

        let displayedTime = isSeeking ? timeline.seekValue : timeline.currentTime
        let slider = ShortDramaProgressSlider(
            value: $timeline.seekValue,
            range: 0...max(timeline.duration, 1),
            isEnabled: canInteractWithProgress,
            accessibilityLabel: "播放进度",
            accessibilityValue: "\(fullUIPlayerTime(displayedTime)) / \(fullUIPlayerTime(timeline.duration))",
            onEditingChanged: { editing in
                if editing { beginSeek() }
            },
            onCommit: commitSeek,
            showsCompactTrack: !controlsVisible && !landscape,
            onCancel: cancelSeek
        )
        .frame(maxWidth: .infinity)

        Group {
            if let geometry = portraitGeometry {
                let safeArea = geometry.safeAreaInsets
                let fullSize = CGSize(
                    width: geometry.size.width + safeArea.leading + safeArea.trailing,
                    height: ShortDramaProgressSlider.hitHeight
                )
                PortraitProgressLayout(size: fullSize, safeArea: safeArea, controlsVisibility: controlsVisible ? 1 : 0) {
                    progressTime(timeline.currentTime)
                        .opacity(controlsVisible ? 1 : 0)
                    slider
                    progressTime(timeline.duration)
                        .opacity(controlsVisible ? 1 : 0)
                }
                // Expand the GeometryReader's safe-area width to the full viewport.
                .padding(EdgeInsets(
                    top: 0, leading: -safeArea.leading, bottom: 0, trailing: -safeArea.trailing
                ))
            } else {
                HStack(spacing: 8) {
                    progressTime(timeline.currentTime)
                    slider
                    progressTime(timeline.duration)
                }
            }
        }
        .frame(height: ShortDramaProgressSlider.hitHeight)
        .opacity(showsProgress ? 1 : 0)
        .allowsHitTesting(canInteractWithProgress)
        .accessibilityHidden(!canInteractWithProgress)
        .animation(visibilityAnimation, value: showsProgressControls)
        .onChange(of: timeline.seekValue) { _, value in
            if isScrubbing { updatePreview(value) }
        }
    }

    private struct PortraitProgressLayout: Layout {
        private static let edgeInset: CGFloat = 16
        private static let labelSpacing: CGFloat = 8

        let size: CGSize
        let safeArea: EdgeInsets
        var controlsVisibility: CGFloat

        var animatableData: CGFloat {
            get { controlsVisibility }
            set { controlsVisibility = newValue }
        }

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            size
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            let leading = safeArea.leading + Self.edgeInset
            let trailing = safeArea.trailing + Self.edgeInset
            let start = subviews[0]
            let end = subviews[2]
            let startWidth = start.sizeThatFits(.unspecified).width
            let endWidth = end.sizeThatFits(.unspecified).width
            let trackStart = bounds.minX + (leading + startWidth + Self.labelSpacing) * controlsVisibility
            let trackEnd = bounds.maxX - (trailing + endWidth + Self.labelSpacing) * controlsVisibility

            start.place(
                at: CGPoint(x: bounds.minX + leading, y: bounds.midY), anchor: .leading, proposal: .unspecified
            )
            subviews[1].place(
                at: CGPoint(x: trackStart, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(width: max(0, trackEnd - trackStart), height: bounds.height)
            )
            end.place(
                at: CGPoint(x: bounds.maxX - trailing, y: bounds.midY), anchor: .trailing, proposal: .unspecified
            )
        }
    }

    private func progressTime(_ time: Double) -> some View {
        FullUIPlayerTimeLabel(time: time)
            .opacity(isScrubbing ? 0 : 1)
            .animation(FullUIPlayerChrome.visibilityAnimation(!isScrubbing, reduceMotion: reduceMotion), value: isScrubbing)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct ShortDramaPlayerSurface: View {
    let playback: ShortDramaPlayback
    let playbackRate: Float
    let desiredPlayback: Bool
    let model: ShortDramaPlaybackModel
    let controller: KSShortDramaPlayerController
    let playbackSession: KSPlayerPlaybackSession
    let onReady: (UUID) -> Void
    let onPlayingChanged: (UUID, Bool) -> Void
    let onVideoSize: (UUID, CGSize) -> Void

    @StateObject private var coordinator = KSVideoPlayer.Coordinator()
    @State private var title = ""
    @StateObject private var options: FullUIOnDemandPlayerOptions
    @State private var didReportReady = false

    init(
        playback: ShortDramaPlayback,
        playbackRate: Float,
        desiredPlayback: Bool,
        model: ShortDramaPlaybackModel,
        controller: KSShortDramaPlayerController,
        playbackSession: KSPlayerPlaybackSession,
        onReady: @escaping (UUID) -> Void,
        onPlayingChanged: @escaping (UUID, Bool) -> Void,
        onVideoSize: @escaping (UUID, CGSize) -> Void
    ) {
        self.playback = playback
        self.playbackRate = playbackRate
        self.desiredPlayback = desiredPlayback
        self.model = model
        self.controller = controller
        self.playbackSession = playbackSession
        self.onReady = onReady
        self.onPlayingChanged = onPlayingChanged
        self.onVideoSize = onVideoSize

        _options = StateObject(wrappedValue: FullUIOnDemandPlayerOptions(
            quality: playback.quality, autoPlay: desiredPlayback && playback.resumePosition == nil,
            rate: playbackRate, requiresAccurateSeek: false
        ))
    }

    var body: some View {
        KSCorePlayerView(
            config: coordinator,
            url: playback.url,
            options: options.value,
            title: $title,
            subtitleDataSource: nil,
            onPlaybackStateChanged: handlePlayerState,
            onPlaybackFinished: handlePlaybackFinished
        )
        .background(Color.black)
        .onAppear {
            guard model.playback?.id == playback.id else { return }
            coordinator.playbackRate = playbackRate
            controller.attach(
                coordinator, playbackID: playback.id, url: playback.url,
                resumePosition: playback.resumePosition, desiredPlayback: desiredPlayback
            )
            if let layer = coordinator.playerLayer { handlePlayerState(layer, layer.state) }
        }
        .onChange(of: playbackRate) { _, newValue in
            coordinator.playbackRate = newValue
        }
        .onDisappear {
            controller.release(coordinator, playbackID: playback.id)
        }
    }

    private func handlePlayerState(_ layer: KSPlayerLayer, _ state: KSPlayerState) {
        guard model.playback?.id == playback.id,
              controller.playbackID == playback.id,
              layer === coordinator.playerLayer else { return }
        layer.player.contentMode = .scaleAspectFit
        playbackSession.attach(playerLayer: layer)
        playbackSession.activate()
        layer.player.playbackRate = playbackRate
        controller.synchronize(layer: layer, state: state, playbackID: playback.id)
        controller.restoreIfPossible(model: model, onReady: onReady)
        reportVideoSizeIfReady(from: layer)
        if !didReportReady && !controller.isRestoring(for: playback.id) && (
            state == .bufferFinished
                || ((state == .paused || state == .readyToPlay) && layer.player.loadState == .playable)
        ) {
            didReportReady = true
            onReady(playback.id)
        }
        onPlayingChanged(playback.id, controller.playbackStatus(for: playback.id).isPlaying)
    }

    private func reportVideoSizeIfReady(from layer: KSPlayerLayer) {
        guard let naturalSize = PlayerVideoGeometry.readyNaturalSize(of: layer) else { return }
        onVideoSize(playback.id, naturalSize)
    }

    private func handlePlaybackFinished(_ layer: KSPlayerLayer, _ error: Error?) {
        guard model.playback?.id == playback.id,
              controller.playbackID == playback.id,
              layer === coordinator.playerLayer else { return }
        switch controller.handlePlaybackFinished(layer: layer, playbackID: playback.id, error: error) {
        case .ignored:
            return
        case .forward(let playbackError):
            if let sample = controller.timeSample(for: playback.id) {
                model.recordProgress(id: playback.id, position: sample.current, duration: sample.duration)
            }
            onPlayingChanged(playback.id, false)
            Task { @MainActor in
                await model.playbackFinished(id: playback.id, error: playbackError)
                guard model.playback?.id == playback.id, controller.playbackID == playback.id,
                      layer === coordinator.playerLayer, model.hasFinished else { return }
                controller.pause()
            }
        }
    }
}

#else
struct ShortDramaPlayerView: View {
    let room: LiveModel
    let presentsOverSource: Bool

    var body: some View {
        LiveDetailPlayerView(viewModel: RoomInfoViewModel(room: room), presentsOverRoomList: presentsOverSource)
            .interactiveDismissDisabled()
    }
}
#endif
