#if canImport(KSPlayer)
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
import SwiftUI

extension ShortDramaPlayerView {
    private static let portraitDockFill = Color(.sRGB, white: 0.12)

    func videoRegion(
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

    func topControls(metrics: ShortDramaPanelMetrics, centersBackSymbol: Bool = false) -> some View {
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

    func portraitDock(metrics: ShortDramaPanelMetrics) -> some View {
        VStack(spacing: 0) {
            episodeMetadata
                .padding(.bottom, 12)
            bottomButtons(metrics: metrics, landscape: false)
        }
        .accessibilityElement(children: .contain)
    }

    func landscapeControls(metrics: ShortDramaPanelMetrics, layout: FullUILandscapePlayerLayout) -> some View {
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

    func regularControls(_ content: some View) -> some View {
        content
            .opacity(showsControls ? 1 : 0)
            .allowsHitTesting(showsControls && controlsAcceptInput)
            .accessibilityHidden(!showsControls || !controlsAcceptInput)
            .animation(
                FullUIPlayerChrome.visibilityAnimation(showsControls, reduceMotion: reduceMotion),
                value: showsControls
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

    func controlEdgeInset(geometry: GeometryProxy) -> CGFloat {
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
}
#endif
