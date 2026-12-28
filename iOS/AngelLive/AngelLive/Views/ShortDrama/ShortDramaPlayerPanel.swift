#if canImport(KSPlayer)
import AngelLiveCore
import AngelLiveDependencies
import SwiftUI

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

private extension View {
    func panelControl(in shape: some InsettableShape, displayScale: CGFloat) -> some View {
        frame(height: 34)
            .playerDrawerGlass(in: shape, interactive: true)
            .overlay {
                shape.strokeBorder(.white.opacity(0.14), lineWidth: 1 / displayScale)
                    .allowsHitTesting(false)
            }
            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
            .contentShape(.rect)
    }
}

private struct ShortDramaFavoriteButton: View {
    let room: LiveModel
    @Environment(AppFavoriteModel.self) private var favorites
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        OnDemandFavoriteButton(room: room, favorites: favorites) { title, symbol in
            Label {
                Text(verbatim: title).foregroundStyle(.white)
            } icon: {
                Image(systemName: symbol)
                    .foregroundStyle(favorites.isFavorited(room: room) ? PlayerDetailChrome.accent : .white)
            }
            .labelStyle(.titleAndIcon)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 14)
            .panelControl(in: Capsule(), displayScale: displayScale)
        }
        .buttonStyle(.plain)
    }
}

extension ShortDramaPlayerView {
    private func panelContent(_ selectedPanel: ShortDramaPanel, width: CGFloat, inDrawer: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(selectedPanel == .episodes ? "选集" : "播放设置")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($accessibilityFocus, equals: selectedPanel == .episodes ? .episodesTitle : .settingsTitle)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                if selectedPanel == .episodes {
                    ShortDramaFavoriteButton(room: room)
                }
                Button(action: dismissPanel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34)
                        .panelControl(in: Circle(), displayScale: displayScale)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("关闭")
            }
            .padding(.horizontal, ShortDramaPanelMetrics.contentInset)
            .padding(.bottom, 12)
            switch selectedPanel {
            case .episodes:
                ShortDramaEpisodesPanelContent(
                    room: room, model: model, onSelect: chooseEpisode,
                    availableWidth: width, inDrawer: inDrawer,
                    animateCurrentEpisode: resumeAfterPanel && !model.hasFinished && scenePhase == .active && !reduceMotion
                )
            case .settings:
                ShortDramaSettingsPanelContent(
                    playbackRate: $playbackRate,
                    autoplay: Binding(get: { model.autoplay }, set: { model.autoplay = $0 }),
                    availableWidth: width
                )
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, dismissPanel)
        .allowsHitTesting(!panelTransitioning)
    }

    func panelOverlay(metrics: ShortDramaPanelMetrics) -> some View {
        ShortDramaDetentPanel(
            metrics: metrics, isPresented: panel != nil && !panelTransitioning,
            onDismiss: dismissPanel, onSheetDismissed: {
                // 旋转时系统收起 sheet，但横屏抽屉仍持有同一次选集。
                guard let panel, panelTransitioning || latestPanelMetrics?.isLandscape == false else { return }
                finishDismissal(of: panel)
            }
        ) { width in
            if let panel { panelContent(panel, width: width, inDrawer: metrics.isLandscape) }
        }
    }

    func present(_ selectedPanel: ShortDramaPanel, metrics: ShortDramaPanelMetrics) {
        guard panel == nil, !isSeeking, !panelTransitioning,
              !episodeSwipeHoldActive, !episodeSwipeTransitioning else { return }
        panelAnimationToken = UUID()
        panelTransitioning = true
        resumeAfterPanel = playerController.wantsPlayback && scenePhase == .active
        panelPlaybackID = model.playback?.id
        let token = panelAnimationToken
        Task { @MainActor in
            await model.setEpisodesPresented(true)
            guard !isLeavingPage, panelAnimationToken == token else { return }
            let landscape = (latestPanelMetrics ?? metrics).isLandscape
            withAnimation(landscape ? drawerAnimation : nil) {
                panel = selectedPanel
                panelTransitioning = false
            }
            updatePanelPlayback(landscape: landscape)
        }
    }

    func updatePanelPlayback(landscape: Bool) {
        guard landscape, panel == .episodes, resumeAfterPanel, scenePhase == .active,
              !model.hasFinished, panelPlaybackID == model.playback?.id else {
            playerController.pause()
            return
        }
        if !playerController.wantsPlayback { playerController.play() }
    }

    private var drawerAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.28)
    }

    private func dismissPanel() {
        guard let closing = panel, !panelTransitioning else { return }
        if latestPanelMetrics?.isLandscape == true {
            withAnimation(drawerAnimation, completionCriteria: .logicallyComplete) {
                panelTransitioning = true
            } completion: {
                finishDismissal(of: closing)
            }
        } else {
            // 原生 sheet 通过 onDismiss 统一处理下拉、关闭按钮和选集。
            panelTransitioning = true
        }
    }

    private func finishDismissal(of closing: ShortDramaPanel) {
        guard !isLeavingPage, panel == closing else { return }
        panelTransitioning = true
        panel = nil
        Task { @MainActor in
            await handlePanelDismissal(closedPanel: closing)
        }
    }

    private func handlePanelDismissal(closedPanel: ShortDramaPanel) async {
        guard !isLeavingPage else { return }
        await model.setEpisodesPresented(false)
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
                if !playerController.wantsPlayback { playerController.play() }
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
        guard panel == .episodes, !panelTransitioning else { return }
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
}
#endif
