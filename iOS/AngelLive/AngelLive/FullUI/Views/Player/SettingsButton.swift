//
//  SettingsButton.swift
//  AngelLive
//
//  Created by pangchong on 10/30/25.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets

@Observable
final class FullUIPlaybackMenuState {
    enum Action: Equatable {
        case danmaku, subtitles, timer, airPlay, dlna, settings, statistics
    }

    var isPresented = false
    var selectedAction: Action?

    func select(_ action: Action) {
        selectedAction = action
        isPresented = false
    }
}

/// 播放器设置按钮（视频信息统计、弹幕设置、投屏、定时关闭、播放设置）
struct SettingsButton: View {
    @Binding var showVideoSetting: Bool
    @Binding var showDanmakuSettings: Bool
    var onDismiss: () -> Void
    var onPopupStateChanged: ((Bool) -> Void)? // 弹窗状态变化回调
    var fullscreenMenu: FullUIPlaybackMenuState?
    var playbackTimer: TimerManager?

    @State private var showAirPlayPicker = false
    @State private var showDLNAPicker = false
    @State private var showTimerPicker = false
    @State private var showPlayerSettings = false
    @State private var showSubtitleSettings = false
    @State private var subtitleActivationID = UUID()
    @Environment(\.fullUIPlayerIsFullscreen) private var isFullscreen
    @State private var localTimer = TimerManager()
    @State private var playerSettingModel = PlayerSettingModel()
    @Environment(RoomInfoViewModel.self) private var viewModel

    private var timerManager: TimerManager { playbackTimer ?? localTimer }

    /// 是否有任何弹窗展开
    private var isAnyPopupOpen: Bool {
        showAirPlayPicker || showDLNAPicker || showTimerPicker || showPlayerSettings || showSubtitleSettings
    }

    private var gearLabel: some View {
        KubaiLineIcon(.settings, progress: 0, size: 21, strokeWidth: 2.1, color: .white)
            .accessibilityHidden(true)
            .frame(width: FullUIPlayerChrome.controlSize, height: FullUIPlayerChrome.controlSize)
            .contentShape(Rectangle())
            .overlay {
                PlaybackTimerBadge(timer: timerManager)
            }
    }

    @ViewBuilder private var settingsTrigger: some View {
        if isFullscreen, let fullscreenMenu {
            Button { fullscreenMenu.isPresented = true } label: { gearLabel }
                .buttonStyle(.plain)
        } else {
            Menu {
                Section("常用") {
                    if viewModel.supportsDanmu {
                        Button("弹幕设置", systemImage: "captions.bubble") { perform(.danmaku) }
                    }
                    Button("字幕与翻译", systemImage: "captions.bubble.fill") { perform(.subtitles) }
                    PlaybackTimerMenuItem(timer: timerManager) { title in
                        Button(title, systemImage: "timer") { perform(.timer) }
                    }
                }
                if viewModel.canUseAirPlay || viewModel.dlnaCastResource != nil {
                    Section("投屏") {
                        if viewModel.canUseAirPlay {
                            Button("AirPlay 投屏", systemImage: "airplay.video") { perform(.airPlay) }
                        }
                        if viewModel.dlnaCastResource != nil {
                            Button("DLNA 投屏", systemImage: "tv") { perform(.dlna) }
                        }
                    }
                }
                Section("更多") {
                    Button("播放设置", systemImage: "gearshape") { perform(.settings) }
                    Button("视频信息统计", systemImage: "info.circle") { perform(.statistics) }
                }
            } label: {
                gearLabel
            }
            .menuIndicator(.hidden)
        }
    }

