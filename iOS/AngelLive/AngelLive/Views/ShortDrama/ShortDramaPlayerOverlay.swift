#if canImport(KSPlayer)
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
import SwiftUI

extension ShortDramaPlayerView {
    func videoRegion(
        size: CGSize,
        landscape: Bool,
        safeTop: CGFloat,
        centerOffset: CGFloat
    ) -> some View {
        ZStack {
            GeometryReader { mediaGeometry in
                playbackSurface(in: mediaGeometry.size, landscape: landscape)
                    .overlay {
                        if !landscape, !isHorizontalVideo, videoNaturalSize != nil {
                            portraitVerticalVideoScrim(safeTop: safeTop)
                                .opacity(showsControls ? 1 : 0)
                                .animation(
                                    PlayerChrome.visibilityAnimation(showsControls, reduceMotion: reduceMotion),
                                    value: showsControls
                                )
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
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
                        .excludingPlayerPan(.control, when: showsControls)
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
                        KubaiLineIcon(.play, progress: 0, size: 24, strokeWidth: 2.2, variant: .fill, color: .white)
                            .accessibilityHidden(true)
                            .offset(x: 1)
                            .frame(width: 56, height: 56)
                            .playerGlass(in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(model.hasFinished ? "重播本集" : "继续播放")
                    .accessibilityHint(model.hasFinished ? "双击从头重播本集" : "双击从当前进度继续播放")
                    .transition(.opacity)
                }
            }
            .offset(y: centerOffset)
            .animation(PlayerChrome.visibilityAnimation(!isScrubbing, reduceMotion: reduceMotion), value: isScrubbing)
            .zIndex(2)

            if !landscape {
                seekReadout(landscape: false)
                    .padding(.top, PlayerChrome.inset + PlayerChrome.controlSize)
            }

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

    private func seekReadout(landscape: Bool) -> some View {
        ZStack {
            if isScrubbing {
                ShortDramaSeekReadout(timeline: timeline, isHorizontalVideo: isHorizontalVideo)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, PlayerChromeLayoutGeometry.ShortDramaScrubLayout.readoutBottomPadding(landscape: landscape))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(PlayerChrome.visibilityAnimation(isScrubbing, reduceMotion: reduceMotion), value: isScrubbing)
    }

    func topControls(metrics: ShortDramaPanelMetrics, centersBackSymbol: Bool = false) -> some View {
        HStack {
            PlayerBackButton(centersSymbol: centersBackSymbol, label: exitsLandscapeFullscreen ? "退出全屏" : "返回") {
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
                    .playerCircularControl()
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
            .frame(height: PlayerChrome.controlSize)
            .playerGlass(in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    func portraitDock(metrics: ShortDramaPanelMetrics) -> some View {
        VStack(spacing: 0) {
            episodeMetadata
                .padding(.bottom, 12)
            portraitBottomButtons(metrics: metrics)
        }
        .accessibilityElement(children: .contain)
    }

    func landscapeControls(metrics: ShortDramaPanelMetrics, layout: LandscapePlayerLayout) -> some View {
        GeometryReader { geometry in
            let chromeInsets = layout.insets
            let titleWidth = chromeInsets.top < LandscapePlayerStatus.bottomEdge
                ? max(
                    0,
                    geometry.size.width / 2
                        - LandscapePlayerStatus.halfWidthWithClearance
                        - chromeInsets.leading
                        - PlayerChrome.controlSize
                        - 12
                )
                : geometry.size.width * 0.45

            if !isLocked {
                ZStack {
                    landscapeScrim

                    VStack(spacing: 0) {
                        regularControls(landscapeTopBar(metrics: metrics, titleWidth: titleWidth))
                            .excludingPlayerPan(.top)
                        Spacer(minLength: 0)
                            .frame(maxWidth: .infinity)
                            .overlay {
                                seekReadout(landscape: true)
                                    .padding(.top, LandscapePlayerLayout.progressGap)
                            }
                        VStack(spacing: 0) {
                            progressControl(landscapeInsets: chromeInsets)
                            regularControls(
                                landscapeBottomBar(metrics: metrics)
                            )
                        }
                    }
                    .padding(chromeInsets)
                }
            }

            if isLocked || (showsControls && controlsAcceptInput) {
                LandscapePlayerLock(isLocked: isLocked) {
                    isLocked.toggle()
                    showControls()
                }
                .excludingPlayerPan(.control)
                .position(x: layout.lockInset + PlayerChrome.controlSize / 2, y: geometry.size.height / 2)
            }
        }
        .overlay(alignment: .top) {
            LandscapePlayerStatus(isVisible: showsControls)
        }
    }

    private var landscapeScrim: some View {
        let visible = showsControls || isScrubbing
        return VStack(spacing: 0) {
            LinearGradient(
                colors: [.black.opacity(0.38), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 104)

            Spacer(minLength: 0)

            LinearGradient(
                colors: [.clear, .black.opacity(0.48)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 140)
        }
        .opacity(visible ? 1 : 0)
        .animation(
            PlayerChrome.visibilityAnimation(visible, reduceMotion: reduceMotion),
            value: visible
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func landscapeTopBar(metrics: ShortDramaPanelMetrics, titleWidth: CGFloat) -> some View {
        let title = room.roomTitle.isEmpty ? room.userName : room.roomTitle
        return HStack(spacing: 12) {
            PlayerBackButton(centersSymbol: true, label: exitsLandscapeFullscreen ? "退出全屏" : "返回") {
                if exitsLandscapeFullscreen {
                    orientation.exitLandscape()
                } else {
                    dismiss()
                }
            }
            .playerCircularControl()

            if !title.isEmpty {
                Text(verbatim: title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .playerMediaText()
                    .frame(maxWidth: titleWidth, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
            }

            Spacer(minLength: 4)

            Menu {
                Button("播放设置", systemImage: "slider.horizontal.3") {
                    present(.settings, metrics: metrics)
                }
            } label: {
                KubaiLineIcon(.moreHorizontal, progress: 0, size: 21, strokeWidth: 2.2, color: .white)
                    .accessibilityHidden(true)
                    .playerCircularControl()
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放设置")
            .accessibilityFocused($accessibilityFocus, equals: .settingsTrigger)
        }
        .frame(height: PlayerChrome.controlSize)
    }

    private func portraitVerticalVideoScrim(safeTop: CGFloat) -> some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [.black.opacity(0.32), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: safeTop + 56)

            Spacer(minLength: 0)

            LinearGradient(
                colors: [.clear, .black.opacity(0.54)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 176)
        }
    }

    private func portraitBottomButtons(metrics: ShortDramaPanelMetrics) -> some View {
        HStack(spacing: 10) {
            episodeDock(metrics: metrics)
                .frame(maxWidth: .infinity)
            quickRateButton()
        }
        .frame(maxWidth: .infinity)
    }

    private func landscapeBottomBar(metrics: ShortDramaPanelMetrics) -> some View {
        typealias ControlMetrics = PlayerChromeLayoutGeometry.ShortDramaLandscapeControlMetrics
        return HStack(spacing: ControlMetrics.horizontalControlSpacing) {
            landscapeEpisodeButton(metrics: metrics)
            Spacer(minLength: ControlMetrics.horizontalControlSpacing)
            landscapeQuickRateButton()
        }
        .frame(maxWidth: .infinity)
    }

    func regularControls(_ content: some View) -> some View {
        content
            .opacity(showsControls ? 1 : 0)
            .allowsHitTesting(showsControls && controlsAcceptInput)
            .accessibilityHidden(!showsControls || !controlsAcceptInput)
            .animation(
                PlayerChrome.visibilityAnimation(showsControls, reduceMotion: reduceMotion),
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
        .playerMediaText()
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

    private func episodeDock(metrics: ShortDramaPanelMetrics) -> some View {
        let label = HStack(spacing: 8) {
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
                .foregroundStyle(.white.opacity(0.74))
        }
        .foregroundStyle(.white)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .frame(height: PlayerChrome.controlSize)

        return Button {
            present(.episodes, metrics: metrics)
        } label: {
            label
                .playerGlass(in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(episodeDockAccessibilityLabel)
        .accessibilityHint("打开分集列表")
        .accessibilityFocused($accessibilityFocus, equals: .episodesTrigger)
    }

    private func landscapeEpisodeButton(metrics: ShortDramaPanelMetrics) -> some View {
        typealias ControlMetrics = PlayerChromeLayoutGeometry.ShortDramaLandscapeControlMetrics
        let episodeLabel = PlayerChromeLayoutGeometry.shortDramaLandscapeEpisodeLabel(
            episodeNumber: model.selectedEpisode?.number
        )

        return Button {
            present(.episodes, metrics: metrics)
        } label: {
            HStack(spacing: 6) {
                KubaiLineIcon(.list, progress: 0, size: 19, strokeWidth: 2.1, color: .white)
                    .accessibilityHidden(true)
                Text(episodeLabel)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.74))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, ControlMetrics.episodePillHorizontalPadding)
            .frame(height: PlayerChrome.controlSize)
            .playerGlass(in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(episodeDockAccessibilityLabel)
        .accessibilityHint("打开分集列表")
        .accessibilityFocused($accessibilityFocus, equals: .episodesTrigger)
    }

    private func quickRateButton() -> some View {
        let rateText = ShortDramaRateLabel.text(for: playbackRate)
        let nextRateText = ShortDramaRateLabel.text(for: ShortDramaRateLabel.nextCycleRate(after: playbackRate))
        let label = Text(rateText)
            .font(.system(size: 13, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .contentTransition(.numericText())
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: playbackRate)
            .padding(.horizontal, 4)

        return Button {
            playbackRate = ShortDramaRateLabel.nextCycleRate(after: playbackRate)
        } label: {
            label
                .playerCircularControl()
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("倍速，当前\(rateText)")
        .accessibilityHint("点按切换倍速至\(nextRateText)")
        .accessibilityFocused($accessibilityFocus, equals: .speedTrigger)
    }

    private func landscapeQuickRateButton() -> some View {
        typealias ControlMetrics = PlayerChromeLayoutGeometry.ShortDramaLandscapeControlMetrics
        let rateText = ShortDramaRateLabel.text(for: playbackRate)
        let nextRateText = ShortDramaRateLabel.text(for: ShortDramaRateLabel.nextCycleRate(after: playbackRate))
        let isCompactCircularRate = rateText.count <= 2
        let label = Text(rateText)
            .font(.system(size: 15, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .contentTransition(.numericText())
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: playbackRate)

        return Button {
            playbackRate = ShortDramaRateLabel.nextCycleRate(after: playbackRate)
        } label: {
            if isCompactCircularRate {
                label
                    .padding(.horizontal, 4)
                    .playerCircularControl()
                    .contentShape(Circle())
            } else {
                label
                    .padding(.horizontal, ControlMetrics.ratePillHorizontalPadding)
                    .frame(minWidth: PlayerChrome.controlSize)
                    .frame(height: PlayerChrome.controlSize)
                    .playerGlass(in: Capsule())
                    .contentShape(Capsule())
            }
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

    func portraitChromeInsets(
        geometry: GeometryProxy,
        window: UIWindow?
    ) -> PlayerChromeLayoutGeometry.ShortDramaPortraitChromeInsets {
        let isFullscreenPhone: Bool
        if let window {
            isFullscreenPhone = window.traitCollection.userInterfaceIdiom == .phone
                && LandscapePlayerLayout.coversDisplay(window)
        } else {
            isFullscreenPhone = UIDevice.current.userInterfaceIdiom == .phone
        }

        var bottomCornerRadius: CGFloat?
        if #available(iOS 27.0, *), isFullscreenPhone,
           let corners = geometry.concentricCornerRadii(in: CGRect(
               x: -geometry.safeAreaInsets.leading,
               y: -geometry.safeAreaInsets.top,
               width: geometry.size.width + geometry.safeAreaInsets.leading + geometry.safeAreaInsets.trailing,
               height: geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom
           )) {
            let radius = max(corners.bottomLeading, corners.bottomTrailing)
            if radius > 0 {
                bottomCornerRadius = radius
            }
        }

        return PlayerChromeLayoutGeometry.shortDramaPortraitChromeInsets(
            bottomCornerRadius: bottomCornerRadius,
            controlSize: PlayerChrome.controlSize,
            safeAreaBottom: geometry.safeAreaInsets.bottom,
            fallbackHorizontal: PlayerChrome.inset
        )
    }
}
#endif
