#if canImport(KSPlayer)
import AngelLiveCore
import AngelLiveDependencies
import KSPlayer
import KSPlayerUI
import SwiftUI

extension ShortDramaPlayerView {
    func progressControl(
        portraitGeometry: GeometryProxy? = nil,
        portraitEdgeInset: CGFloat = PlayerChrome.inset,
        landscapeInsets: EdgeInsets = .init()
    ) -> some View {
        ShortDramaProgressControl(
            timeline: timeline, portraitGeometry: portraitGeometry, portraitEdgeInset: portraitEdgeInset,
            landscapeInsets: landscapeInsets, controlsAvailable: controlsAvailable, controlsVisible: controlsVisible,
            canInteractWithProgress: canInteractWithProgress, isScrubbing: isScrubbing,
            atEnd: model.hasFinished && !isSeeking,
            beginSeek: { beginSeek(from: .track) }, updatePreview: updateSeekPreview,
            commitSeek: commitTrackSeek, cancelSeek: { if seek?.source == .track { cancelSeek() } }
        )
        .excludingPlayerPan(.bottom)
    }

    var canSeek: Bool {
        !seekCommitInFlight && playbackIsSeekable && timeline.clock.hasDuration
            && playerController.isSeekable(for: model.playback?.id)
    }

    func resetTimeline() {
        seek = nil
        playbackIsSeekable = false
        timeline.reset()
    }

    func pictureSeekAction(width: CGFloat) -> PlayerPanAction? {
        guard width > 0, !isSeeking, canSeek, isCurrentPlaybackReady, controlsAcceptInput else { return nil }
        return PlayerPanAction(
            kind: .seek, axis: .horizontal,
            begin: { translation in
                beginSeek(from: .picture(width: width))
                updatePictureSeek(translation)
            },
            update: updatePictureSeek,
            end: { translation, _ in
                if isPictureSeeking { finishSeek(Double(translation)) }
            },
            cancel: { if isPictureSeeking { cancelSeek() } }
        )
    }

    private func beginSeek(from source: ShortDramaScrub.Source) {
        guard !isSeeking, canInteractWithProgress, let id = model.playback?.id,
              model.beginScrubbing(playbackID: id) else { return }
        let origin = playerController.timeSample(for: id)?.current ?? timeline.clock.elapsed
        timeline.scrub.beginScrub(at: origin.isFinite ? origin : timeline.clock.elapsed)
        seek = ShortDramaScrub(
            playbackID: id, resume: playerController.wantsPlayback && !model.hasFinished,
            source: source, origin: timeline.scrub.displayTime
        )
        playerController.pause()
        showControls()
    }

    private func updatePictureSeek(_ translation: CGFloat) {
        guard isPictureSeeking, let target = seek?.target(Double(translation), duration: timeline.seekDuration) else { return }
        timeline.scrub.updateScrub(to: target)
    }

    private func updateSeekPreview(_ value: Double) {
        guard isScrubbing, let playback = model.playback, seek?.playbackID == playback.id else { return }
        timeline.preview.update(id: playback.id, url: playback.url, quality: playback.quality, targetTime: value)
    }

    private func commitTrackSeek(_ value: Double) {
        // Accessibility adjustments commit directly without a touch-down event.
        if !isSeeking { beginSeek(from: .track) }
        if seek?.source == .track { finishSeek(value) }
    }

    func cancelSeek() {
        finishSeek(nil)
    }

