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
    @StateObject var settingStore = SettingStore()
    @State private var appIconSettings = TVAppIconSettingsModel()
    @AppStorage("SimpleLive.Setting.ShowHomeRecommendation") private var showHomeRecommendation = true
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

        @Bindable var playerSettingModel = appViewModel.playerSettingsViewModel
        @Bindable var generalSettingModel = appViewModel.generalSettingsViewModel
        @Bindable var appIconSettings = appIconSettings

        ScrollView(.vertical) {
            VStack(spacing: 50) {

            Toggle(isOn: $playerSettingModel.openExitPlayerViewWhenLiveEnd) {
                Text("直播结束后自动退出直播间（不推荐）")
                    .foregroundColor(.primary)
            }
                .frame(height: 45)
                .focused($focused)

            if playerSettingModel.openExitPlayerViewWhenLiveEnd {
                HStack {
                    Text("自动退出直播间时间：")
                        .foregroundColor(.primary)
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
                            .frame(width: 250, alignment: .center)
                    })
                }
                .frame(height: 45)
            }

            Toggle(isOn: $settingStore.syncSystemRate) {
                Text("匹配系统帧率")
                    .foregroundColor(.primary)
            }
                .frame(height: 45)

            if appViewModel.pluginAvailability.hasAvailablePlugins {
                Toggle(isOn: $showHomeRecommendation) {
                    Text("默认进入推荐页面")
                        .foregroundColor(.primary)
                }
                .frame(height: 45)
                .accessibilityHint("关闭后保留推荐页面，并在启动时默认选中收藏。")

                Toggle(isOn: $generalSettingModel.vodAutoplayEnabled) {
                    Text("剧集自动连播")
                        .foregroundColor(.primary)
                }
                .frame(height: 45)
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
                }
                .frame(height: 45)
                .accessibilityHint("进入直播间时按可用画质尽量匹配；网络较慢可选省流。")
            }

            if appViewModel.pluginAvailability.hasAvailablePlugins {
                Toggle(isOn: $generalSettingModel.generalDisableMaterialBackground) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("禁用渐变背景")
                            .foregroundColor(.primary)
                        Text("如果您的页面部分背景不正常（如页面背景透明），请尝试打开这个选项。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 72)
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
            .frame(height: 45)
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

                Toggle(isOn: $generalSettingModel.developerModeEnabled) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("开发者模式")
                            .foregroundColor(.primary)
                        Text("记录播放事件，并显示播放时间轴。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .frame(minHeight: 72)
            }
            .modifier(GeneralTogglePresentation(usesFullUI: appViewModel.pluginAvailability.hasAvailablePlugins))
            .padding(.vertical, 50)
        }
        // FullUI 的原生聚焦胶囊会超出滚动区域，保留两端放大后的完整轮廓。
        .scrollClipDisabled(appViewModel.pluginAvailability.hasAvailablePlugins)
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
}

private struct GeneralTogglePresentation: ViewModifier {
    let usesFullUI: Bool

    func body(content: Content) -> some View {
        if usesFullUI {
            content.toggleStyle(GeneralSettingsToggleStyle())
        } else {
            content
        }
    }
}

private struct GeneralSettingsToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack {
                configuration.label
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(configuration.isOn ? "已开启" : "已关闭")
                    .fixedSize()
            }
        }
        .accessibilityAddTraits(.isToggle)
    }
}
