import UIKit
import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDependencies
import JXSegmentedView

extension RoomListViewController {
    func makeRoomCollectionView(layout: UICollectionViewLayout, refresh: UIRefreshControl?) -> UICollectionView {
        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        cv.contentInsetAdjustmentBehavior = .automatic
        AppNavigationStyle.configure(cv)
        cv.backgroundColor = usesStaticRooms ? .clear : UIColor(AppConstants.Colors.primaryBackground)
        cv.delegate = self
        cv.dataSource = self
        cv.register(LiveRoomCollectionViewCell.self, forCellWithReuseIdentifier: LiveRoomCollectionViewCell.reuseIdentifier)
        cv.register(
            RoomListLoadMoreFooter.self,
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter,
            withReuseIdentifier: RoomListLoadMoreFooter.reuseIdentifier
        )
        cv.refreshControl = refresh
        cv.translatesAutoresizingMaskIntoConstraints = false
        // iOS UIScrollView 默认 delaysContentTouches=true 会让 SwiftUI Button 的 gesture 卡 150ms,
        // 在 UIHostingController-in-cell 这种场景下会导致 tap 经常被吞。macOS Catalyst 不存在这个机制,所以那边都正常。
        cv.delaysContentTouches = false
        cv.panGestureRecognizer.delaysTouchesBegan = false
        // 关键修复:内容不足时强制可垂直滚,锁定 gesture 优先级。
        // 否则当 contentSize.height <= bounds.height,JX 外层横向 pan 会把内层 tap 吞掉(场次少时点不动的根因)。
        cv.alwaysBounceVertical = true
        return cv
    }

    private func loadMore() {
        guard !usesStaticRooms, !isLoadingMore, let viewModel = viewModel else { return }
        guard viewModel.canLoadMoreRooms(mainCategoryIndex: mainCategoryIndex, subCategoryIndex: subCategoryIndex) else { return }

        isLoadingMore = true

        Task { @MainActor in
            await viewModel.loadMoreRooms(
                mainCategoryIndex: mainCategoryIndex,
                subCategoryIndex: subCategoryIndex
            )

            updateRooms()
            isLoadingMore = false
        }
    }

    private func loadMoreStaticRooms() {
        guard usesStaticRooms,
              !isLoadingMoreStaticRooms,
              canLoadMoreStaticRooms?() == true,
              let onLoadMoreStaticRooms else { return }

        isLoadingMoreStaticRooms = true

        Task { @MainActor in
            let updatedRooms = await onLoadMoreStaticRooms()
            updateStaticRooms(updatedRooms)
            isLoadingMoreStaticRooms = false
        }
    }
}

// MARK: - UICollectionViewDataSource

extension RoomListViewController: UICollectionViewDataSource {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        let currentRooms = rooms
        return currentRooms.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: LiveRoomCollectionViewCell.reuseIdentifier, for: indexPath) as? LiveRoomCollectionViewCell else {
            return UICollectionViewCell()
        }

        // 使用局部快照避免数据竞争导致的崩溃
        let currentRooms = rooms
        guard indexPath.item < currentRooms.count else {
            return cell
        }
        let room = currentRooms[indexPath.item]
        guard let favoriteModel else { return cell }
        let metrics = gridLayout.metrics
        let cardWidth = metrics.itemWidth
        if let poster = metrics.poster {
            cell.configurePoster(room, metrics: poster, namespace: namespace)
        } else if let navigationState, let namespace {
            cell.configure(with: room, favoriteModel: favoriteModel, navigationState: navigationState,
                           namespace: namespace, liveCheckMode: .none, cardWidth: cardWidth)
        } else {
            cell.configureForSelection(with: room, favoriteModel: favoriteModel, liveCheckMode: .none, cardWidth: cardWidth)
        }
        cell.attachHostingController(to: self)

        return cell
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        let footer = collectionView.dequeueReusableSupplementaryView(
            ofKind: kind,
            withReuseIdentifier: RoomListLoadMoreFooter.reuseIdentifier,
            for: indexPath
        )
        (footer as? RoomListLoadMoreFooter)?.configure()
        return footer
    }
}

// MARK: - UICollectionViewDelegate