    private func finishSeek(_ input: Double?) {
        guard isScrubbing, var request = seek, request.isTracking, model.playback?.id == request.playbackID else { return }
        let id = request.playbackID
        let sampledDuration = timeline.seekDuration
        let sampledTime = timeline.clock.elapsed
        let released = request.finish(at: scenePhase == .active && controlsAvailable && canSeek ? input : nil,
                                      duration: sampledDuration)
        seek = request
        let target: Double?
        if let released {
            timeline.scrub.updateScrub(to: released)
            target = timeline.scrub.commitScrub()
        } else {
            timeline.scrub.cancelScrub()
            target = nil
        }
        timeline.preview.endScrubbing()
        Task { @MainActor in
            guard !isLeavingPage, seek?.id == request.id, model.playback?.id == id else { return }
            var succeeded = false
            if let target { succeeded = await playerController.seek(to: target, playbackID: id) }
            guard !isLeavingPage, seek?.id == request.id, model.playback?.id == id else { return }
            let canResume = request.resume && !playerController.playbackHasFailed(for: id)
            // The scene can change while the seek awaits completion. Its current owner keeps the
            // resume intent until activation, including when releasing the hold selects another episode.
            playerController.setDesiredPlayback(canResume && !wasPlayingBeforeBackground, applyImmediately: false)
            await model.completeScrubbing(
                playbackID: id, targetTime: target, duration: sampledDuration,
                seekSucceeded: succeeded, resumePlayback: canResume
            )
            guard !isLeavingPage, seek?.id == request.id, model.playback?.id == id else { return }
            if model.hasFinished { playerController.pause() }
            seek = nil
            if target != nil && !succeeded {
                timeline.update(elapsed: model.hasFinished ? sampledDuration : sampledTime, duration: sampledDuration)
                showBoundary("未能调整播放进度，请重试")
            }
            if canResume, !wasPlayingBeforeBackground, !model.hasFinished, panel == nil {
                playerController.play()
            }
            showControls()
        }
    }

    func observePlaybackTime(isActive: Bool) async {
        guard !Task.isCancelled else { return }
        guard isActive, let id = model.playback?.id else {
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
            if !seekCommitInFlight, let sample = playerController.timeSample(for: id) {
                model.playbackReady(id: id, duration: sample.duration)
                timeline.update(elapsed: model.hasFinished ? sample.duration : sample.current, duration: sample.duration)
                if !isSeeking {
                    model.recordProgress(id: id, position: sample.current, duration: sample.duration)
                }
            }
            let seekable = timeline.clock.hasDuration && playerController.isSeekable(for: id)
            if playbackIsSeekable != seekable { playbackIsSeekable = seekable }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
    }
}

struct ShortDramaSeekReadout: View {
    let timeline: OnDemandTimeline
    let isHorizontalVideo: Bool

    var body: some View {
        PlayerSeekReadout(time: timeline.scrub.displayTime, duration: timeline.clock.duration,
                          preview: timeline.preview.state, isHorizontalVideo: isHorizontalVideo, isShortDrama: true)
    }
}

private struct ShortDramaProgressControl: View {
    private struct TrackBounds: PreferenceKey {
        static var defaultValue: Anchor<CGRect>? { nil }
        static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
            value = nextValue() ?? value
        }
    }

    let timeline: OnDemandTimeline
    let portraitGeometry: GeometryProxy?
    let portraitEdgeInset: CGFloat
    let landscapeInsets: EdgeInsets
    let controlsAvailable: Bool
    let controlsVisible: Bool
    let canInteractWithProgress: Bool
    let isScrubbing: Bool
    let atEnd: Bool
    let beginSeek: () -> Void
    let updatePreview: (Double) -> Void
    let commitSeek: (Double) -> Void
    let cancelSeek: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let landscape = portraitGeometry == nil
        let showsProgress = controlsAvailable && (controlsVisible || !landscape)
        let showsProgressControls = showsProgress && controlsVisible
        let visibilityAnimation: Animation? = !landscape && reduceMotion
            ? nil : PlayerChrome.visibilityAnimation(showsProgressControls, reduceMotion: reduceMotion)

        let displayedTime = atEnd ? timeline.seekDuration : timeline.scrub.displayTime
        let landscapeBaselineOffset = landscape
            ? PlayerChromeLayoutGeometry.ShortDramaLandscapeControlMetrics.progressBaselineOffset
            : 0
        let insets = portraitGeometry?.safeAreaInsets ?? landscapeInsets
        let edge = landscape ? 0 : portraitEdgeInset
        let interactive = showsProgress && canInteractWithProgress

