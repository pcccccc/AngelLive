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
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    @State var selectIndex = 0
    @State var relatedSections: [TVRelatedRoomSection] = []
    @State var relatedRoomsRequest: UUID?
    @State var showStatisticsPanel = false
    @State var showQualityPanel = false
    @State var showGuidePanel = false
    @State var qualityLoginReturnTarget: TVQualitySelectionPanel.QualityIdentity?
    @State var settingsPage: TVLivePlayerSettingsPanel.Page?
    @State var settingsReturnFocus: TVLivePlayerSettingsPanel.Item?
    @State private var hideGeneration = UUID()
    @State var showSubtitleLanguages = false
    @State private(set) var languageSheetDismissal = 0
    @State var subtitleActivationID = UUID()
    @State var showVolumeHUD = false
    @State var volumeHUDHideTask: Task<Void, Never>?
    @State private var timeline = KSRoomSeekTimeline()
    @State private var focusBeforeProgress: PlayControlFocusableField = .playPause
    @StateObject var systemVolumeObserver = TVSystemVolumeObserver()

    @FocusState var state: PlayControlFocusableField?
    @FocusState var topState: PlayControlTopField?

    @ObservedObject var playerCoordinator: KSVideoPlayer.Coordinator
    let showsRoomBanner: Bool
    let sleepTimer: TVPlaybackSleepTimer?
    let accountRecoveryIsActive: Bool
    let onSetSleepTimer: (Int) -> Void
    let onBottomControlVisibilityChange: (Bool) -> Void
    let onRouteOnDemandRoom: (LiveModel) -> Void
    @Binding var aspectMode: TVPlayerAspectMode
    let onPanelVisibilityChange: (Bool) -> Void

    var body: some View {
        controlLayers
        .onAppear {
            Logger.debug("[VolumeHUD] PlayerControlView appeared, initial volume=\(systemVolumeObserver.volume)", category: .ui)
            guard !showQualityPanel, !accountRecoveryIsActive else { return }
            roomInfoViewModel.showControl = true
            restoreControlFocus()
        }
        .onChange(of: showsBottomControls, initial: true) { _, visible in
            onBottomControlVisibilityChange(visible)
            if !visible { timeline.cancelScrubbing() }
        }
        .onChange(of: hasOpenPanel || timeline.target != nil, initial: true) { _, visible in
            if visible { relatedRoomsRequest = nil }
            onPanelVisibilityChange(visible)
        }
        .task(id: relatedRoomsRequest) { [request = relatedRoomsRequest] in
            guard let request else { return }
            await openRelatedRoomsDrawer(request: request)
        }
        .task(id: roomInfoViewModel.showTop) {
            guard roomInfoViewModel.showTop else { return }
            await Task.yield()
            guard !Task.isCancelled, roomInfoViewModel.showTop, topState == nil else { return }
            topState = .section(selectIndex)
        }
        .onChange(of: roomInfoViewModel.showTop) { _, isOpen in
            guard !isOpen else { return }
            if roomInfoViewModel.showControl { restoreControlFocus() }
            else { restoreHiddenControlFocus() }
        }
        .onChange(of: timeline.target != nil) { _, _ in hideGeneration = UUID() }
        .onChange(of: roomInfoViewModel.currentPlayURL) { timeline.reset() }
        .onChange(of: roomInfoViewModel.currentRoom.id) {
            showGuidePanel = false
            relatedRoomsRequest = nil
            timeline.reset()
        }
        .task(id: showsBottomControls && roomInfoViewModel.isOnDemand ? roomInfoViewModel.currentPlayURL : nil) {
            guard showsBottomControls, roomInfoViewModel.isOnDemand, roomInfoViewModel.currentPlayURL != nil else { return }
            while !Task.isCancelled {
                timeline.sample(currentTimelineLayer)
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
        }
        .onDisappear {
            relatedRoomsRequest = nil
            timeline.reset()
            onPanelVisibilityChange(false)
            onBottomControlVisibilityChange(false)
        }
        .tvModalPresentation(isPresented: $showSubtitleLanguages, onDismiss: {
            languageSheetDismissal += 1
        }) {
            LiveSubtitleLanguageSelectionSheet(
                playback: roomInfoViewModel.subtitlePlayback,
                activationID: subtitleActivationID
            )
        }
        .onChange(of: roomInfoViewModel.subtitlePlayback.activationID) { _, _ in
            showSubtitleLanguages = false
        }
        .onChange(of: showSubtitleLanguages) { _, isPresented in
            if isPresented {
                state = nil
            }
        }
        .onDisappear {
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
        .onChange(of: roomInfoViewModel.showControl) { _, isVisible in
            guard !showSubtitleLanguages else { return }
            if isVisible {
                restoreControlFocus()
            } else {
                restoreHiddenControlFocus()
            }
        }
        .onChange(of: state) { oldValue, _ in
            guard !showSubtitleLanguages else { return }
            hideGeneration = UUID()

            if let oldValue, oldValue != .reveal, oldValue != .progress {
                roomInfoViewModel.lastOptionState = oldValue
            }
        }
        .task(id: canAutoHide ? hideGeneration : nil) {
            guard canAutoHide else { return }
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            guard !Task.isCancelled, canAutoHide else { return }
            hideControls()
            if !roomInfoViewModel.onceTips { roomInfoViewModel.showTips = true }
        }
        .modifier(TVPlayPauseModifier(enabled: !accountRecoveryIsActive, action: togglePlayback))
        .tvBackCommand(enabled: !accountRecoveryIsActive && !showGuidePanel, perform: handleBackCommand)
    }

    private var canAutoHide: Bool {
        roomInfoViewModel.showControl && state != nil && !hasOpenPanel && !voiceOverEnabled
            && roomInfoViewModel.isPlaying && !roomInfoViewModel.userPaused && scenePhase == .active
            && timeline.target == nil && !timeline.isCommitting
    }

    // MARK: - Playback controls and timeline

    var showsProgress: Bool {
        roomInfoViewModel.isOnDemand && timeline.duration > 0
    }

    var bottomControls: some View {
        ZStack {
            VStack(spacing: TVPlayerTimeline.buttonGap) {
                Spacer(minLength: 0)
                if showsProgress {
                    playbackProgress
                }
                HStack(spacing: TVPlayerControlMetrics.spacing) {
                    TVPlayerControlGroup {
                        liveControl(roomInfoViewModel.userPaused ? "播放" : "暂停",
                                    focus: .playPause, action: togglePlayback) {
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
                            toggleFavorite()
                        }) {
                            if roomInfoViewModel.currentRoomLikeLoading {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(state == .favorite ? TVSurface.focusForeground : .white)
                            } else {
                                Image(systemName: roomInfoViewModel.currentRoomIsLiked ? "heart.fill" : "heart")
                                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                            }
                        }
                        .accessibilityValue(roomInfoViewModel.currentRoomLikeLoading ? "处理中" : "")
                    }
                    Spacer(minLength: 0)
                    TVPlayerControlGroup {
                        if roomInfoViewModel.currentRoom.playlistChannel != nil {
                            liveControl("节目单", focus: .guide, action: openGuide) {
                                Image(systemName: "calendar.badge.clock")
                            }
                        }
                        if roomInfoViewModel.supportsDanmu {
                            danmakuButton
                        }
                        Button(action: showQualityAction) {
                            TVPlayerName(name: roomInfoViewModel.qualityTitle,
                                         font: .systemFont(ofSize: 26, weight: .semibold), maximumWidth: 6 * 26)
                        }
                        .modifier(TVPlayerControlButtonModifier(isFocused: state == .playQuality,
                                                               shape: .capsule))
                        .focused($state, equals: .playQuality)
                        .accessibilityLabel("清晰度")
                        .accessibilityValue(roomInfoViewModel.qualityTitle)
                        liveControl("设置", focus: .settings, action: openSettingsPanel) {
                            Image(systemName: "gearshape")
                        }
                    }
                }
                .frame(height: TVPlayerControlMetrics.groupHeight)
                .opacity(timeline.target == nil ? 1 : 0)
                .disabled(timeline.target != nil)
                .accessibilityHidden(timeline.target != nil)
                .animation(visibilityAnimation, value: timeline.target == nil)
                .focusSection()
                .onMoveCommand(perform: handleControlMove)
            }
            .padding(.horizontal, TVLayout.horizontalSafeArea)
            .padding(.bottom, TVLayout.verticalSafeArea)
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
        .modifier(TVPlayerControlButtonModifier(isFocused: state == focus,
                                               shape: .circle, isPrimary: focus == .playPause))
        .focused($state, equals: focus)
        .accessibilityLabel(Text(label))
    }

    private var playbackProgress: some View {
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
        guard !accountRecoveryIsActive else { return }
        if relatedRoomsRequest != nil {
            relatedRoomsRequest = nil
            return
        }
        if showSubtitleLanguages {
            showSubtitleLanguages = false
            return
        }
        if roomInfoViewModel.showTop {
            logNavigation("closeRelatedRooms")
            closeRelatedRoomsDrawer()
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

        if timeline.target != nil {
            timeline.cancelScrubbing()
            return
        }

        if roomInfoViewModel.showControl {
            logNavigation("hideControls")
            hideControls()
        } else {
            logNavigation("endPlayback")
            roomInfoViewModel.stopLiveStatusPolling()
            NotificationCenter.default.post(name: SimpleLiveNotificationNames.playerEndPlay, object: nil)
        }
    }

    private func togglePlayback() {
        guard !hasOpenPanel, timeline.target == nil, !timeline.isCommitting else { return }
        revealControls()
        roomInfoViewModel.togglePlayPause()
        hideGeneration = UUID()
    }

    func showRelatedRoomsPanel() {
        guard !hasOpenPanel, relatedRoomsRequest == nil else { return }
        hideGeneration = UUID()
        relatedRoomsRequest = UUID()
    }

    private func handleControlMove(_ direction: MoveCommandDirection) {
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
        hideGeneration = UUID()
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
        .buttonStyle(TVHiddenControlButtonStyle())
        .focused(focus, equals: .progress)
        .focusSection()
        .disabled(!timeline.canSeek)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(tvPlayerTimeLabel(timeline.target ?? timeline.elapsed))，总时长\(tvPlayerTimeLabel(timeline.duration))")
    }
}

private struct TVPlayPauseModifier: ViewModifier {
    let enabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        content.onPlayPauseCommand(perform: enabled ? action : nil)
    }
}