extension RoomListViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? LiveRoomCollectionViewCell)?.updatePreview(in: collectionView)
        // 加载更多逻辑
        let count = rooms.count
        if count > 0, indexPath.item == count - 1 {
            if usesStaticRooms {
                loadMoreStaticRooms()
            } else {
                loadMore()
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell,
                        forItemAt indexPath: IndexPath) {
        (cell as? LiveRoomCollectionViewCell)?.updatePreview(in: nil)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { scrollView.updatePlaylistPreviews(moving: true) }
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if !scrollView.isDragging && !scrollView.isDecelerating { scrollView.updatePlaylistPreviews() }
    }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { scrollView.updatePlaylistPreviews() }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { scrollView.updatePlaylistPreviews() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { scrollView.updatePlaylistPreviews() }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        defer { collectionView.deselectItem(at: indexPath, animated: true) }
        let currentRooms = rooms
        guard indexPath.item < currentRooms.count else { return }
        let room = currentRooms[indexPath.item]
        if let onSelectRoom {
            onSelectRoom(room)
            return
        }
        // mode = .none(房间列表):直接进入,不判断在播状态
        let category = viewModel?.switcherCategory(
            mainCategoryIndex: mainCategoryIndex, subCategoryIndex: subCategoryIndex, rooms: currentRooms
        ) ?? RoomSwitcherCategory(rooms: currentRooms)
        navigationState?.navigate(to: room, category: category)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        let menu = RoomOriginalLinkMenu(displayScale: collectionView.traitCollection.displayScale)
        let currentRooms = rooms
        guard indexPath.item < currentRooms.count else { return nil }
        let room = currentRooms[indexPath.item]

        return menu.configuration(for: room, toastPresenter: toastPresenter) { [weak self] in
            guard let favoriteModel = self?.favoriteModel else { return [] }
            let action: UIAction
            if favoriteModel.isFavorited(room: room) {
                action = UIAction(
                    title: "取消收藏",
                    image: menu.actionImage(.heart),
                    attributes: .destructive
                ) { [weak self] _ in
                    let toastPresenter = self?.toastPresenter
                    Task { @MainActor in
                        do {
                            try await favoriteModel.removeFavoriteRoom(room: room)
                            toastPresenter?(menu.toast(.heart, message: "已取消收藏"))
                        } catch {
                            let detail = FavoriteService.formatErrorCode(error: error)
                            toastPresenter?(menu.toast(.circleAlert, message: "取消收藏失败:\(detail)"))
                            Logger.warning("取消收藏失败: \(error)", category: .favorite)
                        }
                    }
                }
            } else {
                action = UIAction(
                    title: "收藏",
                    image: menu.actionImage(.heart, variant: .fill)
                ) { [weak self] _ in
                    let toastPresenter = self?.toastPresenter
                    Task { @MainActor in
                        do {
                            try await favoriteModel.addFavorite(room: room)
                            toastPresenter?(menu.toast(.heart, variant: .fill, message: "收藏成功"))
                        } catch {
                            let detail = FavoriteService.formatErrorCode(error: error)
                            toastPresenter?(menu.toast(.circleAlert, message: "收藏失败:\(detail)"))
                            Logger.warning("收藏失败: \(error)", category: .favorite)
                        }
                    }
                }
            }
            return menu.addingDirectStreamActions(to: [action], for: room, presenter: self, toast: self?.toastPresenter)
        }
    }

}

// MARK: - 房间、历史与收藏共用的网格布局

@MainActor
final class LiveRoomGridLayout {
    static func listLayout(usesPosters: Bool, isPlaylist: Bool = false,
                           showsFooter: @escaping () -> Bool = { false }) -> UICollectionViewLayout {
        LiveRoomGridMetrics.listLayout(metrics: { width, traits in
            LiveRoomGridMetrics(containerWidth: width, traitCollection: traits, usesPosters: usesPosters, isPlaylist: isPlaylist)
        }, showsFooter: showsFooter)
    }

    private let collectionView: UICollectionView
    private weak var containerView: UIView?
    private var appliedMetrics: LiveRoomGridMetrics?
    private var appliedCategory: UIContentSizeCategory?

    var usesPosters: Bool
    private let isPlaylist: Bool
    private let reloadsDataOnChange: Bool

    init(collectionView: UICollectionView, usesPosters: Bool = false, isPlaylist: Bool = false,
         reloadsDataOnChange: Bool = true) {
        self.reloadsDataOnChange = reloadsDataOnChange
        self.collectionView = collectionView
        self.usesPosters = usesPosters
        self.isPlaylist = isPlaylist
    }

    var metrics: LiveRoomGridMetrics {
        let width = LiveRoomGridMetrics.containerWidth(of: collectionView)
        return LiveRoomGridMetrics(containerWidth: width, traitCollection: collectionView.traitCollection,
                                   usesPosters: usesPosters, isPlaylist: isPlaylist)
    }

