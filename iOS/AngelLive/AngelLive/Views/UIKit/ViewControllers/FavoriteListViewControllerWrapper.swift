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

        // 目录和分段一起观察，避免从作品返回直播时沿用旧版本戳。
        let categoryTitle = page.categoryTitle(in: viewModel)
        let segment = page.segment
        let coordinator = context.coordinator
        let headerChanged = coordinator.categoryTitle != categoryTitle || coordinator.segment != segment
        coordinator.categoryTitle = categoryTitle
        coordinator.segment = segment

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
        let streamTitles = segment == .live && viewModel.roomList.contains(where: \.isDirectStreamRoom)
            ? StreamBookmarkService.shared.roomTitlesByID : [:]
        let version = viewModel.listVersion
        let stateChanged = currentSignature != coordinator.lastSignature
        let posterOptions = segment == .onDemand ? PosterOptions(
            filter: page.filter, order: page.sortOrder, progress: page.progressByRoomID
        ) : nil
        let dataChanged = headerChanged || posterOptions != coordinator.posterOptions || version != coordinator.lastListVersion
            || coordinator.lastSearchText != searchText || coordinator.streamTitles != streamTitles
        coordinator.lastSearchText = searchText
        coordinator.lastSignature = currentSignature
        coordinator.lastListVersion = version
        coordinator.streamTitles = streamTitles

        coordinator.posterOptions = posterOptions
        if dataChanged {
            uiViewController.updateContent(searchText: searchText)
        } else if stateChanged {
            uiViewController.updateStateViewsOnly()
            uiViewController.refreshVisibleSectionHeaders()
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
    struct PosterOptions: Equatable {
        let filter: OnDemandFavoriteFilter
        let order: OnDemandFavoriteSortOrder
        let progress: [String: OnDemandFavoriteProgressSummary]
    }

    @MainActor final class Coordinator {
        var posterOptions: PosterOptions?
        var categoryTitle: String?
        var segment: FavoriteContentSegment?
        var lastSearchText: String = ""
        var lastListVersion: Int = -1
        var streamTitles: [String: String] = [:]
        var lastSignature: ViewStateSignature?
    }
}
