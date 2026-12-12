//
//  AdaptivePlatformView.swift
//  AngelLive
//
//  根据插件安装状态自适应显示平台网格或配置页。
//  有插件时显示平台卡片 + 底部订阅管理，无插件时显示完整配置页。
//

import SwiftUI
import AngelLiveCore
import SharedAssets

struct AdaptivePlatformView: View {
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @State private var showAddSheet = false
    @State private var navigationPath: [AdaptivePlatformRoute] = []
    @State private var pendingPluginSourceURLs: [String]?

    var body: some View {
        NavigationStack(path: $navigationPath) {
            Group {
                if pluginAvailability.hasAvailablePlugins {
                    IOSPlatformPage(open: { navigationPath.append(.platform($0)) }, addContent: { showAddSheet = true })
                        .sheet(isPresented: $showAddSheet, onDismiss: openPendingPluginSources) {
                            NavigationStack {
                                PluginSourceAddView { sourceURLs in
                                    pendingPluginSourceURLs = sourceURLs
                                }
                            }
                        }
                } else {
                    ShellConfigView(onOpenPluginSources: openPluginSources)
                }
            }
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

    private func openPluginSources(_ sourceURLs: [String]) {
        navigationPath.append(.pluginSources(sourceURLs))
    }

    private func openPendingPluginSources() {
        guard let sourceURLs = pendingPluginSourceURLs else { return }
        pendingPluginSourceURLs = nil
        openPluginSources(sourceURLs)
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

    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @Environment(PlatformViewModel.self) private var viewModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.displayScale) private var displayScale
    @State private var showAppearance = false
    @State private var customPlatform: Platformdescription?
    @State private var gridWidth: CGFloat = 0

    private var platformIdiom: PlatformDeviceIdiom { horizontalSizeClass == .regular ? .pad : .phone }

    var body: some View {
        IOSPlatformGrid(platforms: viewModel.platformInfo, catalogRevision: pluginAvailability.catalogRevision) {
            open($0)
        } customize: {
            customPlatform = $0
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
