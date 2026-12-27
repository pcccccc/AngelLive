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

extension ShortDramaPlayerView {
    @ViewBuilder
    private func panelContent(metrics: ShortDramaPanelMetrics) -> some View {
        if let selectedPanel = panel {
            HStack(spacing: 8) {
                Text(selectedPanel == .episodes ? "选集" : "播放设置")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($accessibilityFocus, equals: selectedPanel == .episodes ? .episodesTitle : .settingsTitle)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .shortDramaPanelDragRegion(
                        onChanged: { updatePanelDetentDrag($0, metrics: metrics) },
                        onEnded: { finishPanelDetentDrag($0, metrics: metrics) },
                        onCancelled: { cancelActivePanelDetentDrag(using: metrics) }
                    )
                if selectedPanel == .episodes {
                    PlayerWorkFavoriteButton(room: room)
                        .labelStyle(.titleAndIcon)
                }
                Button(action: dismissPanel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .playerDrawerGlass(in: Circle(), interactive: true)
                        .frame(width: PlayerChrome.controlSize, height: PlayerChrome.controlSize)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("关闭")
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

    func panelOverlay(metrics: ShortDramaPanelMetrics, bottomInset: CGFloat) -> some View {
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

    func cancelPanelDetentDrag(using metrics: ShortDramaPanelMetrics) {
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

    func present(_ selectedPanel: ShortDramaPanel, metrics: ShortDramaPanelMetrics) {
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
}
#endif