    var body: some View {
        settingsTrigger
        .accessibilityLabel("播放器设置")
        .roomPlayerSheet(isPresented: $showAirPlayPicker, initialDetent: .height(200)) {
            AirPlayPickerSheet()
        }
        .roomPlayerSheet(isPresented: $showDLNAPicker, initialDetent: .medium) {
            if let resource = viewModel.dlnaCastResource {
                DLNADevicePickerSheet(resource: resource, usesFullUI: true)
            }
        }
        .roomPlayerSheet(isPresented: $showTimerPicker, initialDetent: .height(timerManager.isTimerActive ? 565 : 470)) {
            TimerPickerView(timerManager: timerManager) { minutes in
                timerManager.startTimer(minutes: minutes) {
                    onDismiss()
                }
            }
        }
        .roomPlayerSheet(isPresented: $showPlayerSettings, initialDetent: .height(430)) {
            PlayerSettingsSheet(
                playerSettingModel: playerSettingModel,
                onAutoPiPChanged: viewModel.updateAutoPictureInPicture
            )
        }
        .roomPlayerSheet(isPresented: $showSubtitleSettings, initialDetent: .height(310)) {
            NavigationStack {
                Form {
                    Section {
                        LiveSubtitleQuickControls(playback: viewModel.subtitlePlayback) {
                            subtitleActivationID = viewModel.subtitlePlayback.activationID
                        }
                        .foregroundStyle(.primary)
                    }
                    if viewModel.subtitlePlayback.phase == .manualSelectionRequired {
                        Section {
                            LiveSubtitleLanguageOptions(
                                playback: viewModel.subtitlePlayback,
                                activationID: subtitleActivationID
                            ) {
                                showSubtitleSettings = false
                            }
                        } header: {
                            Text("选择主播语言")
                        } footer: {
                            Text("暂时无法从音频确定语言。请选择与主播语音一致的语言，字幕将继续识别。")
                        }
                    }

                    Section {
                        NavigationLink("翻译与字幕设置") {
                            TranslationSettingView()
                        }
                    }
                }
                .playerSheetNavigation(Text("字幕设置")) {
                    showSubtitleSettings = false
                }
            }
        }
        .onChange(of: isAnyPopupOpen) { _, isOpen in
            onPopupStateChanged?(isOpen)
        }
        .onChange(of: fullscreenMenu?.selectedAction) { _, action in
            guard let action else { return }
            fullscreenMenu?.selectedAction = nil
            perform(action)
        }
        .onChange(of: viewModel.subtitlePlayback.activationID) { _, _ in
            showSubtitleSettings = false
        }
    }

    private func perform(_ action: FullUIPlaybackMenuState.Action) {
        switch action {
        case .danmaku: showDanmakuSettings = true
        case .subtitles:
            subtitleActivationID = viewModel.subtitlePlayback.activationID
            showSubtitleSettings = true
        case .timer: showTimerPicker = true
        case .airPlay: showAirPlayPicker = true
        case .dlna: showDLNAPicker = true
        case .settings: showPlayerSettings = true
        case .statistics: showVideoSetting = true
        }
    }
}

private struct PlaybackTimerBadge: View {
    let timer: TimerManager