        // Only the resting row needs label slots. Keep one stable full-width UIKit control
        // mounted while switching between that row and the shared scrub presentation.
        Color.clear
            .frame(height: ShortDramaProgressSlider.hitHeight)
            .overlay {
                if !isScrubbing {
                    restingRow(insets: insets, baselineOffset: landscapeBaselineOffset)
                }
            }
            .overlayPreferenceValue(TrackBounds.self) { anchor in
                GeometryReader { geometry in
                    let rail = PlayerChromeLayoutGeometry.ShortDramaScrubLayout(
                        size: geometry.size, leading: insets.leading + edge, trailing: insets.trailing + edge,
                        restingRail: anchor.map { geometry[$0] }
                    )
                    ShortDramaProgressSlider(
                        value: Binding(get: { displayedTime }, set: { timeline.scrub.updateScrub(to: $0) }),
                        range: 0...(timeline.clock.hasDuration ? timeline.seekDuration : 1),
                        isEnabled: interactive,
                        accessibilityLabel: "播放进度",
                        accessibilityValue: "\(playerTime(displayedTime)) / \(playerTime(timeline.clock.duration))",
                        onEditingChanged: { if $0 { beginSeek() } },
                        onCommit: commitSeek,
                        showsCompactTrack: !controlsVisible && !landscape,
                        visualBaselineOffset: landscapeBaselineOffset,
                        rail: rail, showsScrubFeedback: isScrubbing,
                        onCancel: cancelSeek
                    )
                    .frame(width: geometry.size.width, height: geometry.size.height)
                }
            }
            .padding(.leading, -insets.leading)
            .padding(.trailing, -insets.trailing)
            .opacity(showsProgress ? 1 : 0)
            .allowsHitTesting(interactive)
            .accessibilityHidden(!interactive)
            .animation(visibilityAnimation, value: showsProgressControls)
            .onChange(of: timeline.scrub.previewTime) { _, value in
                if let value { updatePreview(value) }
            }
    }

    @ViewBuilder
    private func restingRow(insets: EdgeInsets, baselineOffset: CGFloat) -> some View {
        let track = Color.clear.anchorPreference(key: TrackBounds.self, value: .bounds) { $0 }
        if let geometry = portraitGeometry {
            let safeArea = geometry.safeAreaInsets
            let fullSize = CGSize(
                width: geometry.size.width + safeArea.leading + safeArea.trailing,
                height: ShortDramaProgressSlider.hitHeight
            )
            PortraitProgressLayout(
                size: fullSize,
                safeArea: safeArea,
                edgeInset: portraitEdgeInset,
                controlsVisibility: controlsVisible ? 1 : 0
            ) {
                progressTime(timeline.clock.elapsed)
                    .opacity(controlsVisible ? 1 : 0)
                track
                progressTime(timeline.clock.duration)
                    .opacity(controlsVisible ? 1 : 0)
            }
        } else {
            HStack(spacing: 8) {
                progressTime(timeline.clock.elapsed)
                    .offset(x: -0.5, y: baselineOffset)
                track
                progressTime(timeline.clock.duration)
                    .offset(x: 1.0, y: baselineOffset)
            }
            .padding(.leading, insets.leading)
            .padding(.trailing, insets.trailing)
        }
    }

    private struct PortraitProgressLayout: Layout {
        private static let labelSpacing: CGFloat = 8
        private static let leadingOpticalOffset: CGFloat = -0.5
        private static let trailingOpticalOffset: CGFloat = 1.0

        let size: CGSize
        let safeArea: EdgeInsets
        let edgeInset: CGFloat
        var controlsVisibility: CGFloat

        var animatableData: CGFloat {
            get { controlsVisibility }
            set { controlsVisibility = newValue }
        }

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            size
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            let leading = safeArea.leading + edgeInset
            let trailing = safeArea.trailing + edgeInset
            let start = subviews[0]
            let end = subviews[2]
            let startWidth = start.sizeThatFits(.unspecified).width
            let endWidth = end.sizeThatFits(.unspecified).width
            let trackStart = bounds.minX + (leading + startWidth + Self.labelSpacing) * controlsVisibility
            let trackEnd = bounds.maxX - (trailing + endWidth + Self.labelSpacing) * controlsVisibility

            start.place(
                at: CGPoint(
                    x: bounds.minX + leading + Self.leadingOpticalOffset * controlsVisibility,
                    y: bounds.midY
                ),
                anchor: .leading,
                proposal: .unspecified
            )
            subviews[1].place(
                at: CGPoint(x: trackStart, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(width: max(0, trackEnd - trackStart), height: bounds.height)
            )
            end.place(
                at: CGPoint(
                    x: bounds.maxX - trailing + Self.trailingOpticalOffset * controlsVisibility,
                    y: bounds.midY
                ),
                anchor: .trailing,
                proposal: .unspecified
            )
        }
    }

    private func progressTime(_ time: Double) -> some View {
        PlayerTimeLabel(time: time)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
#endif
