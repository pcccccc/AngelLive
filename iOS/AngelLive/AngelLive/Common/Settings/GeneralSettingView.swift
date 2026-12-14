//
//  GeneralSettingView.swift
//  AngelLive
//
//  Created by pangchong on 10/17/25.
//

import SwiftUI
import AngelLiveCore
import SharedAssets

struct GeneralSettingView: View {
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @State private var generalSettingModel = GeneralSettingModel()
    @State private var playerSettingModel = PlayerSettingModel()
    @State private var appIconSettings = AppIconSettingsModel()
    @AppStorage(HomePagePreference.storageKey, store: .shared)
    private var homePagePreference = HomePagePreference.recommendations
    @AppStorage(HomePagePreference.selectedPluginStorageKey, store: .shared)
    private var selectedHomePluginId = ""

    var body: some View {
        @Bindable var appIconSettings = appIconSettings
        let isFullUI = pluginAvailability.hasAvailablePlugins

        List {
            Section {
                Picker(selection: $homePagePreference) {
                    ForEach(HomePagePreference.allCases, id: \.self) { preference in
                        Text(preference.displayName)
                            .tag(preference)
                    }
                } label: {
                    FullUISettingRowLabel("首页内容", icon: .home, palette: .brandCoral)
                }
                .pickerStyle(.navigationLink)
            } header: {
                Text("首页")
            } footer: {
                if isFullUI && AppConstants.Device.isIPad {
                    Text("选择启动时默认进入推荐首页，或默认选中收藏页面；首页栏目始终保留。")
                } else {
                    Text("选择首页展示插件提供的推荐内容，或直接展示原来的收藏页面。")
                }
            }

            Section {
                Picker(
                    selection: Binding(
                        get: { appIconSettings.selection },
                        set: { choice in
                            Task { await appIconSettings.select(choice) }
                        }
                    )
                ) {
                    ForEach(AppIconSettingsModel.Choice.allCases) { choice in
                        Text(choice.title)
                            .tag(choice)
                    }
                } label: {
                    HStack(spacing: IOSSettingRowMetrics.iconToTitleSpacing) {
                        Image(appIconSettings.selection.previewAssetName)
                            .resizable()
                            .scaledToFill()
                            .frame(width: IOSSettingRowMetrics.iconFrameWidth, height: IOSSettingRowMetrics.iconSize)
                            .clipShape(.rect(cornerRadius: 6, style: .continuous))
                            .padding(.leading, IOSSettingRowMetrics.leadingOpticalOffset)
                            .accessibilityHidden(true)

                        Text("应用图标")
                            .font(.body)
                            .foregroundStyle(.primary)
                            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    }
                }
                .pickerStyle(.navigationLink)
                .disabled(!appIconSettings.allowsSelection || appIconSettings.applyingChoice != nil)

                Toggle(isOn: materialBackgroundEnabled) {
                    FullUISettingRowLabel("动态渐变背景", icon: .palette, palette: .violet)
                }
                .tint(AppConstants.Colors.accent)
            } header: {
                Text("外观")
            } footer: {
                Text("动态渐变背景会根据直播封面生成沉浸式背景效果。")
            }

            Section {
                if isFullUI {
                    if #available(iOS 18.0, *) {
                        Picker(selection: $generalSettingModel.roomEntryAnimation) {
                            Text("缩放").tag(RoomEntryAnimation.zoom)
                            Text("推入").tag(RoomEntryAnimation.push)
                        } label: {
                            FullUISettingRowLabel("进入房间动画", icon: .maximize, palette: .skyCyan)
                        }
                        .pickerStyle(.navigationLink)
                    }

                    Picker(selection: $playerSettingModel.defaultPlaybackQuality) {
                        ForEach(DefaultPlaybackQuality.allCases, id: \.self) { quality in
                            Text(quality.title)
                                .tag(quality)
                        }
                    } label: {
                        FullUISettingRowLabel("默认画质", icon: .tv, palette: .systemBlue)
                    }
                    .pickerStyle(.navigationLink)

                    Toggle(isOn: $generalSettingModel.vodAutoplayEnabled) {
                        FullUISettingRowLabel("剧集自动连播", icon: .clapperboard, palette: .mintTeal)
                    }
                    .tint(AppConstants.Colors.accent)

                    Toggle(isOn: $playerSettingModel.mixWithOtherAudio) {
                        FullUISettingRowLabel("与其他应用同时播放", icon: .music, palette: .indigo)
                    }
                    .tint(AppConstants.Colors.accent)
                }

                Toggle(isOn: $generalSettingModel.enablePlayerGesture) {
                    FullUISettingRowLabel("播放层滑动手势", icon: .hand, palette: .amberOrange)
                }
                .tint(AppConstants.Colors.accent)
            } header: {
                Text("播放")
            } footer: {
                if isFullUI {
                    Text("进入直播间时按可用画质尽量匹配；网络较慢可选省流。\n开启与其他应用同时播放后，播放不会中断其他应用的音频，但锁屏媒体控制与画中画可能暂不可用。\n开启滑动手势后，在播放器左侧上下滑动调节亮度，右侧上下滑动调节音量。")
                } else {
                    Text("开启后，在播放器左侧上下滑动调节亮度，右侧上下滑动调节音量。")
                }
            }
        }
        .listStyle(.insetGrouped)
        .environment(\.defaultMinListRowHeight, 44)
        .navigationTitle("通用")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: homePagePreference) { _, preference in
            if preference == .recommendations {
                selectedHomePluginId = ""
            }
        }
        .alert("无法更换应用图标", isPresented: $appIconSettings.isShowingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(appIconSettings.errorMessage)
        }
    }

    private var materialBackgroundEnabled: Binding<Bool> {
        Binding(
            get: { !generalSettingModel.generalDisableMaterialBackground },
            set: { generalSettingModel.generalDisableMaterialBackground = !$0 }
        )
    }
}
