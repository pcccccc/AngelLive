//
//  HistoryListView.swift
//  AngelLive
//
//  历史记录列表 - 使用 UICollectionView 实现
//

import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDependencies

nonisolated private struct HistoryRefreshRequest: Equatable {
    let rooms: [LiveModel]
    let catalogRevision: UInt

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.catalogRevision == rhs.catalogRevision && lhs.rooms.matchesRoomListContent(rhs.rooms)
    }
}

struct HistoryListView: View {
    @Environment(HistoryModel.self) private var historyModel
    @Environment(AppFavoriteModel.self) private var favoriteModel
    @Environment(\.displayScale) private var displayScale
    private let catalogRevision: UInt
    private let migratesStandaloneHistory: Bool
    @State private var hasPreparedHistory = false
    @State private var showClearAlert = false
    @State private var selectedType: HistoryContentKind = .live
    private let vodStore: VodProgressStore
    @State private var progressStore: ShortDramaProgressStore
    @State private var historyError: String?
    @State private var liveRooms: [LiveModel] = []
    @State private var classification: (request: HistoryRefreshRequest, snapshot: ShortDramaHistoryClassification)?

    init(
        progressStore: ShortDramaProgressStore = .shared,
        vodStore: VodProgressStore = .shared,
        catalogRevision: UInt = 0,
        migratesStandaloneHistory: Bool = true
    ) {
        self.vodStore = vodStore
        _progressStore = State(initialValue: progressStore)
        self.catalogRevision = catalogRevision
        self.migratesStandaloneHistory = migratesStandaloneHistory
    }

    private func refreshHistory(_ request: HistoryRefreshRequest) async {
        let snapshot = await progressStore.historyClassificationAsync(for: request.rooms)
        guard !Task.isCancelled, request.rooms.matchesRoomListContent(historyModel.watchList) else { return }
        await progressStore.loadHistoryAsync(legacyRooms: request.rooms, classification: snapshot)
        guard !Task.isCancelled, request.rooms.matchesRoomListContent(historyModel.watchList) else { return }
        classification = (request, snapshot)
        refreshLiveRooms(for: request)
        if let warning = progressStore.historyWarning { historyError = warning }
    }

    private func refreshLiveRooms(for request: HistoryRefreshRequest) {
        guard let classification, classification.request == request else { return }
        let rooms = progressStore.liveHistory(from: request.rooms, classification: classification.snapshot)
        if !liveRooms.matchesRoomListContent(rooms) { liveRooms = rooms }
    }

    private var hasCurrentHistory: Bool {
        switch selectedType {
        case .live: !liveRooms.isEmpty
        case .shortDrama: !progressStore.historyEntries.isEmpty
        case .vod: !vodStore.historyEntries.isEmpty
        }
    }

    private func clearCurrentHistory() {
        do {
            switch selectedType {
            case .live: historyModel.removeHistories(ids: Set(liveRooms.map(\.id)))
            case .shortDrama: try progressStore.clearHistory()
            case .vod: try vodStore.clearHistory()
            }
        } catch {
            historyError = "清空\(selectedType.rawValue)历史失败，请重试。"
        }
    }

    /// 共享导航状态 - 在 PiP 背景/前台切换时保持稳定
    @State private var navigationState = LiveRoomNavigationState()
    /// 共享命名空间 - 用于 zoom 过渡动画
    @Namespace private var roomTransitionNamespace

    var body: some View {
        if hasPreparedHistory || !migratesStandaloneHistory {
            playerPresentation
        } else {
            ProgressView()
                .navigationTitle("历史记录")
                .navigationBarTitleDisplayMode(.inline)
                .task {
                    // Migration can change watchList. Finish it before starting the list-keyed task.
                    await historyModel.migrateStandaloneHistoryIfNeeded()
                    guard !Task.isCancelled else { return }
                    hasPreparedHistory = true
                }
        }
    }

    private var historyErrorPresented: Binding<Bool> {
        Binding(get: { historyError != nil }, set: { if !$0 { historyError = nil } })
    }

    @ViewBuilder
    private func playerDestination(_ route: RoomPlayerRoute) -> some View {
        DetailPlayerView(route, entryRoomSource: .history)
            .roomEntryTransition(route.animation)
            .tabBarHidden()
    }

    @ViewBuilder
    private var playerPresentation: some View {
        let request = HistoryRefreshRequest(rooms: historyModel.watchList, catalogRevision: catalogRevision)
        let capabilities = favoriteModel.installedOnDemandCapabilities
        let baseView = HistoryListViewControllerWrapper(
            capabilities: capabilities,
            navigationState: navigationState,
            namespace: roomTransitionNamespace,
            progressStore: progressStore,
            vodStore: vodStore,
            liveRooms: migratesStandaloneHistory ? liveRooms.refreshingDirectStreamTitles() : liveRooms,
            historyEntries: progressStore.historyEntries,
            vodEntries: vodStore.historyEntries,
            catalogRevision: catalogRevision,
            selectedType: $selectedType,
            onOpenShortDrama: { room in
                #if canImport(KSPlayer)
                navigationState.navigate(to: room, opensShortDramaHistory: true)
                #else
                historyError = "当前播放器不支持短剧播放。"
                #endif
            }
        )
        // JX caches children by index. Rebuild only when the tab identities change.
        .id(capabilities)
        .ignoresSafeArea(.container, edges: .bottom)
        .onChange(of: capabilities, initial: true) { _, next in
            showClearAlert = false
            selectedType = next.historySelection(selectedType)
        }
        .navigationTitle("历史记录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                LiveRoomDensityToolbarMenu()
                if hasCurrentHistory {
                    Button {
                        showClearAlert = true
                    } label: {
                        Label {
                            Text("清空")
                        } icon: {
                            KubaiMenuTemplateImages.shared.image(.trash, displayScale: displayScale)
                        }
                    }
                    .accessibilityLabel("清空")
                    .accessibilityIdentifier("history.clear")
                }
            }
        }
        .alert("清空\(selectedType.rawValue)历史", isPresented: $showClearAlert) {
            Button("取消", role: .cancel) { }
                .accessibilityIdentifier("history.clear.cancel")
            Button("清空", role: .destructive) {
                clearCurrentHistory()
            }
            .accessibilityIdentifier("history.clear.confirm")
        } message: {
            Text(selectedType.clearMessage)
        }

