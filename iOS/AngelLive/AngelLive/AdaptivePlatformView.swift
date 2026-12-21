//
//  AdaptivePlatformView.swift
//  AngelLive
//

import SwiftUI
import AngelLiveCore
import SharedAssets

struct AdaptivePlatformView: View {
    @Environment(\.applicationCapabilities) private var capabilities
    @State private var showAddSheet = false
    @State private var navigationPath: [AdaptivePlatformRoute] = []
    @State private var player = LiveRoomNavigationState()

    var body: some View {
        NavigationStack(path: $navigationPath) {
            IOSPlatformPage(
                open: { navigationPath.append(.platform($0)) },
                addContent: { showAddSheet = true },
                isEmpty: !capabilities.hasAnyPlayableSource
            )
            .sourceAddSheet(isPresented: $showAddSheet, onPlayDirectStream: { player.navigate(to: $0) }) { urls in
                navigationPath.append(.pluginSources(urls))
            }
            .modifier(DirectStreamPlayerDestination(player: player))
            .navigationDestination(for: AdaptivePlatformRoute.self) { route in
                switch route {
                case .platform(let platform):
                    platformDestination(platform)
                case .pluginSources(let sourceURLs):
                    PluginManagementView(entry: .sources(sourceURLs))
                        .fullUITabBarHidden()
                }
            }
        }
    }

    private func platformDestination(_ platform: Platformdescription) -> some View {
        PlatformDetailViewControllerWrapper(platform: platform)
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle(platform.title)
            .fullUITabBarHidden()
    }

    private enum AdaptivePlatformRoute: Hashable {
        case platform(Platformdescription)
        case pluginSources([String])
    }

}

// MARK: - 平台网格

struct IOSPlatformPage: View {
    let open: (Platformdescription) -> Void
    var addContent: (() -> Void)?
    var isEmpty = false

    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @Environment(PlatformViewModel.self) private var viewModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.displayScale) private var displayScale
    @State private var showAppearance = false
    @State private var customPlatform: Platformdescription?
    @State private var gridWidth: CGFloat = 0

    private var platformIdiom: PlatformDeviceIdiom { horizontalSizeClass == .regular ? .pad : .phone }

    var body: some View {
        Group {
            if isEmpty, let addContent {
                FullUIEmptyStateView(
                    icon: .link, tone: .accent, surface: .page,
                    title: "还没有内容来源",
                    message: "支持直接添加 m3u8 / flv 直播流链接、M3U 播放列表或订阅源。"
                ) {
                    Button(action: addContent) {
                        Label {
                            Text("添加来源或链接")
                        } icon: {
                            FullUIKubaiLineTemplateImages.shared.image(
                                .plus, size: 18, canvasSide: 20, strokeWidth: 2.2, displayScale: displayScale
                            )
                        }
                        .frame(minHeight: PluginManagementLayout.minimumTarget)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(AppConstants.Colors.accent)
                    .accessibilityIdentifier("platform.empty.add")
                }
            } else {
                IOSPlatformGrid(platforms: viewModel.platformInfo, catalogRevision: pluginAvailability.catalogRevision) {
                    open($0)
                } customize: {
                    customPlatform = $0
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
        .fullUITabBarVisibilityRoot()
        .navigationTitle("配置")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showAppearance = true
                } label: {
                    FullUIKubaiLineTemplateImages.shared.image(.sliders, displayScale: displayScale)
                }
                .accessibilityLabel("配置页外观")
                .accessibilityIdentifier("platform.appearance.open")
                if let addContent {
                    Button(action: addContent) {
                        FullUIKubaiLineTemplateImages.shared.image(.plus, strokeWidth: 2.2, displayScale: displayScale)
                    }
                    .accessibilityLabel("添加来源")
                    .accessibilityIdentifier("platform.add")
                }
            }
        }
        .sheet(isPresented: $showAppearance) {
            NavigationStack {
                IOSPlatformAppearancePage(showsDone: true, gridWidth: gridWidth, idiom: platformIdiom)
            }
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $customPlatform) { platform in
            NavigationStack {
                IOSPlatformAppearanceCardEditor(
                    platform: platform, showsDone: true, gridWidth: gridWidth, idiom: platformIdiom
                )
            }
            .presentationDragIndicator(.visible)
        }
    }
}
