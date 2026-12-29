//
//  PlatformDetailViewControllerWrapper.swift
//  AngelLive
//
//  Created by pangchong on 10/21/25.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets

/// 平台详情页面包装器
/// 负责管理导航状态和命名空间，解决 PiP 模式下导航状态丢失的问题
struct PlatformDetailViewControllerWrapper: View {
    let platform: Platformdescription
    @Environment(AppFavoriteModel.self) private var favoriteModel
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @Environment(\.presentToast) private var presentToast
    @Environment(\.displayScale) private var displayScale

    @State private var showCapabilitySheet = false
    @State private var searchPlatform: Platformdescription?

    /// 共享导航状态 - 在 PiP 背景/前台切换时保持稳定
    @State private var navigationState = LiveRoomNavigationState()
    /// 共享命名空间 - 用于 zoom 过渡动画
    @Namespace private var roomTransitionNamespace

    var body: some View {
        let searchKinds = PlatformRoomSearchView.availableSearchKinds(for: platform, pluginAvailability: pluginAvailability)
        playerPresentation
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !searchKinds.isEmpty {
                        Button {
                            searchPlatform = platform
                        } label: {
                            KubaiMenuTemplateImages.shared.image(.search, displayScale: displayScale)
                        }
                        .accessibilityLabel(DirectStreamPlatformIdentity.isDirectStream(platform.liveType)
                            ? "搜索直链" : (searchKinds.contains(.share) ? "搜索直播间" : "搜索主播和直播间"))
                    }

                    LiveRoomDensityToolbarMenu()

                    if !DirectStreamPlatformIdentity.isDirectStream(platform.liveType),
                       !PlaylistPlatformIdentity.isPlaylist(platform.liveType) {
                        Button {
                            showCapabilitySheet = true
                        } label: {
                            KubaiMenuTemplateImages.shared.image(.info, displayScale: displayScale)
                        }
                        .accessibilityLabel("插件信息")
                    }
                }
            }
            .sheet(isPresented: $showCapabilitySheet) {
                PlatformCapabilitySheet(liveType: platform.liveType)
            }
            .navigationDestination(item: $searchPlatform) { platform in
                PlatformRoomSearchView(platform: platform)
                    .apiCredentialContentIdentity(pluginId: platform.pluginId)
                    .tabBarHidden()
            }
    }

    private var baseView: some View {
        PlatformDetailViewControllerRepresentable(
            platform: platform,
            navigationState: navigationState,
            namespace: roomTransitionNamespace,
            favoriteModel: favoriteModel,
            pluginAvailability: pluginAvailability,
            presentToast: presentToast
        )
        .ignoresSafeArea(.container, edges: .bottom)
    }

    @ViewBuilder
    private func playerDestination(_ route: RoomPlayerRoute) -> some View {
        DetailPlayerView(route)
            .roomEntryTransition(route.animation)
    }

    private var playerPresentation: some View {
        baseView
            .roomPlayerPushDestination(navigationState) { route in
                playerDestination(route).tabBarHidden()
            }
            .roomPlayerZoomCover(navigationState, namespace: roomTransitionNamespace) { route in
                playerDestination(route)
            }
    }
}

/// UIKit 控制器的 UIViewControllerRepresentable 包装
private struct PlatformDetailViewControllerRepresentable: UIViewControllerRepresentable {
    let platform: Platformdescription
    let navigationState: LiveRoomNavigationState
    let namespace: Namespace.ID
    let favoriteModel: AppFavoriteModel
    let pluginAvailability: PluginAvailabilityService
    let presentToast: PresentToastAction

    func makeUIViewController(context: Context) -> PlatformDetailViewController {
        let vc = PlatformDetailViewController(
            viewModel: PlatformDetailViewModel(platform: platform),
            navigationState: navigationState,
            namespace: namespace,
            favoriteModel: favoriteModel,
            pluginAvailability: pluginAvailability
        )
        let presenter = presentToast
        vc.toastPresenter = { presenter($0) }
        return vc
    }

    func updateUIViewController(_ uiViewController: PlatformDetailViewController, context: Context) {
        let presenter = presentToast
        uiViewController.toastPresenter = { presenter($0) }
    }
}