        .task(id: selectedType) {
            if selectedType == .vod { await vodStore.loadHistoryAsync() }
        }
        .onChange(of: vodStore.historyWarning) { _, warning in
            if let warning { historyError = warning }
        }
        .task(id: request) {
            await refreshHistory(request)
        }
        .onChange(of: progressStore.historyRevision) { _, _ in refreshLiveRooms(for: request) }
        .onChange(of: progressStore.historyWarning) { _, warning in
            if let warning { historyError = warning }
        }
        .alert("历史记录", isPresented: historyErrorPresented) {
            Button("好的") { historyError = nil }
        } message: {
            Text(historyError ?? "")
        }

        baseView
            .roomPlayerPushDestination(navigationState) { route in
                playerDestination(route)
            }
            .roomPlayerZoomCover(navigationState, namespace: roomTransitionNamespace) { route in
                playerDestination(route)
            }
    }
}

// MARK: - UIKit Wrapper

struct HistoryListViewControllerWrapper: UIViewControllerRepresentable {
    @Environment(HistoryModel.self) private var historyModel
    @Environment(AppFavoriteModel.self) private var favoriteModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.presentToast) private var presentToast
    let capabilities: OnDemandCapabilities
    let navigationState: LiveRoomNavigationState
    let namespace: Namespace.ID
    let progressStore: ShortDramaProgressStore
    let vodStore: VodProgressStore
    let liveRooms: [LiveModel]
    let historyEntries: [ShortDramaHistoryEntry]
    let vodEntries: [VodHistoryEntry]
    let catalogRevision: UInt
    @Binding var selectedType: HistoryContentKind
    let onOpenShortDrama: (LiveModel) -> Void

    @MainActor final class Coordinator {
        var liveRooms: [LiveModel]
        var entries: [ShortDramaHistoryEntry]
        var vodEntries: [VodHistoryEntry]
        var historyRevision: UInt
        var catalogRevision: UInt

        init(_ wrapper: HistoryListViewControllerWrapper) {
            liveRooms = wrapper.liveRooms
            entries = wrapper.historyEntries
            vodEntries = wrapper.vodEntries
            historyRevision = wrapper.progressStore.historyRevision
            catalogRevision = wrapper.catalogRevision
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> HistoryListViewController {
        let vc = HistoryListViewController(
            historyModel: historyModel,
            availableTabs: capabilities.historyTabs,
            selectedType: capabilities.historySelection(selectedType),
            navigationState: navigationState,
            namespace: namespace,
            progressStore: progressStore,
            vodStore: vodStore,
            liveRooms: liveRooms,
            favoriteModel: favoriteModel
        )
        vc.toastPresenter = { presentToast($0) }
        vc.onSelectionChanged = selectType
        vc.onOpenShortDrama = onOpenShortDrama
        return vc
    }

    private func selectType(_ kind: HistoryContentKind) {
        guard favoriteModel.installedOnDemandCapabilities == capabilities else { return }
        selectedType = kind
    }

    static func dismantleUIViewController(_ controller: HistoryListViewController, coordinator: Coordinator) {
        controller.cancelPendingNavigation()
        controller.onSelectionChanged = nil
        controller.onOpenShortDrama = nil
    }

    func updateUIViewController(_ uiViewController: HistoryListViewController, context: Context) {
        uiViewController.toastPresenter = { presentToast($0) }
        uiViewController.onSelectionChanged = selectType
        uiViewController.onOpenShortDrama = onOpenShortDrama
        // 避免后台状态触发 UICollectionView 更新导致 iOS 18 崩溃
        guard scenePhase == .active else { return }
        let applied = context.coordinator
        if !applied.liveRooms.matchesRoomListContent(liveRooms) {
            applied.liveRooms = liveRooms
            uiViewController.updateLiveRooms(liveRooms)
        }
        // The store patches ordinary progress samples without incrementing
        // its structural revision. The catalog controls the current room mapping.
        let revision = progressStore.historyRevision
        let sameEntries = applied.entries.elementsEqual(historyEntries) { old, new in
            old.key == new.key && old.title == new.title && old.coverURL == new.coverURL
                && old.episodeNumber == new.episodeNumber && old.episodeTitle == new.episodeTitle
                && old.completed == new.completed && floor(old.position) == floor(new.position)
        }
        if applied.vodEntries != vodEntries || applied.catalogRevision != catalogRevision {
            applied.vodEntries = vodEntries
            uiViewController.reloadPosters(.vod)
        }
        if applied.historyRevision != revision || applied.catalogRevision != catalogRevision || !sameEntries {
            applied.entries = historyEntries
            applied.historyRevision = revision
            applied.catalogRevision = catalogRevision
            uiViewController.reloadPosters(.shortDrama)
        }
    }
}
