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
    @Environment(\.usesFullUI) private var usesFullUI
    @FocusState var focused: Bool
    @FocusState private var startupFocused: Bool
    @FocusState private var focusedIcon: TVAppIconSettingsModel.Choice?
    @StateObject var settingStore = SettingStore()
    @State private var appIconSettings = TVAppIconSettingsModel()
    // Match the leading content inset of the native tvOS buttons in this column.
    private let pickerTitleInset: CGFloat = 30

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
        Group {
            if usesFullUI {
                fullUISettings
            } else {
                compactSettings
            }
        }
        .onExitCommand(perform: usesFullUI ? nil : onClose)
        .tvFullUIBackCommand(enabled: usesFullUI && onClose != nil && !appIconSettings.isShowingError) {
            onClose?()
        }
        .alert("无法更换应用图标", isPresented: $appIconSettings.isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(appIconSettings.errorMessage)
        }
    }

    private var fullUISettings: some View {
        @Bindable var player = appViewModel.playerSettingsViewModel
        @Bindable var general = appViewModel.generalSettingsViewModel

        return TVSettingsColumn {
            TVSettingsPanelHeader(title: "通用设置", subtitle: "设置启动页面、播放偏好和应用外观。")
            TVSettingsGroup(title: "启动与播放") {
                startupPicker
                TVSettingToggleRow(
                    "直播结束后自动退出直播间",
                    subtitle: Text("部分平台短暂断流可能触发误退出，建议保持关闭。"),
                    isOn: $player.openExitPlayerViewWhenLiveEnd
                )
                .focused($focused)
                if player.openExitPlayerViewWhenLiveEnd {
                    exitDelayPicker
                }
                TVSettingToggleRow("匹配系统帧率", isOn: $settingStore.syncSystemRate)
                if appViewModel.pluginAvailability.hasAvailablePlugins {
                    TVSettingToggleRow("剧集自动连播", isOn: $general.vodAutoplayEnabled)
                        .accessibilityHint("进入片尾时提示并自动播放下一集。")
                    TVSegmentedCardRow(title: "默认画质") {
                        ForEach(DefaultPlaybackQuality.allCases, id: \.self) { quality in
                            TVSettingOptionButton(title: quality.title, isSelected: player.defaultPlaybackQuality == quality) {
                                player.defaultPlaybackQuality = quality
                            }
                            .accessibilityHint("进入直播间时按可用画质尽量匹配；网络较慢可选省流。")
                        }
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
            ForEach(TVStartupTab.allCases, id: \.self) { tab in
                Button(tab.displayTitle) { appViewModel.generalSettingsViewModel.tvStartupTab = tab }
            }
        } label: {
            TVSettingValueRow("启动默认打开", value: Text(appViewModel.fullUIStartupTab.displayTitle))
        }
        .tvSettingMenuStyle()
        .focused($startupFocused)
        .accessibilityLabel("启动默认打开")
        .accessibilityValue(appViewModel.fullUIStartupTab.displayTitle)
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

    private var compactSettings: some View {
        @Bindable var playerSettingModel = appViewModel.playerSettingsViewModel
        @Bindable var generalSettingModel = appViewModel.generalSettingsViewModel

        return ScrollView(.vertical) {
            VStack(spacing: usesFullUI ? 12 : 50) {
                Toggle(isOn: $playerSettingModel.openExitPlayerViewWhenLiveEnd) {
                    Text("直播结束后自动退出直播间（不推荐）")
                        .foregroundColor(.primary)
                }
                .generalSettingsRow(fullUI: usesFullUI)
                .focused($focused)

                if playerSettingModel.openExitPlayerViewWhenLiveEnd {
                    HStack {
                        Text("自动退出直播间时间：")
                            .foregroundColor(.primary)
                            .padding(.leading, usesFullUI ? pickerTitleInset : 0)
                        Spacer()
                        Menu(content: {
                            ForEach(PlayerSettingModel.timeArray.indices, id: \.self) { index in
                                Button(PlayerSettingModel.timeArray[index]) {
                                    playerSettingModel.getTimeSecond(index: index)
                                }
                            }
                        }, label: {
                            Text("\(PlayerSettingModel.timeArray[playerSettingModel.openExitPlayerViewWhenLiveEndSecondIndex])")
                                .foregroundColor(.primary)
                                .frame(width: usesFullUI ? nil : 250, alignment: .center)
                        })
                    }
                    .generalSettingsRow(fullUI: usesFullUI)
                }

                Toggle(isOn: $settingStore.syncSystemRate) {
                    Text("匹配系统帧率")
                        .foregroundColor(.primary)
                }
                .generalSettingsRow(fullUI: usesFullUI)

                playbackAndAppearance

                Toggle(isOn: $generalSettingModel.developerModeEnabled) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("开发者模式")
                            .foregroundColor(.primary)
                        if usesFullUI {
                            Text("记录播放事件，并显示播放时间轴。")
                                .font(TVFullUIType.cardMeta)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .tvReadableCopy()
                        } else {
                            Text("记录播放事件，并显示播放时间轴。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .frame(minHeight: usesFullUI ? TVFullUILayout.defaultControlHeight : 72)
            }
            .padding(.vertical, usesFullUI ? TVFullUILayout.verticalSafeArea : 50)
        }
    }

    private var playbackAndAppearance: some View {
        @Bindable var playerSettingModel = appViewModel.playerSettingsViewModel
        @Bindable var generalSettingModel = appViewModel.generalSettingsViewModel
        return Group {
            if appViewModel.pluginAvailability.hasAvailablePlugins {
                Toggle(isOn: $generalSettingModel.vodAutoplayEnabled) {
                    Text("剧集自动连播")
                        .foregroundColor(.primary)
                }
                .frame(minHeight: TVFullUILayout.defaultControlHeight)
                .accessibilityHint("进入片尾时提示并自动播放下一集。")

                HStack {
                    Text("默认画质")
                        .padding(.leading, pickerTitleInset)
                    Spacer()
                    Picker("默认画质", selection: $playerSettingModel.defaultPlaybackQuality) {
                        ForEach(DefaultPlaybackQuality.allCases, id: \.self) { quality in
                            Text(quality.title)
                                .tag(quality)
                        }
                    }
                    .labelsHidden()
                    .accessibilityLabel("默认画质")
                }
                .frame(minHeight: TVFullUILayout.defaultControlHeight)
                .accessibilityHint("进入直播间时按可用画质尽量匹配；网络较慢可选省流。")
            }

            if appViewModel.pluginAvailability.hasAvailablePlugins {
                Toggle(isOn: $generalSettingModel.generalDisableMaterialBackground) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("禁用渐变背景")
                            .foregroundColor(.primary)
                        Text("如果页面背景透明或显示异常，请尝试开启此选项。")
                            .font(TVFullUIType.cardMeta)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .tvReadableCopy()
                    }
                }
                .frame(minHeight: TVFullUILayout.defaultControlHeight)
            } else {
                Toggle(isOn: $generalSettingModel.generalDisableMaterialBackground) {
                    Text("禁用渐变背景")
                        .foregroundColor(.primary)
                }
                .frame(height: 45)
            }

            let iconPicker = Picker(
                selection: Binding(
                    get: { appIconSettings.selection },
                    set: { choice in
                        guard !isVodDemo else { return }
                        Task { await appIconSettings.select(choice) }
                    }
                )
            ) {
                ForEach(TVAppIconSettingsModel.Choice.allCases) { choice in
                    Label {
                        Text(choice.title)
                    } icon: {
                        Image(choice.previewAssetName)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 50, height: 30)
                            .clipShape(.rect(cornerRadius: 6))
                    }
                        .tag(choice)
                }
            } label: {
                Label {
                    Text("应用图标")
                } icon: {
                    Image(appIconSettings.selection.previewAssetName)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 50, height: 30)
                        .clipShape(.rect(cornerRadius: 6))
                }
            }
            .generalSettingsRow(fullUI: usesFullUI)
            .disabled(isVodDemo || appIconSettings.applyingChoice != nil)

            if appViewModel.pluginAvailability.hasAvailablePlugins {
                HStack {
                    Text("应用图标")
                        .padding(.leading, pickerTitleInset)
                    Spacer()
                    iconPicker.labelsHidden()
                }
            } else {
                iconPicker
                Text("如果您的页面部分背景不正常（如页面背景透明）,请尝试打开这个选项。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(height: 45)
            }
        }
    }

}

private extension View {
    @ViewBuilder
    func generalSettingsRow(fullUI: Bool) -> some View {
        if fullUI {
            frame(minHeight: TVFullUILayout.defaultControlHeight)
        } else {
            frame(height: 45)
        }
    }
}
