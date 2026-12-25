#if canImport(KSPlayer)
import AngelLiveCore
import AngelLiveDependencies
import KSPlayer
import KSPlayerUI
import SwiftUI

extension ShortDramaPlayerView {
    func progressControl(
        portraitGeometry: GeometryProxy? = nil,
        portraitEdgeInset: CGFloat = PlayerChrome.inset
    ) -> some View {
        ShortDramaProgressControl(
            timeline: timeline, portraitGeometry: portraitGeometry, portraitEdgeInset: portraitEdgeInset,
            controlsAvailable: controlsAvailable, controlsVisible: controlsVisible,
            canInteractWithProgress: canInteractWithProgress, isScrubbing: isScrubbing,
            atEnd: model.hasFinished && !isSeeking,
            beginSeek: beginSeek, updatePreview: updateSeekPreview, commitSeek: commitSeek, cancelSeek: cancelSeek
        )
    }

    var canSeek: Bool {
        !seekCommitInFlight && playbackIsSeekable && playerController.isSeekable(for: model.playback?.id)
    }

    func resetTimeline() {
        seekRequestID = UUID()
        seekPlaybackID = nil
        seekCommitInFlight = false
        playbackIsSeekable = false
        timeline.reset()
    }

    private func beginSeek() {
        guard !isSeeking, canSeek, let id = model.playback?.id,
              model.beginScrubbing(playbackID: id) else { return }
        seekRequestID = UUID()
        seekPlaybackID = id
        resumeAfterSeek = playerController.wantsPlayback && !model.hasFinished
        let origin = playerController.timeSample(for: id)?.current ?? timeline.clock.elapsed
        timeline.scrub.beginScrub(at: origin.isFinite ? origin : timeline.clock.elapsed)
        playerController.pause()
        showControls()
        updateSeekPreview(timeline.scrub.displayTime)
    }

    private func updateSeekPreview(_ value: Double) {
        guard isScrubbing, let playback = model.playback, seekPlaybackID == playback.id else { return }
        timeline.preview.update(id: playback.id, url: playback.url, quality: playback.quality, targetTime: value)
    }

    private func commitSeek(_ value: Double) {
        // Accessibility adjustments commit directly without a touch-down event.
        if !isSeeking { beginSeek() }
        guard isScrubbing, let id = seekPlaybackID, model.playback?.id == id else { return }
        let sampledDuration = timeline.seekDuration
        let sampledTime = timeline.clock.elapsed
        timeline.scrub.updateScrub(to: value)
        let target = timeline.scrub.commitScrub()
        let shouldResume = resumeAfterSeek
        let token = seekRequestID
        seekCommitInFlight = true
        timeline.preview.endScrubbing()
        Task { @MainActor in
            guard !isLeavingPage, seekRequestID == token, model.playback?.id == id else { return }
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
            guard !isLeavingPage, seekRequestID == token, model.playback?.id == id else { return }
            if model.hasFinished { playerController.pause() }
            seekCommitInFlight = false
            seekPlaybackID = nil
            if !succeeded {
                timeline.update(elapsed: model.hasFinished ? sampledDuration : sampledTime, duration: sampledDuration)
                showBoundary("未能调整播放进度，请重试")
            }
            if canResume, scenePhase == .active, !model.hasFinished, panel == nil {
                playerController.play()
            }
            showControls()
        }
    }

    func cancelSeek() {
        guard isScrubbing, let id = seekPlaybackID else { return }
        let shouldResume = resumeAfterSeek
        let token = UUID()
        seekRequestID = token
        seekCommitInFlight = true
        seekPlaybackID = nil
        timeline.scrub.cancelScrub()
        timeline.preview.endScrubbing()
        Task { @MainActor in
            guard !isLeavingPage, seekRequestID == token, model.playback?.id == id else { return }
            if scenePhase == .active { wasPlayingBeforeBackground = false }
            playerController.setDesiredPlayback(shouldResume && scenePhase == .active, applyImmediately: false)
            await model.completeScrubbing(
                playbackID: id, targetTime: nil, duration: timeline.seekDuration,
                seekSucceeded: false, resumePlayback: shouldResume
            )
            guard !isLeavingPage, seekRequestID == token, model.playback?.id == id else { return }
            if model.hasFinished { playerController.pause() }
            seekCommitInFlight = false
            if shouldResume, scenePhase == .active, !model.hasFinished, panel == nil {
                playerController.play()
            }
        }
        showControls()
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
                                preview: timeline.preview.state, isHorizontalVideo: isHorizontalVideo)
    }
}

private struct ShortDramaProgressControl: View {
    let timeline: OnDemandTimeline
    let portraitGeometry: GeometryProxy?
    let portraitEdgeInset: CGFloat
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
        let slider = ShortDramaProgressSlider(
            value: Binding(get: { displayedTime }, set: { timeline.scrub.updateScrub(to: $0) }),
            range: 0...(timeline.clock.hasDuration ? timeline.seekDuration : 1),
            isEnabled: canInteractWithProgress,
            accessibilityLabel: "播放进度",
            accessibilityValue: "\(playerTime(displayedTime)) / \(playerTime(timeline.clock.duration))",
            onEditingChanged: { editing in
                if editing { beginSeek() }
            },
            onCommit: commitSeek,
            showsCompactTrack: !controlsVisible && !landscape,
            visualBaselineOffset: landscapeBaselineOffset,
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
                PortraitProgressLayout(
                    size: fullSize,
                    safeArea: safeArea,
                    edgeInset: portraitEdgeInset,
                    controlsVisibility: controlsVisible ? 1 : 0
                ) {
                    progressTime(timeline.clock.elapsed)
                        .opacity(controlsVisible ? 1 : 0)
                    slider
                    progressTime(timeline.clock.duration)
                        .opacity(controlsVisible ? 1 : 0)
                }
                // Expand the GeometryReader's safe-area width to the full viewport.
                .padding(EdgeInsets(
                    top: 0, leading: -safeArea.leading, bottom: 0, trailing: -safeArea.trailing
                ))
            } else {
                HStack(spacing: 8) {
                    progressTime(timeline.clock.elapsed)
                        .offset(x: -0.5, y: landscapeBaselineOffset)
                    slider
                    progressTime(timeline.clock.duration)
                        .offset(x: 1.0, y: landscapeBaselineOffset)
                }
            }
        }
        .frame(height: ShortDramaProgressSlider.hitHeight)
        .opacity(showsProgress ? 1 : 0)
        .allowsHitTesting(canInteractWithProgress)
        .accessibilityHidden(!canInteractWithProgress)
        .animation(visibilityAnimation, value: showsProgressControls)
        .onChange(of: timeline.scrub.previewTime) { _, value in
            if let value { updatePreview(value) }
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
            .opacity(isScrubbing ? 0 : 1)
            .animation(PlayerChrome.visibilityAnimation(!isScrubbing, reduceMotion: reduceMotion), value: isScrubbing)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
#endif
