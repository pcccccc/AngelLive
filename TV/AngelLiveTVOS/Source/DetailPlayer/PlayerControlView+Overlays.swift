import SwiftUI
import AngelLiveCore
import UIKit

extension PlayerControlView {
    // MARK: - Visibility and room banner

    private static let fullUIDanmakuHintFont = UIFont.systemFont(ofSize: 24, weight: .semibold)
    private static let fullUIDanmakuHintHorizontalInset: CGFloat = 24

    var fullUIAccountRecoveryIsActive: Bool { usesFullUI && accountRecoveryIsActive }

    var hasOpenPanel: Bool {
        roomInfoViewModel.showTop || roomInfoViewModel.showDanmuSettingView || showQualityPanel
            || showStatisticsPanel || settingsPage != nil || showSubtitleLanguages || fullUIAccountRecoveryIsActive
    }

    var showsFullUIBottomControls: Bool {
        usesFullUI && roomInfoViewModel.showControl && !hasOpenPanel
    }

    var visibilityAnimation: Animation? {
        TVFullUIMotion.playerChrome(reduceMotion: reduceMotion)
    }

    var fullUIRoomBanner: some View {
        TVLivePlayerRoomIdentity(room: roomInfoViewModel.currentRoom, translatesTitle: !roomInfoViewModel.isTVUIAuditFixture)
            .padding(.leading, 16)
            .padding(.trailing, 24)
            .padding(.vertical, 10)
            .frame(maxWidth: 640, alignment: .leading)
            .tvPlayerGlass(in: Capsule(), interactive: false)
            .environment(\.colorScheme, .dark)
            .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
            .padding(.top, TVFullUILayout.verticalSafeArea)
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    // MARK: - Settings, statistics and quality

    func showStatisticsAction() {
        if usesFullUI {
            // 设置和统计占用同一抽屉，切换时避免两个外框同时滑动。
            withAnimation(nil) {
                settingsPage = nil
                showStatisticsPanel = true
            }
            return
        }
        guard ensureControlVisible() else { return }
        roomInfoViewModel.lastOptionState = state ?? .playPause
        state = nil
        withAnimation(.easeInOut(duration: 0.28)) {
            showStatisticsPanel = true
            roomInfoViewModel.showControl = false
        }
    }

    func hideStatisticsPanel() {
        if usesFullUI {
            withAnimation(nil) {
                showStatisticsPanel = false
                settingsReturnFocus = .statistics
                settingsPage = .menu
            }
            return
        }
        withAnimation(.easeInOut(duration: 0.28)) {
            showStatisticsPanel = false
            roomInfoViewModel.showControl = true
        }
    }

    func showQualityAction() {
        guard ensureControlVisible() else { return }
        roomInfoViewModel.lastOptionState = usesFullUI ? .playQuality : (state ?? .playQuality)
        state = nil
        withAnimation(usesFullUI ? visibilityAnimation : .easeInOut(duration: 0.28)) {
            showQualityPanel = true
            roomInfoViewModel.showControl = false
        }
    }

    func hideQualityPanel() {
        qualityLoginReturnTarget = nil
        withAnimation(usesFullUI ? visibilityAnimation : .easeInOut(duration: 0.28)) {
            showQualityPanel = false
            roomInfoViewModel.showControl = true
        }
    }

    func openSettingsPanel() {
        roomInfoViewModel.lastOptionState = .settings
        settingsReturnFocus = nil
        state = nil
        withAnimation(visibilityAnimation) { settingsPage = .menu }
    }

    func closeSettingsPage() {
        switch settingsPage {
        case .danmaku:
            settingsReturnFocus = .danmaku
        case .subtitles:
            settingsReturnFocus = .subtitles
        case .playback:
            settingsReturnFocus = .playback
        case .sleepTimer:
            settingsReturnFocus = .sleepTimer
        case .menu, nil:
            dismissSettingsPanel()
            return
        }
        withAnimation(TVFullUIMotion.panelSubpage(reduceMotion: reduceMotion)) {
            settingsPage = .menu
        }
    }

    private func dismissSettingsPanel() {
        withAnimation(visibilityAnimation) { settingsPage = nil }
        restoreControlFocus()
    }

    @ViewBuilder
    func qualityLabel() -> some View {
        if usesFullUI {
            Text(roomInfoViewModel.currentPlayQualityString)
                .font(.system(size: 30, weight: .bold))
                .lineLimit(1)
                .foregroundStyle(.white)
        } else if #available(tvOS 26.0, *) {
            Text(roomInfoViewModel.currentPlayQualityString)
                .font(.system(size: 30, weight: .bold))
                .frame(height: 50, alignment: .center)
                .foregroundStyle(.white)
        }else {
            Text(roomInfoViewModel.currentPlayQualityString)
                .font(.system(size: 30, weight: .bold))
                .frame(height: 50, alignment: .center)
                .padding(.top, 10)
                .foregroundStyle(.white)
        }
    }

    // MARK: - Danmaku

