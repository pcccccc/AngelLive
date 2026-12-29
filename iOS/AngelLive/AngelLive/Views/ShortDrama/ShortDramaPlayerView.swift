import SwiftUI
import AngelLiveCore

#if canImport(KSPlayer)
import UIKit
import AngelLiveDependencies
import KSPlayerUI

/// Episode resolution and completion policy stay in the model.
struct ShortDramaPlayerView: View {
    static let episodeSwipeAxisRatio: CGFloat = 1.3

    let room: LiveModel
    let presentsOverSource: Bool

    @State private var playbackModel: ShortDramaPlaybackModel
    @State private var playbackController = KSShortDramaPlayerController()
    @StateObject private var session = KSPlayerPlaybackSession(
        role: .primary,
        supportedGlobalCapabilities: [.audioFocus],
        allowsAudioMixing: true
    )
    @State var isPlaying = false
    @State private var playbackTimeline = OnDemandTimeline()
    @State var videoNaturalSize: CGSize?
    @State var playbackIsSeekable = false
    @State var seek: ShortDramaScrub?
    @State private var orientationController: ShortDramaOrientationController
    @State private(set) var controlsVisible = true
    @State var isLocked = false
    @State private var controlsHideID = UUID()
    @State var playbackRate: Float = 1
    @State var panel: ShortDramaPanel?
    @State private(set) var latestPanelMetrics: ShortDramaPanelMetrics?
    @State var resumeAfterPanel = false
    @State var resumeSelectedEpisodeAfterPanel = false
    @State var panelPlaybackID: UUID?
    @State var panelTransitioning = false
    @State private(set) var isLeavingPage = false
    @State var wasPlayingBeforeBackground = false
    @State private(set) var boundaryMessage: String?
    @State private var boundaryMessageToken = UUID()
    @State private(set) var readyPlaybackID: UUID?
    @State private var swipeRegion = ShortDramaEpisodeSwipeRegion()
    @State var episodeSwipeGesture = ShortDramaEpisodeSwipeGestureState()
    @State var episodeSwipeSettlementOffset: CGFloat = 0
    @State var episodeSwipeSettlementOpacity = 1.0
    @State var episodeSwipeTransitioning = false
    @State var episodeSwipeSelecting = false
    @State private var swipeToken = UUID()
    @State var episodeSwipeHoldActive = false
    @State var episodeSwipeHoldTask: Task<Void, Never>?
    @State private var panelToken = UUID()
    @ScaledMetric(relativeTo: .headline) var titleFontSize: CGFloat = 17
    @AccessibilityFocusState var accessibilityFocus: ShortDramaAccessibilityFocus?
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.appWindowContext) private var windowContext
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(\.displayScale) var displayScale

    // File extensions share the private storage without making @State defaults eager.
    var model: ShortDramaPlaybackModel { playbackModel }
    var orientation: ShortDramaOrientationController { orientationController }
    var playbackSession: KSPlayerPlaybackSession { session }
    var playerController: KSShortDramaPlayerController { playbackController }
    var timeline: OnDemandTimeline { playbackTimeline }
    var episodeSwipeRegion: ShortDramaEpisodeSwipeRegion { swipeRegion }
    var episodeSwipeToken: UUID {
        get { swipeToken }
        nonmutating set { swipeToken = newValue }
    }
    var panelAnimationToken: UUID {
        get { panelToken }
        nonmutating set { panelToken = newValue }
    }
    var isSeeking: Bool { seek != nil }
    var seekCommitInFlight: Bool { seek?.isTracking == false }
    var isPictureSeeking: Bool {
        if case .picture = seek?.source { return seek?.isTracking == true }
        return false
    }
    var isScrubbing: Bool { timeline.scrub.isScrubbing }

    init(room: LiveModel, presentsOverSource: Bool) {
        self.room = room
        self.presentsOverSource = presentsOverSource
        _playbackModel = State(initialValue: ShortDramaPlaybackModel(room: room))
        _orientationController = State(initialValue: ShortDramaOrientationController(
            startsInLandscape: PlatformHostBehavior.declaredOrientation(for: room) == .landscape
        ))
    }

    var exitsLandscapeFullscreen: Bool {
        verticalSizeClass == .compact && orientation.permitsOrientationRequests
    }

    private var allowsPageSwipe: Bool {
        // A picture scrub is owned by the page pan itself. Disabling its recognizer here would cancel it.
        scenePhase == .active && !isLocked && !isLeavingPage && controlsAvailable && (!isSeeking || isPictureSeeking)
    }

    var body: some View {
        GeometryReader { geometry in
            let panelMetrics = ShortDramaPanelMetrics(
                containerSize: geometry.size,
                safeLeading: geometry.safeAreaInsets.leading, safeTrailing: geometry.safeAreaInsets.trailing
            )
            let landscape = panelMetrics.isLandscape
            let landscapeLayout = landscape ? LandscapePlayerLayout(
                geometry: geometry, window: windowContext?.window, direction: layoutDirection
            ) : nil
            let portraitInsets = portraitChromeInsets(geometry: geometry, window: windowContext?.window)
            let overlayInset = PlayerChrome.inset
            let videoCenterOffset = PlayerChromeLayoutGeometry.shortDramaStageCenterOffset(
                isLandscape: landscape,
                safeTop: geometry.safeAreaInsets.top,
                safeBottom: geometry.safeAreaInsets.bottom
            )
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
                            safeTop: geometry.safeAreaInsets.top,
                            centerOffset: videoCenterOffset
                        )
                    }

                    if !landscape {
                        // Straddle the video edge with the full UIKit hit region.
                        // The 16 pt gap starts at the visible track, inside that region.
                        let trackToTitle = 16 - (ShortDramaProgressSlider.hitHeight - ShortDramaProgressSlider.visibleTrackHeight) / 2
                        VStack(spacing: trackToTitle) {
                            progressControl(
                                portraitGeometry: geometry,
                                portraitEdgeInset: portraitInsets.horizontal
                            )
                            regularControls(portraitDock(metrics: panelMetrics))
                                .padding(.horizontal, portraitInsets.horizontal)
                        }
                        .padding(.bottom, portraitInsets.physicalBottom)
                    }
                }
                .frame(
                    width: geometry.size.width,
                    height: landscape ? geometry.size.height : geometry.size.height + geometry.safeAreaInsets.bottom,
                    alignment: .topLeading
                )
                .frame(height: geometry.size.height, alignment: .top)

                if let layout = landscapeLayout {
                    landscapeControls(metrics: panelMetrics, layout: layout)
                        .ignoresSafeArea(.container)
                } else {
                    regularControls(topControls(metrics: panelMetrics))
                        .excludingPlayerPan(.top)
                        .padding(.top, overlayInset)
                        .padding(.horizontal, portraitInsets.horizontal)
                }

                panelOverlay(metrics: panelMetrics)
                    .ignoresSafeArea(.container)
                    .zIndex(10)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .modifier(PlayerStatusBar(isLandscapeFullscreen: landscape))
            .defersSystemGestures(on: landscapeLayout?.defersSystemGestures == true
                && model.playback != nil && model.errorMessage == nil && controlsAvailable ? .all : [])
            .background(Color.black.ignoresSafeArea())
            .background { ShortDramaWindowProbe(controller: orientation) }
            .onAppear {
                latestPanelMetrics = panelMetrics
            }
            .onChange(of: panelMetrics) { previous, _ in
                latestPanelMetrics = panelMetrics
                if previous.isLandscape != landscape, panel != nil, !panelTransitioning {
                    updatePanelPlayback(landscape: landscape)
                }
                if !landscape { isLocked = false }
                orientation.geometryDidChange()
                showControls()
                cancelSeek()
                cancelEpisodeSwipe()
            }
            .modifier(PlayerPagePan(
                route: swipeRoute,
                mode: .shortDrama(
                    ready: isCurrentPlaybackReady && !model.isLoading && controlsAcceptInput,
                    seekable: canSeek, duration: timeline.seekDuration
                )
            ))
            .modifier(PlayerBackSwipe(
                enabled: allowsPageSwipe && !isSeeking,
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
            }
        }
        .onChange(of: model.playback?.id) { oldValue, newValue in
            if oldValue != newValue {
                resetTimeline()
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
            resetTimeline()
            orientation.restore()
            panelAnimationToken = UUID()
            panelTransitioning = false
            invalidateEpisodeSwipe()
            model.cancel()
            playerController.stop()
            playbackSession.invalidate(releasingResources: false)
        }
    }

    func handlePlaybackReady(_ playbackID: UUID) {
        guard model.playback?.id == playbackID,
              playerController.playbackID == playbackID else { return }
        model.playbackReady(id: playbackID, duration: playerController.timeSample(for: playbackID)?.duration ?? 0)
        readyPlaybackID = playbackID
    }

    func handlePlayingChanged(_ playbackID: UUID, isPlaying: Bool) {
        guard model.playback?.id == playbackID,
              playerController.playbackID == playbackID else { return }
        self.isPlaying = isPlaying
        if !isPlaying { persistCurrentProgress() }
    }

    private func finishSwipeReturn() {
        if exitsLandscapeFullscreen {
            orientation.exitLandscape()
            return
        }

        dismiss()
    }

    var isHorizontalVideo: Bool {
        guard let videoNaturalSize else { return false }
        return videoNaturalSize.width > videoNaturalSize.height
    }

    var controlsAvailable: Bool { panel == nil && !panelTransitioning }

    var controlsAcceptInput: Bool { !episodeSwipeHoldActive && !episodeSwipeTransitioning }

    var showsControls: Bool { controlsVisible && controlsAvailable && !isScrubbing && !isLocked }

    var canInteractWithProgress: Bool {
        scenePhase == .active && !isLocked && !isLeavingPage && !isPictureSeeking
            && isCurrentPlaybackReady && !model.isLoading && controlsAvailable && controlsAcceptInput && canSeek
    }

    private var shouldAutoHideControls: Bool {
        controlsVisible && controlsAvailable && controlsAcceptInput
            && scenePhase == .active && isPlaying && !isSeeking && !isLocked && !UIAccessibility.isVoiceOverRunning
    }

    func showControls() {
        controlsVisible = true
        controlsHideID = UUID()
    }

    func togglePlayback() {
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

    func retry() {
        playerController.setDesiredPlayback(scenePhase == .active, applyImmediately: false)
        if let id = model.selectedEpisodeID {
            Task { await model.selectEpisode(id: id) }
        } else {
            Task { await model.load() }
        }
    }

    func showBoundary(_ message: String) {
        let token = UUID()
        boundaryMessageToken = token
        boundaryMessage = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard boundaryMessageToken == token else { return }
            boundaryMessage = nil
        }
    }

    private func handleScenePhase(_ phase: ScenePhase) {
        if phase != .active { persistCurrentProgress() }
        switch phase {
        case .background:
            let playbackIntent = (panel != nil || panelTransitioning)
                ? resumeAfterPanel || resumeSelectedEpisodeAfterPanel
                : playerController.wantsPlayback
            wasPlayingBeforeBackground = seek?.resume ?? (wasPlayingBeforeBackground || playbackIntent)
            cancelSeek()
            cancelEpisodeSwipe()
            playerController.pause()
        case .active:
            guard wasPlayingBeforeBackground else { return }
            wasPlayingBeforeBackground = false
            guard !isSeeking, !model.hasFinished else { return }
            if panel != nil || panelTransitioning {
                if !panelTransitioning { updatePanelPlayback(landscape: latestPanelMetrics?.isLandscape == true) }
                return
            }
            playerController.play()
        case .inactive:
            if let seek {
                wasPlayingBeforeBackground = seek.resume
                cancelSeek()
            }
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

private struct PlaybackObservationKey: Equatable {
    let playbackID: UUID?
    let isActive: Bool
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
