#if canImport(KSPlayer)
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
import SwiftUI

extension VodLandscapePlayerView {
    func chrome(layout: FullUILandscapePlayerLayout) -> some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                if !isLocked {
                    controlStack(width: size.width, layout: layout)
                    centerOverlay
                    if drawer == nil {
                        VodLandscapeFeedback(boosted: boosted, adjustment: adjustment, notice: notice)
                            .frame(maxHeight: .infinity, alignment: .top)
                            .padding(.top, layout.insets.top + FullUIPlayerChrome.controlSize + 8)
                    }
                }

                if isLocked || showsChrome && model.playback != nil {
                    FullUILandscapePlayerLock(isLocked: isLocked) {
                        isLocked.toggle()
                        adjustment.clear()
                        showControls()
                    }
                    .position(x: layout.lockInset + FullUIPlayerChrome.controlSize / 2, y: size.height / 2)
                }
            }
        }
        .overlay(alignment: .top) {
            FullUILandscapePlayerStatus(isVisible: showsChrome)
        }
        .animation(FullUIPlayerChrome.visibilityAnimation(showsChrome, reduceMotion: reduceMotion), value: showsChrome)
    }

    private func controlStack(width: CGFloat, layout: FullUILandscapePlayerLayout) -> some View {
        let hasPlayback = model.playback != nil
        let hasEpisodeCatalog = isSeries && model.detail?.episodes.isEmpty == false
        let titleWidth = layout.insets.top < FullUILandscapePlayerStatus.bottomEdge
            ? max(0, width / 2 - FullUILandscapePlayerStatus.halfWidthWithClearance
                  - layout.insets.leading - FullUIPlayerChrome.controlSize - 12)
            : width * 0.45
        return VStack(spacing: 0) {
            topBar(titleWidth: titleWidth)
                .modifier(VodChromeVisibility(isVisible: showsChrome))
            Spacer(minLength: 0)
            if !isLoading && seek == nil && drawer == nil {
                markerPrompts
                    .padding(.bottom, 8)
            }
            if showsChrome || seek != nil {
                VStack(spacing: 0) {
                    VodLandscapeProgressRow(
                        timeline: timeline, seek: seek, atEnd: model.hasFinished && seek == nil,
                        cues: { Array(Set([introEnd, creditsStart].compactMap { $0 })) },
                        canSeek: canSeek, onChange: trackSeek, onEnd: finishSeek
                    )
                    .modifier(VodChromeVisibility(isVisible: drawer == nil && hasPlayback))
                    bottomBar(hasPlayback: hasPlayback, hasEpisodeCatalog: hasEpisodeCatalog)
                        .modifier(VodChromeVisibility(isVisible: showsChrome && (hasPlayback || hasEpisodeCatalog)))
                }
            }
        }
        .padding(layout.insets)
    }

    private func topBar(titleWidth: CGFloat) -> some View {
        HStack(spacing: 12) {
            FullUIPlayerBackButton(centersSymbol: true, action: exit)
                .fullUIPlayerCircularControl()

            VStack(alignment: .leading, spacing: 1) {
                if let detail = model.detail {
                    Text(verbatim: detail.title)
                        .font(.system(size: 17, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                }
                if isSeries, let episode = model.selectedEpisode {
                    Text(episode.displayTitle)
                        .font(.system(size: 13))
                }
            }
            .lineLimit(1)
            .foregroundStyle(.white)
            .fullUIPlayerMediaText()
            .frame(maxWidth: titleWidth, alignment: .leading)
            .accessibilityElement(children: .combine)

            Spacer(minLength: 4)
            if model.playback != nil {
                FullUIPlayerGlassGroup {
                    if !controller.subtitleTracks.isEmpty {
                        chromeIcon(.subtitles, label: "字幕") { openDrawer(.tracks(.subtitles)) }
                    }
                    chromeIcon(.settings, label: "设置") { openDrawer(.settings) }
                }
            }
        }
        .frame(height: FullUIPlayerChrome.controlSize)
    }

    private func bottomBar(hasPlayback: Bool, hasEpisodeCatalog: Bool) -> some View {
        HStack(spacing: 8) {
            if hasPlayback {
                FullUIPlayerGlassGroup {
                    chromeIcon(playing ? .pause : .play, label: playing ? "暂停" : "播放",
                               variant: .fill, action: togglePlayback)
                    if hasEpisodeCatalog {
                        chromeIcon(.skipBack, label: "上一集", variant: .fill, dimmed: atBoundary(-1)) { changeEpisode(-1) }
                        chromeIcon(.skipForward, label: "下一集", variant: .fill, dimmed: atBoundary(1)) { changeEpisode(1) }
                    }
                }
            }
            Spacer(minLength: 4)
            FullUIPlayerGlassGroup {
                if hasEpisodeCatalog {
                    Button { openDrawer(.episodes) } label: {
                        Label {
                            Text("选集")
                        } icon: {
                            KubaiLineIcon(.list, progress: 0, size: 21, strokeWidth: 2.2, color: .white)
                                .accessibilityHidden(true)
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12).frame(minHeight: FullUIPlayerChrome.controlSize)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                }
                if hasPlayback {
                    chromeText(VodPlayerDrawer.rateTitle(rate)) { openDrawer(.tracks(.rate)) }
                        .accessibilityLabel("倍速")
                        .accessibilityValue(VodPlayerDrawer.rateTitle(rate))
                }
            }
        }
        .frame(height: FullUIPlayerChrome.controlSize)
    }

    private func atBoundary(_ offset: Int) -> Bool {
        guard let episodes = model.detail?.episodes,
              let index = episodes.firstIndex(where: { $0.id == model.selectedEpisodeID }) else { return true }
        return !episodes.indices.contains(index + offset)
    }

    private func chromeIcon(
        _ icon: KubaiLineName,
        label: LocalizedStringKey,
        variant: KubaiLineVariant = .outline,
        dimmed: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            KubaiLineIcon(icon, progress: 0, size: 21, strokeWidth: 2.2, variant: variant,
                          color: .white.opacity(dimmed ? 0.4 : 1))
                .accessibilityHidden(true)
                .frame(width: FullUIPlayerChrome.controlSize, height: FullUIPlayerChrome.controlSize)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func chromeText(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(minWidth: FullUIPlayerChrome.controlSize, minHeight: FullUIPlayerChrome.controlSize)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var centerOverlay: some View {
        if drawer == nil {
            if let seek {
                VodLandscapeSeekReadout(seek: seek, timeline: timeline)
            } else if let error = model.errorMessage {
                VStack(spacing: 8) {
                    Text(verbatim: error).font(.subheadline)
                    chromeText("重试", action: retry)
                        .fullUIPlayerGlass(in: Capsule())
                }
                .foregroundStyle(.white)
                .padding()
            } else {
                if !isLoading && !playing && countdownOffer == nil {
                    Button(action: togglePlayback) {
                        KubaiLineIcon(.play, progress: 0, size: 24, strokeWidth: 2.2, variant: .fill, color: .white)
                            .accessibilityHidden(true)
                            .offset(x: 1)
                            .frame(width: 56, height: 56)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .fullUIPlayerGlass(in: Circle())
                    .accessibilityLabel(model.hasFinished ? "重播" : "播放")
                }
                ZStack {
                    if isLoading {
                        ProgressView().tint(.white).fullUIArcLoadingStyle(size: 42, lineWidth: 1.8)
                            .transition(reduceMotion ? .identity : PlayerLoadingScreen.transition)
                    }
                }
                .animation(reduceMotion || isLoading ? nil : PlayerLoadingScreen.fade, value: isLoading)
                .allowsHitTesting(false)
            }
        }
    }

    private var markerPrompts: some View {
        HStack(alignment: .bottom) {
            if model.activeIntroSkipTarget != nil {
                chromeText("跳过片头", action: skipIntro)
                    .fullUIPlayerGlass(in: Capsule())
            }
            Spacer(minLength: 0)
            if let offer = countdownOffer {
                creditsCard(offer)
            }
        }
    }

    private func creditsCard(_ offer: VodCreditsOffer) -> some View {
        let next = offer.nextEpisode
        return MediaUpNextCard(episodeTitle: next.displayTitle, countdown: countdown) {
            VodPlayerArtwork(path: next.stillURL)
        } actions: {
            Button(action: advanceFromCredits) { Label("立即播放", systemImage: "play.fill") }
                .buttonStyle(MediaUpNextButtonStyle(primary: true))
            Button("仍看片尾") { model.dismissCreditsOffer(playbackID: offer.playbackID) }
                .buttonStyle(MediaUpNextButtonStyle(primary: false))
        }
        .fullUIPlayerGlass(in: .rect(cornerRadius: 16))
        .frame(maxWidth: 360, alignment: .trailing)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { creditsHeight = $0 }
    }

    func drawerWidth(in geometry: GeometryProxy) -> CGFloat {
        let safeArea = geometry.safeAreaInsets
        let fullWidth = geometry.size.width + safeArea.leading + safeArea.trailing
        let minimumWidth = min(300, fullWidth * 0.88)
        let width = min(360, max(minimumWidth, fullWidth * 0.37))
        return min(width, max(0, geometry.size.width - 24))
    }

    func drawerOverlay(_ kind: VodPlayerDrawer.Kind, geometry: GeometryProxy) -> some View {
        let safeArea = geometry.safeAreaInsets
        let width = drawerWidth(in: geometry)
        let margin = FullUIPlayerDetailChrome.drawerMargin
        let trailingClearance = safeArea.trailing + margin
        return ZStack(alignment: .trailing) {
            Color.clear
                .contentShape(.rect)
                .onTapGesture(perform: closeDrawer)
                .accessibilityHidden(true)

            VodPlayerDrawer(
                kind: kind, model: model, controller: controller, settings: settings,
                rate: $rate, pictureMode: $pictureMode,
                onEpisode: { selectEpisode($0) },
                onSource: { source in
                    if let episode = model.selectedEpisodeID { selectEpisode(episode, sourceID: source) }
                },
                onTracks: { openDrawer(.tracks(.subtitles)) }, onClose: closeDrawer
            )
            .frame(width: width)
            .modifier(RoomSwitcherDrawerSwipe(width: width, trailingClearance: trailingClearance, onDismiss: closeDrawer))
            .padding(.top, safeArea.top + margin)
            .padding(.bottom, safeArea.bottom + margin)
            .padding(.trailing, trailingClearance)
        }
        .transition(reduceMotion ? .opacity : .move(edge: .trailing))
    }
}

private struct VodLandscapeSeekReadout: View {
    let seek: VodLandscapePlayerView.SeekContext
    let timeline: FullUIOnDemandTimeline

    var body: some View {
        let time = timeline.scrub.displayTime
        FullUIPlayerSeekReadout(time: time, duration: timeline.clock.duration, preview: timeline.preview.state,
                                isHorizontalVideo: true)
            .overlay(alignment: .bottom) {
                if seek.fromPicture {
                    let delta = time - seek.origin
                    Text(seek.cancelling ? "松开取消跳转"
                         : "\(delta < 0 ? "−" : "+")\(fullUIPlayerTime(abs(delta))) · 上滑取消")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(seek.cancelling ? .red : .black.opacity(0.65), in: Capsule())
                        .alignmentGuide(.bottom) { $0[.top] - 8 }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct VodLandscapeFeedback: View {
    let boosted: Bool
    let adjustment: VodLandscapePlayerView.AdjustmentFeedback
    let notice: String?

    var body: some View {
        if boosted {
            feedbackPill("2.0× 倍速播放中")
        } else if let adjustment = adjustment.value {
            HStack(spacing: 8) {
                Image(systemName: adjustment.icon)
                ProgressView(value: adjustment.value).tint(.white).frame(width: 72)
            }
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .foregroundStyle(.white)
            .fullUIPlayerGlass(in: Capsule(), interactive: false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(adjustment.title)
            .accessibilityValue(adjustment.value.formatted(.percent.precision(.fractionLength(0))))
            .allowsHitTesting(false)
        } else if let notice {
            feedbackPill(notice)
        }
    }

    private func feedbackPill(_ message: String) -> some View {
        Text(verbatim: message)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .fullUIPlayerGlass(in: Capsule(), interactive: false)
            .allowsHitTesting(false)
    }
}

private struct VodLandscapeProgressRow: View {
    let timeline: FullUIOnDemandTimeline
    let seek: VodLandscapePlayerView.SeekContext?
    let atEnd: Bool
    let cues: () -> [Double]
    let canSeek: Bool
    let onChange: (Double) -> Void
    let onEnd: (Double?) -> Void

    var body: some View {
        let clock = timeline.clock
        let time = atEnd ? timeline.seekDuration : timeline.scrub.displayTime
        HStack(spacing: 8) {
            FullUIPlayerTimeLabel(time: time)
                .offset(y: VodProgressTrack.baselineOffset)
                .accessibilityHidden(true)
            VodProgressTrack(time: time, duration: timeline.seekDuration, cues: cues(),
                             isScrubbing: seek != nil, isEnabled: canSeek && seek?.fromPicture != true,
                             onChange: onChange, onEnd: onEnd)
            FullUIPlayerTimeLabel(time: clock.duration)
                .offset(y: VodProgressTrack.baselineOffset)
                .accessibilityHidden(true)
        }
        .environment(\.layoutDirection, .leftToRight)
        .frame(height: FullUIPlayerChrome.controlSize)
        .opacity(clock.hasDuration ? 1 : 0)
        .accessibilityHidden(!clock.hasDuration)
    }
}

private struct VodChromeVisibility: ViewModifier {
    let isVisible: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isVisible ? 1 : 0)
            .allowsHitTesting(isVisible)
            .accessibilityHidden(!isVisible)
    }
}
#endif