    var fullUIDanmakuButton: some View {
        let enabled = showsDanmaku
        let status = collapsedDanmakuStatus
        return Button(action: danmuAction) {
            Image(systemName: enabled ? "text.bubble.fill" : "text.bubble")
                .font(.system(size: 30, weight: .semibold))
                .frame(width: 40, height: 40)
                .overlay(alignment: .topTrailing) {
                    if status != nil {
                        Circle().fill(.orange).frame(width: 8, height: 8)
                    }
                }
        }
        .modifier(TVFullUIPlayerControlButtonModifier(enabled: true, isFocused: state == .danmu, shape: .circle))
        .focused($state, equals: .danmu)
        .accessibilityLabel(enabled ? "关闭弹幕" : "开启弹幕")
        .accessibilityValue(status?.title ?? "")
    }

    private var collapsedDanmakuStatus: DanmakuConnectionStatus? {
        guard !roomInfoViewModel.showsFullUIDanmakuHint, let status = roomInfoViewModel.fullUIDanmakuStatus,
              status == .failed || status == .reconnecting else { return nil }
        return status
    }

    private var fullUIDanmakuHintTitle: String? {
        let status: DanmakuConnectionStatus?
        if hasOpenPanel {
            status = nil
        } else if roomInfoViewModel.showsFullUIDanmakuHint {
            status = roomInfoViewModel.fullUIDanmakuStatus
        } else {
            status = state == .danmu ? collapsedDanmakuStatus : nil
        }
        return status?.title ?? (hasOpenPanel ? nil : roomInfoViewModel.danmuStatusHint)
    }

    private var danmuHintBottomInset: CGFloat {
        guard showsFullUIBottomControls else { return TVFullUILayout.verticalSafeArea }
        let progressHeight = showsFullUIProgress ? TVPlayerTimeline.height + TVPlayerTimeline.buttonGap : 0
        return TVFullUIPlayerControlMetrics.bottomControlBand + progressHeight + 8
    }

    var fullUIDanmakuHint: some View {
        let title = fullUIDanmakuHintTitle
        return ZStack(alignment: .bottom) {
            if let title {
                Text(title)
                    .font(Font(Self.fullUIDanmakuHintFont))
                    .foregroundStyle(.white)
                    .padding(.horizontal, Self.fullUIDanmakuHintHorizontalInset)
                    .padding(.vertical, 14)
                    .tvPlayerGlass(in: Capsule(), interactive: false)
                    .padding(.bottom, danmuHintBottomInset)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(false)
        .animation(visibilityAnimation, value: title)
        .environment(\.colorScheme, .dark)
    }

    var showsDanmaku: Bool {
        #if DEBUG
        if let audit = roomInfoViewModel.tvUIAuditSettings { return audit.showDanmu }
        #endif
        return appViewModel.danmuSettingsViewModel.showDanmu
    }

    func danmuAction() {
        guard ensureControlVisible() else { return }
        guard roomInfoViewModel.supportsDanmu else { return }
        #if DEBUG
        if let audit = roomInfoViewModel.tvUIAuditSettings { audit.showDanmu.toggle(); return }
        #endif
        appViewModel.danmuSettingsViewModel.showDanmu.toggle()
    }

    /// 弹幕状态气泡:黑色半透明胶囊 + 白字
    func danmuHintBubble(text: String) -> some View {
        Text(text)
            .font(.system(size: 24, weight: .medium))
            .lineLimit(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .background(.black.opacity(0.6), in: Capsule())
    }

    // MARK: - Volume

    func presentVolumeHUD() {
        volumeHUDHideTask?.cancel()
        withAnimation(.easeInOut(duration: 0.18)) {
            showVolumeHUD = true
        }
        volumeHUDHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_300_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                showVolumeHUD = false
            }
        }
    }


    private func volumeIconName(for value: Float) -> String {
        if value <= 0.001 {
            return "speaker.slash.fill"
        } else if value < 0.34 {
            return "speaker.wave.1.fill"
        } else if value < 0.67 {
            return "speaker.wave.2.fill"
        } else {
            return "speaker.wave.3.fill"
        }
    }

    private func volumeIcon(for value: Float) -> some View {
        Image(systemName: volumeIconName(for: value))
            .font(.system(size: 26, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 36)
            .contentTransition(.symbolEffect(.replace))
    }

    var volumeHUDView: some View {
        let raw = systemVolumeObserver.volume
        let value = CGFloat(max(0.0, min(1.0, raw)))
        return HStack(spacing: 14) {
            volumeIcon(for: raw)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.25))
                    Capsule()
                        .fill(.white)
                        .frame(width: max(2, geo.size.width * value))
                }
            }
            .frame(width: 280, height: 8)

            Text("\(Int((value * 100).rounded()))")
                .font(.system(size: usesFullUI ? 23 : 20, weight: usesFullUI ? .medium : .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 44, alignment: .trailing)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
        .adaptiveGlassEffectCapsule()
    }
}
