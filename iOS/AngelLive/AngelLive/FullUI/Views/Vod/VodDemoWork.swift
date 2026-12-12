#if DEBUG && canImport(KSPlayer)
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
import SwiftUI

struct VodDemoAppRoot: View {
    let sandbox: VodDemoSandbox
    @State private var selection: TabSelection = .home
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        tabs
            .fullUIWindowContext(isEnabled: true)
            .fullUINavigationStyle(enabled: true)
            .fullUIArcLoadingStyle(isEnabled: true)
            .installToast(position: .top)
            .environment(sandbox.pluginAvailability)
            .environment(sandbox.history)
            .environment(sandbox.favorite)
    }

    @ViewBuilder
    private var tabs: some View {
        if #available(iOS 18.0, *) {
            TabView(selection: $selection) {
                Tab(value: TabSelection.home) { demo } label: { demoTabLabel }
                Tab(value: TabSelection.settings) { settings } label: { settingsTabLabel }
            }
            .tabViewStyle(.sidebarAdaptable)
        } else {
            TabView(selection: $selection) {
                demo.tabItem { demoTabLabel }.tag(TabSelection.home)
                settings.tabItem { settingsTabLabel }.tag(TabSelection.settings)
            }
        }
    }

    private var demoTabLabel: Label<Text, SwiftUI.Image> {
        Label { Text("演示") } icon: { tabIcon(.film, for: .home) }
    }

    private var settingsTabLabel: Label<Text, SwiftUI.Image> {
        Label { Text("设置") } icon: { tabIcon(.settings, for: .settings) }
    }

    private func tabIcon(_ kind: FullUITabBarIconKind, for tab: TabSelection) -> SwiftUI.Image {
        FullUITabBarKubaiIcons.shared.image(
            for: kind, isSelected: selection == tab, colorScheme: colorScheme,
            displayScale: displayScale, isIPad: AppConstants.Device.isIPad
        )
    }

    private var demo: some View {
        VodDemoRoot()
            .fullUITabBarSelection(tab: .home, selection: $selection)
    }

    private var settings: some View {
        NavigationStack {
            GeneralSettingView()
                .fullUITabBarVisibilityRoot()
        }
        .fullUITabBarSelection(tab: .settings, selection: $selection)
    }
}

private struct VodDemoRoot: View {
    @State private var path: [VodDemoWork] = []
    @State private var didLaunch = false

    var body: some View {
        NavigationStack(path: $path) {
            MediaShowcase(items: VodDemoWork.allCases, featured: .series, title: \.title, category: \.categoryTitle,
                         synopsis: \.synopsis, artwork: \.featuredImage) { path.append($0) }
            .toolbar(.hidden, for: .navigationBar)
            .fullUITabBarVisibilityRoot()
            .navigationDestination(for: VodDemoWork.self) { work in
                if VodRouting.usesDirectPlayer(work.room) {
                    DetailPlayerView(viewModel: RoomInfoViewModel(room: work.room))
                        .playerHandlesNavigationBack()
                        .environment(\.fullUIRoomPlayerPushed, true)
                } else {
                    VodWorkDetailView(room: work.room, presentsOverSource: false)
                        .environment(\.fullUIRoomPlayerPushed, true)
                        .environment(\.roomPlayerSwipeAction, RoomPlayerSwipeAction(id: work) { transaction in
                            guard path.last == work else { return }
                            withTransaction(transaction) { _ = path.removeLast() }
                        })
                        .fullUIWindowContext()
                        .playerHandlesNavigationBack()
                        .interactiveDismissDisabled()
                }
            }
        }
        .task {
            guard !didLaunch else { return }
            await Task.yield()
            guard !Task.isCancelled, !didLaunch else { return }
            didLaunch = true
            if path.isEmpty { path = [.launchWork] }
        }
    }
}
#endif
