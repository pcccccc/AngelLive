import AngelLiveCore
import SharedAssets
import SwiftUI

struct PlatformView: View {
    var isSelected: Bool = false
    let open: (Platformdescription) -> Void

    @Environment(PlatformViewModel.self) private var platforms
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @Environment(PluginSourceManager.self) private var sourceManager: PluginSourceManager?
    @Environment(StreamBookmarkService.self) private var bookmarkService: StreamBookmarkService?
    @Environment(\.applicationCapabilities) private var capabilities
    @State private var refreshCoordinator = ManualRefreshCoordinator()
    @State private var showingAddSource = false
    @State private var showingPluginManagement = false
    @State private var addedSourceURLs: [String] = []
    @State private var showingAppearance = false
    @State private var showingManagement = false
    @State private var selectedCard: Platformdescription?
    @State private var gridWidth: CGFloat = 0
    @Environment(\.platformAppearanceLibrary) private var library
    private var store: PlatformAppearanceStore { library?.store ?? .shared }

    var body: some View {
        let snapshot = store.snapshot
        let needsSource = library == nil && !capabilities.hasAnyPlayableSource
        let ordered = needsSource ? [] : store.orderedPlatforms(platforms.platformInfo)
        let order = ordered.map(\.pluginId)
        ScrollView {
            PlatformAppearanceGridLayout(
                idiom: .mac, density: snapshot.gridDensity, aspect: snapshot.cardAspect,
                metrics: snapshot.metrics(for: .mac), spacing: 16, horizontalPadding: 20
            ) {
                ForEach(ordered, id: \.pluginId) { platform in
                    let appearance = cardAppearance(for: platform, in: snapshot)
                    Button { open(platform) } label: {
                        PlatformAppearanceCard(
                            pluginID: platform.pluginId, title: platform.title, liveType: platform.liveType,
                            appearance: appearance, snapshot: snapshot, idiom: .mac,
                            defaultBackground: .shared("platform-bg"), catalogRevision: pluginAvailability.catalogRevision
                        )
                    }
                    .buttonStyle(MacPlatformCardButtonStyle())
                    .contextMenu {
                        if store.isReady {
                            PlatformAppearanceCardActions(pluginID: platform.pluginId, orderedIDs: order) {
                                selectedCard = platform
                            }
                        }
                    }
                    .accessibilityLabel(Text(verbatim: platform.title))
                    .accessibilityIdentifier("platform.card.\(platform.pluginId)")
                    .platformAppearanceGridSpan(appearance.spansTwoColumns)
                }
            }
            .padding(.vertical, 20)
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .refreshable {
            await performManualRefresh()
        }
        .overlay {
            if needsSource {
                ContentUnavailableView {
                    Label("还没有内容来源", systemImage: MacPlatformIconProvider.directStreamSymbol)
                } description: {
                    Text("支持直接添加 m3u8 / flv 直播流链接、M3U 播放列表或订阅源。")
                } actions: {
                    Button("添加来源或链接", systemImage: "plus") { showingAddSource = true }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
        .navigationTitle("全部配置")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Picker("列数密度", selection: Binding(
                    get: { store.snapshot.gridDensity },
                    set: { store.updateGlobal(\.gridDensity, to: $0) }
                )) {
                    ForEach(PlatformGridDensity.allCases, id: \.self) { Text($0.appearanceTitle).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(!store.isReady || snapshot.metrics(for: .mac).useCustomMetrics)

                Button("配置页外观", systemImage: "slider.horizontal.3") { showingAppearance.toggle() }
                    .accessibilityIdentifier("platform.appearance.open")
                    .popover(isPresented: $showingAppearance, arrowEdge: .top) {
                        MacPlatformAppearancePopover {
                            showingAppearance = false
                            showingManagement = true
                        }
                        .disabled(!store.isReady)
                    }

                if library == nil {
                    Button("添加来源", systemImage: "plus") { showingAddSource = true }
                        .labelStyle(.titleAndIcon)
                        .help("添加来源")
                }
            }
        }
        .sheet(isPresented: $showingAddSource, onDismiss: {
            showingPluginManagement = !addedSourceURLs.isEmpty
        }) {
            if let sourceManager {
                MacPluginAddSourceView { urls in
                    await MacPluginManagementView.prepareLocalMetadata(
                        pluginIDs: pluginAvailability.installedPluginIds + sourceManager.remotePlugins.map(\.id),
                        manager: sourceManager
                    )
                    guard !Task.isCancelled else { return }
                    addedSourceURLs = urls
                }
            }
        }
        .sheet(isPresented: $showingPluginManagement, onDismiss: { addedSourceURLs = [] }) {
            MacPluginManagementView(addedSourceURLs: addedSourceURLs)
        }
        .sheet(isPresented: $showingManagement) {
            MacPlatformAppearanceSettingsSheet(gridWidth: gridWidth)
        }
        .sheet(isPresented: Binding(
            get: { selectedCard != nil },
            set: { if !$0 { selectedCard = nil } }
        )) {
            if let selectedCard {
                MacPlatformAppearanceCardSheet(platform: selectedCard, gridWidth: gridWidth)
            }
        }
        .modifier(
            MacPageRefreshRegistration(
                isSelected: isSelected && library == nil,
                action: MacPageRefreshAction(id: ObjectIdentifier(refreshCoordinator), perform: triggerManualRefresh)
            )
        )
    }

    private func triggerManualRefresh() {
        guard library == nil else { return }
        refreshCoordinator.trigger {
            await executeCatalogRefresh()
        }
    }

    @MainActor
    private func performManualRefresh() async {
        guard library == nil else { return }
        await refreshCoordinator.refresh {
            await executeCatalogRefresh()
        }
    }

    @MainActor
    private func executeCatalogRefresh() async {
        await pluginAvailability.refresh()
        if let bookmarkService {
            await bookmarkService.syncFromCloud()
        }
        _ = await PlaylistSyncService.shared.sync()
        _ = await PlatformAppearanceSyncService.shared.sync()
    }

    private func cardAppearance(
        for platform: Platformdescription, in snapshot: PlatformAppearanceSnapshot
    ) -> PlatformCardAppearanceOverride {
        var appearance = snapshot.appearance(for: platform.pluginId)
        if DirectStreamPlatformIdentity.isDirectStream(platform.liveType), appearance.logoMode == .auto {
            appearance.logoMode = .symbol(name: MacPlatformIconProvider.directStreamSymbol, tintHex: nil)
        }
        return appearance
    }
}

private struct MacPlatformCardButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(isHovered ? 0.035 : 0)
            .shadow(color: .black.opacity(isHovered ? 0.14 : 0.08), radius: 6, y: 2)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isHovered)
            .onHover { isHovered = $0 }
    }
}