    var body: some View {
        if timer.isTimerActive {
            Text(timer.formattedTime)
                .font(.system(size: 8, weight: .medium, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(.red, in: Capsule())
                .offset(y: -18)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct PlaybackTimerMenuItem<Content: View>: View {
    let timer: TimerManager
    let content: (String) -> Content

    var body: some View {
        content(timer.isTimerActive ? "定时关闭 (\(timer.formattedTime))" : "定时关闭")
    }
}

struct FullUIPlaybackMenu: View {
    @Environment(RoomInfoViewModel.self) private var viewModel
    @State private var showCastOptions = false
    let state: FullUIPlaybackMenuState
    let timer: TimerManager
    let showsRoomIdentity: Bool

    private var hasCastOptions: Bool {
        viewModel.canUseAirPlay || viewModel.dlnaCastResource != nil
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            sections
            ScrollView { sections }
        }
        .frame(width: 240)
        .foregroundStyle(.white)
        .fullUIPlayerGlass(in: RoundedRectangle(cornerRadius: 24), interactive: false)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("播放器设置")
        .accessibilityAction(.escape) { state.isPresented = false }
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 2) {
            if showsRoomIdentity {
                FullUIPlayerRoomIdentity(room: viewModel.currentRoom)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                Divider()
            }
            if showCastOptions {
                menuSection("投屏") {
                    menuRow("返回", showsChevron: false, action: { showCastOptions = false }) {
                        Image(systemName: "chevron.backward")
                            .font(FullUIPlayerChrome.symbolFont)
                    }
                    if viewModel.canUseAirPlay {
                        menuRow("AirPlay 投屏", icon: .airplay) { state.select(.airPlay) }
                    }
                    if viewModel.dlnaCastResource != nil {
                        menuRow("DLNA 投屏", icon: .cast) { state.select(.dlna) }
                    }
                }
            } else {
                menuSection("常用") {
                    if viewModel.supportsDanmu {
                        menuRow("弹幕", icon: .messageSquareText) { state.select(.danmaku) }
                    }
                    menuRow("字幕与翻译", icon: .subtitles) { state.select(.subtitles) }
                    PlaybackTimerMenuItem(timer: timer) { title in
                        menuRow(title, icon: .timer) { state.select(.timer) }
                    }
                }
                if hasCastOptions {
                    Divider()
                    menuSection("投屏") {
                        menuRow("投屏", icon: .cast) { showCastOptions = true }
                    }
                }
                Divider()
                menuSection("更多") {
                    menuRow("播放设置", icon: .settings) { state.select(.settings) }
                    menuRow("视频信息", icon: .info) { state.select(.statistics) }
                }
            }
        }
        .padding(8)
    }

    private func menuSection<Content: View>(_ title: String, @ViewBuilder rows: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.top, 2)
                .accessibilityAddTraits(.isHeader)
            rows()
        }
    }

    private func menuRow(
        _ title: String,
        icon: KubaiLineName,
        action: @escaping () -> Void
    ) -> some View {
        menuRow(title, showsChevron: true, action: action) {
            KubaiLineIcon(icon, progress: 0, size: 19, strokeWidth: 2.0, color: .white)
        }
    }

    private func menuRow<Icon: View>(
        _ title: String,
        showsChevron: Bool,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                icon()
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.callout)
                Spacer(minLength: 0)
                if showsChevron {
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Player Settings Sheet

/// 播放设置弹窗
private struct PlayerSettingsSheet: View {
    // @Observable 引用类型用 @Bindable 取属性绑定;早前误用 @Binding(绑定到类引用)
    // 不会对内部属性建立观察,导致首次点开关 onChange 不触发——「要操作两次才生效」的根因。
    @Bindable var playerSettingModel: PlayerSettingModel
    var onAutoPiPChanged: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("播放器内核", value: playerSettingModel.playerKernel.title)
                    Toggle("后台播放", isOn: $playerSettingModel.enableBackgroundAudio)
                        .onChange(of: playerSettingModel.enableBackgroundAudio) { _, enabled in
                            KSOptions.canBackgroundPlay = enabled
                            if !enabled && playerSettingModel.enableAutoPiPOnBackground {
                                playerSettingModel.enableAutoPiPOnBackground = false
                                onAutoPiPChanged()
                            }
                        }
                    Toggle("自动画中画", isOn: $playerSettingModel.enableAutoPiPOnBackground)
                        .onChange(of: playerSettingModel.enableAutoPiPOnBackground) { _, enabled in
                            if enabled && !playerSettingModel.enableBackgroundAudio {
                                playerSettingModel.enableBackgroundAudio = true
                                KSOptions.canBackgroundPlay = true
                            }
                            onAutoPiPChanged()
                        }
                    Toggle("与其他应用同时播放", isOn: $playerSettingModel.mixWithOtherAudio)
                        .onChange(of: playerSettingModel.mixWithOtherAudio) { _, _ in
                            onAutoPiPChanged()
                        }
                } footer: {
                    Text("开启自动画中画会同时启用后台播放；开启与其他应用同时播放后不会中断其他应用的音频，但锁屏媒体控制与画中画可能暂不可用。")
                }
            }
            .tint(AppConstants.Colors.accent)
            .playerSheetNavigation(Text("播放设置")) {
                KSOptions.canBackgroundPlay = playerSettingModel.enableBackgroundAudio
                dismiss()
            }
        }
        .onAppear {
            KSOptions.canBackgroundPlay = playerSettingModel.enableBackgroundAudio
        }
    }

}

// MARK: - AirPlay Picker Sheet

/// AirPlay 投屏选择器弹窗
private struct AirPlayPickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 8) {
                    AirPlayView()
                        .frame(width: 60, height: 60)
                    Text("点击上方按钮选择 AirPlay 设备")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding()
            }
            .playerSheetNavigation(Text("投屏")) {
                dismiss()
            }
        }
    }
}

#Preview {
    ZStack {
        Color.black
        SettingsButton(
            showVideoSetting: .constant(false),
            showDanmakuSettings: .constant(false),
            onDismiss: {}
        )
    }
}
