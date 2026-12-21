//
//  PlayerControlView.swift
//  SimpleLiveTVOS
//
//  Created by pc on 2023/12/27.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

struct PlayerControlView: View {

    @Environment(RoomInfoViewModel.self) var roomInfoViewModel
    @Environment(AppState.self) var appViewModel
    @Environment(\.usesFullUI) var usesFullUI
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    @State var sectionList: [LiveModel] = []
    @State var selectIndex = 0
    @State var relatedSections: [TVRelatedRoomSection] = []
    @State var relatedRoomsRequest: UUID?
    @State var showStatisticsPanel = false
    @State var showQualityPanel = false
    @State var qualityLoginReturnTarget: TVQualitySelectionPanel.QualityIdentity?
    @State var settingsPage: TVLivePlayerSettingsPanel.Page?
    @State var settingsReturnFocus: TVLivePlayerSettingsPanel.Item?
    @State private var hideGeneration = UUID()
    @State var showSubtitleLanguages = false
    @State private(set) var languageSheetDismissal = 0
    @State var subtitleActivationID = UUID()
    @State private(set) var subtitleFocusGeneration = UUID()
    @State var suppressHiddenFocusActivation = false
    @State var pendingVisibleFocusAfterReveal: PlayControlFocusableField?
    @State var showVolumeHUD = false
    @State var volumeHUDHideTask: Task<Void, Never>?
    @State private var timeline = KSRoomSeekTimeline()
    @State private var focusBeforeProgress: PlayControlFocusableField = .playPause
    @StateObject var systemVolumeObserver = TVSystemVolumeObserver()

    @FocusState var state: PlayControlFocusableField?
    @FocusState var topState: PlayControlTopField?
    @FocusState var showDanmuSetting: Bool

    @ObservedObject var playerCoordinator: KSVideoPlayer.Coordinator
    let showsRoomBanner: Bool
    let sleepTimer: TVPlaybackSleepTimer?
    let accountRecoveryIsActive: Bool
    let onSetSleepTimer: (Int) -> Void
    let onBottomControlVisibilityChange: (Bool) -> Void
    let onRouteOnDemandRoom: (LiveModel) -> Void
    @Binding var aspectMode: TVPlayerAspectMode
    let onPanelVisibilityChange: (Bool) -> Void

    var legacyDanmuSettings: DanmuSettingMainView {
        DanmuSettingMainView(showDanmuView: _showDanmuSetting)
    }

