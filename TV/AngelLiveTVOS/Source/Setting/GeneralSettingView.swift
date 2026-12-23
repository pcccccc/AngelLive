//
//  PlaySettingView.swift
//  SimpleLiveTVOS
//
//  Created by pangchong on 2024/9/21.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

struct GeneralSettingView: View {
    private let onClose: (() -> Void)?

    @Environment(AppState.self) var appViewModel
    @FocusState private var startupFocused: Bool
    @FocusState private var focusedIcon: TVAppIconSettingsModel.Choice?
    @StateObject var settingStore = SettingStore()
    @State private var appIconSettings = TVAppIconSettingsModel()

    init(onClose: (() -> Void)? = nil) {
        self.onClose = onClose
    }

    private var isVodDemo: Bool {
        #if DEBUG
        VodDemoSandbox.isEnabled
        #else
        false
        #endif
    }
    
    var body: some View {
        @Bindable var appIconSettings = appIconSettings
        settingsContent
            .tvBackCommand(enabled: onClose != nil && !appIconSettings.isShowingError) {
                onClose?()
            }
            .alert("无法更换应用图标", isPresented: $appIconSettings.isShowingError) {
                Button("好", role: .cancel) {}
            } message: {
                Text(appIconSettings.errorMessage)
            }
    }

    private var settingsContent: some View {
        @Bindable var player = appViewModel.playerSettingsViewModel
        @Bindable var general = appViewModel.generalSettingsViewModel

        return TVSettingsColumn {
            TVSettingsPanelHeader(title: "通用设置", subtitle: "设置启动页面、播放偏好和应用外观。")
            TVSettingsGroup(title: "启动与播放") {
                startupPicker
                TVSegmentedCardRow(title: "刷新策略") {
                    ForEach(RefreshStrategy.allCases) { strategy in
                        TVSettingOptionButton(
                            title: strategy.displayTitle,
                            isSelected: general.refreshStrategy == strategy
                        ) {
                            general.refreshStrategy = strategy
                        }
                        .accessibilityHint(strategy.descriptionText)
                    }
                }
                TVSettingToggleRow(
                    "直播结束后自动退出直播间",
                    subtitle: Text("部分平台短暂断流可能触发误退出，建议保持关闭。"),
                    isOn: $player.openExitPlayerViewWhenLiveEnd
                )
                if player.openExitPlayerViewWhenLiveEnd {
                    exitDelayPicker
                }
                TVSettingToggleRow("匹配系统帧率", isOn: $settingStore.syncSystemRate)
                if appViewModel.capabilities.hasInstalledPlugins {
                    TVSettingToggleRow("剧集自动连播", isOn: $general.vodAutoplayEnabled)
                        .accessibilityHint("进入片尾时提示并自动播放下一集。")
                }
                TVSegmentedCardRow(title: "默认画质") {
                    ForEach(DefaultPlaybackQuality.allCases, id: \.self) { quality in
                        TVSettingOptionButton(title: quality.title, isSelected: player.defaultPlaybackQuality == quality) {
                            player.defaultPlaybackQuality = quality
                        }
                        .accessibilityHint("进入直播间时按可用画质尽量匹配，网络较慢可选省流。")
                    }
                }
            }
            TVSettingsGroup(title: "外观") {
                TVSettingToggleRow(
                    "禁用渐变背景",
                    subtitle: Text("如果页面背景透明或显示异常，请尝试开启此选项。"),
                    isOn: $general.generalDisableMaterialBackground
                )
                iconOptions
            }
            TVSettingsGroup(title: "高级") {
                TVSettingToggleRow(
                    "开发者模式",
                    subtitle: Text("记录播放事件，并显示播放时间轴。"),
                    isOn: $general.developerModeEnabled
                )
            }
        }
        .defaultFocus($startupFocused, true)
    }

    private var startupPicker: some View {
        Menu {
            ForEach(TVStartupTab.allCases.filter { $0 != .recommended || appViewModel.capabilities.hasHomeFeed }, id: \.self) { tab in
                Button(tab.displayTitle) { appViewModel.generalSettingsViewModel.tvStartupTab = tab }
            }
        } label: {
            TVSettingValueRow("启动默认打开", value: Text(appViewModel.startupTab.displayTitle))
        }
        .tvSettingMenuStyle()
        .focused($startupFocused)
        .accessibilityLabel("启动默认打开")
        .accessibilityValue(appViewModel.startupTab.displayTitle)
        .accessibilityIdentifier("tv.settings.general.startup")
    }

    private var exitDelayPicker: some View {
        let settings = appViewModel.playerSettingsViewModel
        return Menu {
            ForEach(PlayerSettingModel.timeArray.indices, id: \.self) { index in
                Button(PlayerSettingModel.timeArray[index]) { settings.getTimeSecond(index: index) }
            }
        } label: {
            TVSettingValueRow(
                "自动退出直播间时间",
                value: Text(PlayerSettingModel.timeArray[settings.openExitPlayerViewWhenLiveEndSecondIndex])
            )
        }
        .tvSettingMenuStyle()
    }

    private var iconOptions: some View {
        TVSegmentedCardRow(title: "应用图标") {
            ForEach(TVAppIconSettingsModel.Choice.allCases) { choice in
                TVSettingOptionButton(
                    title: choice.title,
                    previewAsset: choice.previewAssetName,
                    isSelected: appIconSettings.selection == choice
                ) {
                    guard !isVodDemo else { return }
                    Task { await appIconSettings.select(choice) }
                }
                .focused($focusedIcon, equals: choice)
            }
        }
        .disabled(isVodDemo || appIconSettings.applyingChoice != nil)
        .onChange(of: appIconSettings.isShowingError) { _, showingError in
            if !showingError { focusedIcon = appIconSettings.selection }
        }
    }
}
