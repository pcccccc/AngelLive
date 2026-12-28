//
//  FavoriteListViewControllerWrapper.swift
//  AngelLive
//
//  收藏列表 UICollectionView 的 SwiftUI Wrapper
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

struct FavoriteListViewControllerWrapper: UIViewControllerRepresentable {
    @Environment(AppFavoriteModel.self) private var viewModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.presentToast) private var presentToast
    let page: FavoritePageState
    let searchText: String
    let navigationState: LiveRoomNavigationState
    let namespace: Namespace.ID

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    static func dismantleUIViewController(_ uiViewController: FavoriteListViewController, coordinator: Coordinator) {
        uiViewController.cancelPendingRefresh()
    }

    func makeUIViewController(context: Context) -> FavoriteListViewController {
        let vc = FavoriteListViewController(
            viewModel: viewModel,
            page: page,
            navigationState: navigationState,
            namespace: namespace
        )
        vc.toastPresenter = { presentToast($0) }
        return vc
    }

    func updateUIViewController(_ uiViewController: FavoriteListViewController, context: Context) {
        // presentToast 的 PresentToastAction 是值类型,刷新时同步最新引用
        uiViewController.toastPresenter = { presentToast($0) }
        // 当应用在后台时跳过 UI 更新，避免 iOS 18 的 DiffableDataSource 崩溃
        guard scenePhase == .active else { return }

        if page.segment == .onDemand {
            uiViewController.updatePosters(searchText: searchText)
            return
        }

        let currentSignature = ViewStateSignature(
            isLoading: viewModel.isLoading,
            cloudReturnError: viewModel.cloudReturnError,
            cloudKitReady: viewModel.cloudKitReady,
            cloudKitStateString: viewModel.cloudKitStateString,
            syncError: viewModel.lastSyncError,
            syncStatusID: syncStatusID(viewModel.syncStatus),
            isFavoriteStatusRefreshing: viewModel.isFavoriteStatusRefreshing,
            lastFavoriteRefreshTime: viewModel.lastFavoriteRefreshTime,
            refreshingPluginIds: viewModel.refreshingPluginIds
        )
        let currentListVersion = viewModel.listVersion
        let searchChanged = searchText != context.coordinator.lastSearchText
        let streamTitles = viewModel.roomList.contains(where: \.isDirectStreamRoom)
            ? StreamBookmarkService.shared.roomTitlesByID : [:]
        let streamTitlesChanged = context.coordinator.streamTitles != streamTitles
        context.coordinator.streamTitles = streamTitles

        if searchChanged {
            uiViewController.updateSearchText(searchText)
            context.coordinator.lastSearchText = searchText
            context.coordinator.lastListVersion = currentListVersion
            context.coordinator.lastSignature = currentSignature
            return
        }

        let dataChanged = context.coordinator.lastListVersion != currentListVersion || streamTitlesChanged
        let stateChanged = context.coordinator.lastSignature != currentSignature

        if dataChanged {
            // 数据变了 → 重刷 collection
            uiViewController.reloadData()
            context.coordinator.lastListVersion = currentListVersion
            context.coordinator.lastSignature = currentSignature
        } else if stateChanged {
            // 仅状态变了（syncStatus/isLoading/error/刷新时间/局部刷新）→ 轻量更新状态视图与可见分组头，不动 collection
            uiViewController.updateStateViewsOnly()
            uiViewController.refreshVisibleSectionHeaders()
            context.coordinator.lastSignature = currentSignature
        }
    }
}

struct ViewStateSignature: Equatable {
    let isLoading: Bool
    let cloudReturnError: Bool
    let cloudKitReady: Bool
    let cloudKitStateString: String
    let syncError: SyncError?
    let syncStatusID: Int
    let isFavoriteStatusRefreshing: Bool
    let lastFavoriteRefreshTime: Date?
    let refreshingPluginIds: Set<String>
}

func syncStatusID(_ status: CloudSyncStatus) -> Int {
    switch status {
    case .syncing:
        return 0
    case .success:
        return 1
    case .error:
        return 2
    case .notLoggedIn:
        return 3
    }
}

extension FavoriteListViewControllerWrapper {
    @MainActor final class Coordinator {
        var lastSearchText: String = ""
        var lastListVersion: Int = -1
        var streamTitles: [String: String] = [:]
        var lastSignature: ViewStateSignature?
    }
}