    var body: some View {
        controlLayers
        .onAppear {
            Logger.debug("[VolumeHUD] PlayerControlView appeared, initial volume=\(systemVolumeObserver.volume)", category: .ui)
            guard !usesFullUI || (!showQualityPanel && !accountRecoveryIsActive) else { return }
            roomInfoViewModel.showControl = true
            restoreControlFocus()
        }
        .onChange(of: showsFullUIBottomControls, initial: true) { _, visible in
            guard usesFullUI else { return }
            onBottomControlVisibilityChange(visible)
            if !visible { timeline.cancelScrubbing() }
        }
        .onChange(of: hasOpenPanel || timeline.target != nil, initial: true) { _, visible in
            if usesFullUI {
                if visible { relatedRoomsRequest = nil }
                onPanelVisibilityChange(visible)
            }
        }
        .task(id: relatedRoomsRequest) { [request = relatedRoomsRequest] in
            guard usesFullUI, let request else { return }
            await openRelatedRoomsDrawer(request: request)
        }
        .task(id: roomInfoViewModel.showTop) {
            guard usesFullUI, roomInfoViewModel.showTop else { return }
            await Task.yield()
            guard !Task.isCancelled, roomInfoViewModel.showTop, topState == nil else { return }
            topState = .section(selectIndex)
        }
        .onChange(of: roomInfoViewModel.showTop) { _, isOpen in
            guard usesFullUI, !isOpen else { return }
            if roomInfoViewModel.showControl { restoreControlFocus() }
            else { restoreHiddenControlFocus() }
        }
        .onChange(of: timeline.target != nil) { _, _ in hideGeneration = UUID() }
        .onChange(of: roomInfoViewModel.currentPlayURL) { if usesFullUI { timeline.reset() } }
        .onChange(of: roomInfoViewModel.currentRoom.id) {
            if usesFullUI {
                relatedRoomsRequest = nil
                timeline.reset()
            }
        }
        .task(id: showsFullUIBottomControls && roomInfoViewModel.isOnDemand ? roomInfoViewModel.currentPlayURL : nil) {
            guard showsFullUIBottomControls, roomInfoViewModel.isOnDemand, roomInfoViewModel.currentPlayURL != nil else { return }
            while !Task.isCancelled {
                timeline.sample(currentTimelineLayer)
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
        }
        .onDisappear {
            if usesFullUI {
                relatedRoomsRequest = nil
                timeline.reset()
                onPanelVisibilityChange(false)
                onBottomControlVisibilityChange(false)
            }
        }
        .tvFullUIModalPresentation(fullUI: usesFullUI, isPresented: $showSubtitleLanguages, onDismiss: {
            if usesFullUI { languageSheetDismissal += 1 }
        }) {
            LiveSubtitleLanguageSelectionSheet(
                playback: roomInfoViewModel.subtitlePlayback,
                activationID: subtitleActivationID
            )
            .environment(\.tvFullUISubtitlePresentation, usesFullUI)
        }
        .onChange(of: roomInfoViewModel.subtitlePlayback.activationID) { _, _ in
            showSubtitleLanguages = false
        }
        .onChange(of: showSubtitleLanguages) { _, isPresented in
            subtitleFocusGeneration = UUID()
            if isPresented {
                roomInfoViewModel.contolTimer?.invalidate()
                pendingVisibleFocusAfterReveal = nil
                state = nil
            } else if !usesFullUI {
                pendingVisibleFocusAfterReveal = .playPause
                let wasVisible = roomInfoViewModel.showControl
                roomInfoViewModel.showControl = true
                if wasVisible {
                    restoreControlFocus()
                }
            }
        }
        .onDisappear {
            subtitleFocusGeneration = UUID()
            volumeHUDHideTask?.cancel()
            volumeHUDHideTask = nil
        }
        // 订阅 TVSystemVolumeObserver:tick 每次音量回调 +1,触发 HUD
        // 触发条件:音频路由经 Apple TV 控制(HomePod / AirPods / AirPlay 2)。
        // HDMI-CEC 让电视自管音量时,系统不会回传给 App,这是平台限制。
        .onChange(of: systemVolumeObserver.changeTick) { _, _ in
            presentVolumeHUD()
        }
        .onChange(of: showsDanmaku) { _, isEnabled in
            guard roomInfoViewModel.supportsDanmu else { return }
            if isEnabled {
                roomInfoViewModel.getDanmuInfo()
            } else {
                roomInfoViewModel.disConnectSocket()
            }
        }
        .onChange(of: roomInfoViewModel.showControl) { oldValue, isVisible in
            guard !showSubtitleLanguages else {
                roomInfoViewModel.contolTimer?.invalidate()
                return
            }
            if isVisible {
                restoreControlFocus()
            } else {
                pendingVisibleFocusAfterReveal = nil
                restoreHiddenControlFocus()
            }
        }
        .onChange(of: state, { oldValue, newValue in
            guard !showSubtitleLanguages else { return }
            if usesFullUI {
                hideGeneration = UUID()
            } else {
                roomInfoViewModel.controlViewOptionSecond = 5
            }

            if oldValue != .list && oldValue != .reveal && oldValue != .progress
                && isListContentField(oldValue) == false && oldValue != nil {
                roomInfoViewModel.lastOptionState = oldValue
            }

            guard roomInfoViewModel.showTop == false,
                  roomInfoViewModel.showDanmuSettingView == false,
                  showStatisticsPanel == false,
                  showQualityPanel == false,
                  settingsPage == nil else {
                return
            }

            if roomInfoViewModel.showControl == false {
                if suppressHiddenFocusActivation {
                    suppressHiddenFocusActivation = false
                }
                return
            }

            if newValue == .left {
                state = roomInfoViewModel.supportsDanmu ? .danmu : .playQuality
            }else if newValue == .right {
                state = .playPause
            }else if newValue == .list {
                showRelatedRoomsPanel()
            }
        })
        .task(id: canAutoHide ? hideGeneration : nil) {
            guard canAutoHide else { return }
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            guard !Task.isCancelled, canAutoHide else { return }
            hideFullUIControls()
            if !roomInfoViewModel.onceTips { roomInfoViewModel.showTips = true }
        }
        .modifier(TVFullUIPlayPauseModifier(enabled: usesFullUI && !accountRecoveryIsActive, action: toggleFullUIPlayback))
        .modifier(TVPlayerBackCommand(fullUI: usesFullUI, enabled: !fullUIAccountRecoveryIsActive, action: handleBackCommand))
    }

    private var canAutoHide: Bool {
        usesFullUI && roomInfoViewModel.showControl && state != nil && !hasOpenPanel && !voiceOverEnabled
            && roomInfoViewModel.isPlaying && !roomInfoViewModel.userPaused && scenePhase == .active
            && timeline.target == nil && !timeline.isCommitting
    }

    // MARK: - Playback controls and timeline

    var showsFullUIProgress: Bool {
        roomInfoViewModel.isOnDemand && timeline.duration > 0
    }

    var fullUIControls: some View {
        ZStack {
            VStack(spacing: TVPlayerTimeline.buttonGap) {
                Spacer(minLength: 0)
                if showsFullUIProgress {
                    fullUIProgress
                }
                HStack(spacing: TVFullUIPlayerControlMetrics.spacing) {
                    TVFullUIPlayerControlGroup {
                        liveControl(roomInfoViewModel.userPaused ? "播放" : "暂停",
                                    focus: .playPause, action: toggleFullUIPlayback) {
                            Image(systemName: roomInfoViewModel.userPaused ? "play.fill" : "pause.fill")
                        }
                        liveControl("刷新", focus: .refresh, action: {
                            guard ensureControlVisible() else { return }
                            roomInfoViewModel.refreshPlayback(reportFailure: true)
                        }) {
                            Image(systemName: "arrow.clockwise")
                        }
                        liveControl(roomInfoViewModel.currentRoomIsLiked ? "取消收藏" : "收藏",
                                    focus: .favorite, action: {
                            guard ensureControlVisible() else { return }
                            toggleFullUIFavorite()
                        }) {
                            if roomInfoViewModel.currentRoomLikeLoading {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(state == .favorite ? TVFullUISurface.focusForeground : .white)
                            } else {
                                Image(systemName: roomInfoViewModel.currentRoomIsLiked ? "heart.fill" : "heart")
                                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                            }
                        }
                        .accessibilityValue(roomInfoViewModel.currentRoomLikeLoading ? "处理中" : "")
                    }
                    Spacer(minLength: 0)
                    TVFullUIPlayerControlGroup {
                        if roomInfoViewModel.supportsDanmu {
                            fullUIDanmakuButton
                        }
                        Button(action: showQualityAction) {
                            TVPlayerName(name: roomInfoViewModel.fullUIQualityTitle,
                                         font: .systemFont(ofSize: 26, weight: .semibold), maximumWidth: 6 * 26)
                        }
                        .modifier(TVFullUIPlayerControlButtonModifier(enabled: true, isFocused: state == .playQuality,
                                                                     shape: .capsule))
                        .focused($state, equals: .playQuality)
                        .accessibilityLabel("清晰度")
                        .accessibilityValue(roomInfoViewModel.fullUIQualityTitle)
                        liveControl("设置", focus: .settings, action: openSettingsPanel) {
                            Image(systemName: "gearshape")
                        }
                    }
                }
                .frame(height: TVFullUIPlayerControlMetrics.groupHeight)
                .opacity(timeline.target == nil ? 1 : 0)
                .disabled(timeline.target != nil)
                .accessibilityHidden(timeline.target != nil)
                .animation(visibilityAnimation, value: timeline.target == nil)
                .focusSection()
                .onMoveCommand(perform: handleFullUIControlMove)
            }
            .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
            .padding(.bottom, TVFullUILayout.verticalSafeArea)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let target = timeline.target {
                TVPlayerSeekReadout(time: target, duration: timeline.duration, preview: timeline.preview)
                    .transition(.opacity)
            }
        }
        .defaultFocus($state, resolvedVisibleControlFocus(from: roomInfoViewModel.lastOptionState))
        .environment(\.colorScheme, .dark)
        .transition(.opacity.animation(visibilityAnimation))
    }

    private func liveControl(_ label: LocalizedStringKey, focus: PlayControlFocusableField,
                             action: @escaping () -> Void, @ViewBuilder icon: () -> some View) -> some View {
        Button(action: action) {
            icon()
                .font(.system(size: 30, weight: .semibold))
                .frame(width: 40, height: 40)
        }
        .modifier(TVFullUIPlayerControlButtonModifier(enabled: true, isFocused: state == focus,
                                                     shape: .circle, isPrimary: focus == .playPause))
        .focused($state, equals: focus)
        .accessibilityLabel(Text(label))
    }

    private var fullUIProgress: some View {
        TVRoomTimelineButton(timeline: timeline, focus: $state) {
            if let target = timeline.target { timeline.seek(to: target, on: currentTimelineLayer) }
        }
        .accessibilityHint(timeline.target == nil ? "左右调整进度" : "按下选择键确认，按菜单键取消")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: timeline.seek(to: timeline.elapsed + 15, on: currentTimelineLayer)
            case .decrement: timeline.seek(to: timeline.elapsed - 15, on: currentTimelineLayer)
            @unknown default: break
            }
        }
        .onMoveCommand { direction in
            hideGeneration = UUID()
            switch direction {
            case .left: adjustProgress(by: -15)
            case .right: adjustProgress(by: 15)
            case .down:
                if let target = timeline.target { timeline.seek(to: target, on: currentTimelineLayer) }
                state = focusBeforeProgress
            default: break
            }
        }
    }

    private var currentTimelineLayer: KSPlayerLayer? {
        guard let layer = playerCoordinator.playerLayer, layer.url == roomInfoViewModel.currentPlayURL else { return nil }
        return layer
    }

    private func adjustProgress(by delta: Double) {
        guard currentTimelineLayer != nil else { return }
        timeline.beginScrubbing()
        guard let target = timeline.target else { return }
        let selection = RoomPlaybackResolver.selection(in: roomInfoViewModel.currentRoomPlayArgs,
                                                       cdnIndex: roomInfoViewModel.currentCdnIndex,
                                                       qualityIndex: roomInfoViewModel.currentQualityIndex)
        timeline.updateScrub(to: target + delta, url: roomInfoViewModel.currentPlayURL, quality: selection?.quality)
    }

    // MARK: - Remote commands

    private func handleBackCommand() {
        guard !fullUIAccountRecoveryIsActive else { return }
        if usesFullUI, relatedRoomsRequest != nil {
            relatedRoomsRequest = nil
            return
        }
        if showSubtitleLanguages {
            showSubtitleLanguages = false
            return
        }
        if roomInfoViewModel.showTop {
            logNavigation("closeRelatedRooms")
            if usesFullUI {
                closeRelatedRoomsDrawer()
                return
            }
            withAnimation {
                roomInfoViewModel.showTop = false
            }
            topState = nil
            DispatchQueue.main.async {
                if roomInfoViewModel.showControl {
                    restoreControlFocus()
                } else {
                    restoreHiddenControlFocus()
                }
            }
            return
        }

        if roomInfoViewModel.showDanmuSettingView {
            roomInfoViewModel.showDanmuSettingView = false
            showDanmuSetting = false
            state = roomInfoViewModel.lastOptionState
            roomInfoViewModel.showControl = true
            return
        }

        if showStatisticsPanel {
            hideStatisticsPanel()
            return
        }

        if showQualityPanel {
            hideQualityPanel()
            return
        }

        if settingsPage != nil {
            closeSettingsPage()
            return
        }

        if usesFullUI, timeline.target != nil {
            timeline.cancelScrubbing()
            return
        }

        if roomInfoViewModel.showControl {
            logNavigation("hideControls")
            if usesFullUI {
                hideFullUIControls()
            } else {
                withAnimation(.easeInOut(duration: 0.2)) {
                    roomInfoViewModel.showControl = false
                }
            }
        } else {
            logNavigation("endPlayback")
            roomInfoViewModel.stopLiveStatusPolling()
            NotificationCenter.default.post(name: SimpleLiveNotificationNames.playerEndPlay, object: nil)
        }
    }

    private func toggleFullUIPlayback() {
        guard !hasOpenPanel, timeline.target == nil, !timeline.isCommitting else { return }
        revealFullUIControls()
        roomInfoViewModel.togglePlayPause()
        hideGeneration = UUID()
    }

    func showRelatedRoomsPanel() {
        if usesFullUI {
            guard !hasOpenPanel, relatedRoomsRequest == nil else { return }
            hideGeneration = UUID()
            relatedRoomsRequest = UUID()
            return
        }
        logNavigation("openRelatedRooms")
        let initialSection = preferredTopSectionIndex()
        changeList(initialSection)

        withAnimation(.easeInOut(duration: 0.2)) {
            roomInfoViewModel.showTop = true
        }

        DispatchQueue.main.async {
            guard roomInfoViewModel.showTop else { return }
            topState = .section(initialSection)
        }
    }

    private func handleFullUIControlMove(_ direction: MoveCommandDirection) {
        hideGeneration = UUID()
        switch direction {
        case .up where roomInfoViewModel.isOnDemand && timeline.canSeek && !timeline.isCommitting:
            focusBeforeProgress = resolvedVisibleControlFocus(from: state)
            state = .progress
        case .down:
            showRelatedRoomsPanel()
        case .left, .right:
            var controls: [PlayControlFocusableField] = [.playPause, .refresh, .favorite]
            if roomInfoViewModel.supportsDanmu { controls.append(.danmu) }
            controls += [.playQuality, .settings]
            guard let state, let index = controls.firstIndex(of: state) else { return }
            let offset = direction == .left ? -1 : 1
            self.state = controls[(index + offset + controls.count) % controls.count]
        default:
            break
        }
    }

    @discardableResult
    func ensureControlVisible() -> Bool {
        if usesFullUI { hideGeneration = UUID() }
        if roomInfoViewModel.showControl == false {
            roomInfoViewModel.showControl = true
            return false
        }
        return true
    }
}

private struct TVRoomTimelineButton: View {
    let timeline: KSRoomSeekTimeline
    let focus: FocusState<PlayControlFocusableField?>.Binding
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            TVPlayerTimeline(elapsed: timeline.elapsed, duration: timeline.duration, target: timeline.target,
                             isFocused: focus.wrappedValue == .progress)
        }
        .buttonStyle(TVFullUIHiddenControlButtonStyle())
        .focused(focus, equals: .progress)
        .focusSection()
        .disabled(!timeline.canSeek)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(tvPlayerTimeLabel(timeline.target ?? timeline.elapsed))，总时长\(tvPlayerTimeLabel(timeline.duration))")
    }
}

private struct TVPlayerBackCommand: ViewModifier {
    let fullUI: Bool
    let enabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if fullUI {
            content.tvFullUIBackCommand(enabled: enabled, perform: action)
        } else {
            content.onExitCommand(perform: action)
                .onKeyPress(.escape, phases: .all) { press in
                    if press.phase == .up { action() }
                    return .handled
                }
        }
    }
}

private struct TVFullUIPlayPauseModifier: ViewModifier {
    let enabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        content.onPlayPauseCommand(perform: enabled ? action : nil)
    }
}