    func observeChanges(in view: UIView) {
        containerView = view
        let center = NotificationCenter.default
        for name in [Notification.Name.platformAppearanceDidChange, UIContentSizeCategory.didChangeNotification] {
            center.addObserver(self, selector: #selector(requestLayout(_:)), name: name, object: nil)
        }
        collectionView.registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self,
                                                UITraitPreferredContentSizeCategory.self, UITraitDisplayScale.self]) {
            [weak view] (_: UICollectionView, _: UITraitCollection) in
            view?.setNeedsLayout()
        }
        // 首次从磁盘读入密度只更新镜像，可能没有外观变更通知。
        let store = PlatformAppearanceStore.shared
        if !store.isReady {
            Task { @MainActor [weak view] in
                await store.ready()
                view?.setNeedsLayout()
            }
        }
        updateIfNeeded()
    }

    @objc private func requestLayout(_ notification: Notification) {
        // 等下一次布局再读取新 traits，避免用通知到达时尚未更新的字号重排。
        containerView?.setNeedsLayout()
    }

    @discardableResult
    func updateIfNeeded() -> Bool {
        let current = metrics
        let category = collectionView.traitCollection.preferredContentSizeCategory
        guard current != appliedMetrics || category != appliedCategory else { return false }
        appliedMetrics = current
        appliedCategory = category
        guard current.itemWidth > 0 else { return false }
        collectionView.collectionViewLayout.invalidateLayout()
        if reloadsDataOnChange { collectionView.reloadData() }
        return true
    }
}

extension LiveRoomGridMetrics {
    init(containerWidth: CGFloat, traitCollection: UITraitCollection, usesPosters: Bool, isPlaylist: Bool = false) {
        let idiom: PlatformDeviceIdiom = traitCollection.horizontalSizeClass == .regular ? .pad : .phone
        self.init(
            containerWidth: containerWidth, traitCollection: traitCollection,
            density: PlatformAppearanceStore.shared.liveRoomDensity(for: idiom),
            isPad: AppConstants.Device.isIPad, usesPosters: usesPosters, isPlaylist: isPlaylist
        )
    }

    func skeletonGrid(compatibleWith traits: UITraitCollection) -> RoomListSkeletonGrid {
        RoomListSkeletonGrid(
            posterCompact: poster?.compact,
            cardSize: itemSize(compatibleWith: traits),
            columns: columns,
            horizontalSpacing: gridItemSpacing,
            verticalSpacing: lineSpacing,
            horizontalPadding: horizontalPadding
        )
    }
}

extension RoomListViewController: JXSegmentedListContainerViewListDelegate {
    func listView() -> UIView {
        return view
    }

    /// 关键修复:JX 在 scrollView 模式下让 listVC.view 进入 page 后,不会主动触发 cv 的 layout closeloop。
    /// 表现:cells 已经 dequeue 进 subviews 且 frame 正确,但 cv.visibleCells = 0,
    /// 导致 didSelectItemAt 永远不派发(场次少时点不动的真凶)。
    /// 在 listDidAppear / listWillAppear 用当前 bounds 重算布局并注册 visibleCells。
    func listWillAppear() {
        if !usesStaticRooms {
            haloDecoration.isActiveOnScreen = true
        }
        refreshLayoutForCurrentBounds()
    }

    func listDidAppear() {
        updatePreviewVisibility(true)
        if !usesStaticRooms {
            haloDecoration.isActiveOnScreen = true
        }
        refreshLayoutForCurrentBounds()
        guard !usesStaticRooms, let viewModel else { return }
        Task { @MainActor in
            await viewModel.activateCategory(
                mainCategoryIndex: mainCategoryIndex,
                subCategoryIndex: subCategoryIndex
            )
        }
    }

    func listDidDisappear() {
        updatePreviewVisibility(false)
        if !usesStaticRooms {
            haloDecoration.isActiveOnScreen = false
        }
    }
}

final class RoomListLoadMoreFooter: UICollectionReusableView {
    static let reuseIdentifier = "RoomListLoadMoreFooter"
    private var host: UIHostingController<AnyView>?

    func configure() {
        guard host == nil else { return }
        let root = AnyView(
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, minHeight: 44)
                .arcLoadingStyle()
        )
        let host = UIHostingController(rootView: root)
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: topAnchor),
            host.view.bottomAnchor.constraint(equalTo: bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        self.host = host
    }
}
