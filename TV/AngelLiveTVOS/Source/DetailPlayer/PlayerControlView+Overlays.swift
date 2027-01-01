import SwiftUI
import AngelLiveCore
import UIKit

extension PlayerControlView {
    // MARK: - Visibility and room banner

    private static let danmakuHintFont = UIFont.systemFont(ofSize: 24, weight: .semibold)
    private static let danmakuHintHorizontalInset: CGFloat = 24

    var hasOpenPanel: Bool {
        roomInfoViewModel.showTop || showQualityPanel || showGuidePanel
            || showStatisticsPanel || settingsPage != nil || showSubtitleLanguages || accountRecoveryIsActive
    }

    var showsBottomControls: Bool {
        roomInfoViewModel.showControl && !hasOpenPanel
    }

    var visibilityAnimation: Animation? {
        TVMotion.playerChrome(reduceMotion: reduceMotion)
    }

    var roomBanner: some View {
        TVLivePlayerRoomIdentity(room: roomInfoViewModel.currentRoom, translatesTitle: !roomInfoViewModel.isTVUIAuditFixture)
            .padding(.leading, 16)
            .padding(.trailing, 24)
            .padding(.vertical, 10)
            .frame(maxWidth: 640, alignment: .leading)
            .tvPlayerGlass(in: Capsule(), interactive: false)
            .environment(\.colorScheme, .dark)
            .padding(.horizontal, TVLayout.horizontalSafeArea)
            .padding(.top, TVLayout.verticalSafeArea)
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    // MARK: - Settings, statistics and quality

    func showStatisticsAction() {
        // 设置和统计占用同一抽屉，切换时避免两个外框同时滑动。
        withAnimation(nil) {
            settingsPage = nil
            showStatisticsPanel = true
        }
    }

    func hideStatisticsPanel() {
        withAnimation(nil) {
            showStatisticsPanel = false
            settingsReturnFocus = .statistics
            settingsPage = .menu
        }
    }

    func openGuide() {
        guard ensureControlVisible(), roomInfoViewModel.currentRoom.playlistChannel != nil else { return }
        roomInfoViewModel.lastOptionState = .guide
        state = nil
        withAnimation(TVMotion.drawerPresent(reduceMotion: reduceMotion)) { showGuidePanel = true }
    }

    func closeGuide() {
        withAnimation(TVMotion.drawerDismiss(reduceMotion: reduceMotion)) { showGuidePanel = false }
        roomInfoViewModel.showControl = true
        restoreControlFocus()
    }

    func showQualityAction() {
        guard ensureControlVisible() else { return }
        roomInfoViewModel.lastOptionState = .playQuality
        state = nil
        withAnimation(visibilityAnimation) {
            showQualityPanel = true
            roomInfoViewModel.showControl = false
        }
    }

    func hideQualityPanel() {
        qualityLoginReturnTarget = nil
        withAnimation(visibilityAnimation) {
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
        withAnimation(TVMotion.panelSubpage(reduceMotion: reduceMotion)) {
            settingsPage = .menu
        }
    }

    private func dismissSettingsPanel() {
        withAnimation(visibilityAnimation) { settingsPage = nil }
        restoreControlFocus()
    }

    // MARK: - Danmaku

    var danmakuButton: some View {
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
        .modifier(TVPlayerControlButtonModifier(isFocused: state == .danmu, shape: .circle))
        .focused($state, equals: .danmu)
        .accessibilityLabel(enabled ? "关闭弹幕" : "开启弹幕")
        .accessibilityValue(status?.title ?? "")
    }

    private var collapsedDanmakuStatus: DanmakuConnectionStatus? {
        guard !roomInfoViewModel.showsDanmakuHint, let status = roomInfoViewModel.danmakuStatus,
              status == .failed || status == .reconnecting else { return nil }
        return status
    }

    private var danmakuHintTitle: String? {
        let status: DanmakuConnectionStatus?
        if hasOpenPanel {
            status = nil
        } else if roomInfoViewModel.showsDanmakuHint {
            status = roomInfoViewModel.danmakuStatus
        } else {
            status = state == .danmu ? collapsedDanmakuStatus : nil
        }
        return status?.title ?? (hasOpenPanel ? nil : roomInfoViewModel.danmuStatusHint)
    }

    private var danmuHintBottomInset: CGFloat {
        guard showsBottomControls else { return TVLayout.verticalSafeArea }
        let progressHeight = showsProgress ? TVPlayerTimeline.height + TVPlayerTimeline.buttonGap : 0
        return TVPlayerControlMetrics.bottomControlBand + progressHeight + 8
    }

    var danmakuHint: some View {
        let title = danmakuHintTitle
        return ZStack(alignment: .bottom) {
            if let title {
                Text(title)
                    .font(Font(Self.danmakuHintFont))
                    .foregroundStyle(.white)
                    .padding(.horizontal, Self.danmakuHintHorizontalInset)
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
                .font(.system(size: 23, weight: .medium).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 44, alignment: .trailing)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
        .adaptiveGlassEffectCapsule()
    }
}
