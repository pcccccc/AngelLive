//
//  HistoryContentListViewController.swift
//  AngelLive
//
//  历史记录列表 UICollectionView 实现
//

import UIKit
import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDependencies
import JXSegmentedView


/// Uses the same category strip and interactive paging container as the platform room list.
final class HistoryListViewController: UIViewController {
    private let historyModel: HistoryModel
    private let availableTabs: [HistoryContentKind]
    private var liveRooms: [LiveModel]
    private let navigationState: LiveRoomNavigationState
    private let namespace: Namespace.ID
    private weak var favoriteModel: AppFavoriteModel?
    private let progressStore: ShortDramaProgressStore
    private let vodStore: VodProgressStore
    private let dataSource = JXSegmentedTitleDataSource()
    private let segmentedView = MainCategorySegmentedView()
    private lazy var listContainer = JXSegmentedListContainerView(dataSource: self)
    private var pages: [Int: HistoryContentListViewController] = [:]
    private var typeAccessibilityElements: [UIAccessibilityElement] = []
    var onSelectionChanged: ((HistoryContentKind) -> Void)?
    var onOpenShortDrama: ((LiveModel) -> Void)?
    var toastPresenter: ((ToastValue) -> Void)? {
        didSet { pages.values.forEach { $0.toastPresenter = toastPresenter } }
    }

    init(historyModel: HistoryModel, availableTabs: [HistoryContentKind], selectedType: HistoryContentKind,
         navigationState: LiveRoomNavigationState,
         namespace: Namespace.ID, progressStore: ShortDramaProgressStore = .shared,
         vodStore: VodProgressStore = .shared,
         liveRooms: [LiveModel],
         favoriteModel: AppFavoriteModel? = nil) {
        self.historyModel = historyModel
        self.availableTabs = availableTabs
        self.liveRooms = liveRooms
        self.navigationState = navigationState
        self.namespace = namespace
        self.progressStore = progressStore
        self.vodStore = vodStore
        self.favoriteModel = favoriteModel
        super.init(nibName: nil, bundle: nil)
        segmentedView.defaultSelectedIndex = availableTabs.firstIndex(of: selectedType) ?? 0
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(AppConstants.Colors.primaryBackground)
        MainCategoryStyle.configure(segmentedView, dataSource: dataSource)
        dataSource.titles = availableTabs.map(\.rawValue)
        segmentedView.isHidden = availableTabs.count == 1
        // JX owns visual selection separately from UICollectionView's tap-selected cells.
        // Expose semantic controls on the strip so stale native cell selection cannot leak.
        segmentedView.collectionView.accessibilityElementsHidden = true
        typeAccessibilityElements = dataSource.titles.enumerated().map { index, title in
            let element = UIAccessibilityElement(accessibilityContainer: segmentedView)
            element.accessibilityIdentifier = "history.type.\(availableTabs[index].identifier)"
            element.accessibilityLabel = title
            element.accessibilityActivateBlock = { [weak self] in
                guard let self else { return false }
                self.segmentedView.selectItemAt(index: index)
                return true
            }
            return element
        }
        segmentedView.accessibilityElements = typeAccessibilityElements
        segmentedView.delegate = self
        segmentedView.listContainer = listContainer
        segmentedView.translatesAutoresizingMaskIntoConstraints = false
        listContainer.translatesAutoresizingMaskIntoConstraints = false
        listContainer.accessibilityIdentifier = "history.pages"
        view.addSubview(segmentedView)
        view.addSubview(listContainer)
        NSLayoutConstraint.activate([
            segmentedView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            segmentedView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            segmentedView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            segmentedView.heightAnchor.constraint(equalToConstant: MainCategoryStyle.height),
            listContainer.topAnchor.constraint(equalTo: segmentedView.isHidden ? view.safeAreaLayoutGuide.topAnchor : segmentedView.bottomAnchor),
            listContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            listContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            listContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        segmentedView.reloadData()
        listContainer.reloadData()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Use the rendered cell frames without changing their layout or selection state.
        segmentedView.layoutIfNeeded()
        segmentedView.collectionView.layoutIfNeeded()
        updateTypeAccessibility()
    }

    private func updateTypeAccessibility() {
        for (index, element) in typeAccessibilityElements.enumerated() {
            guard let cell = segmentedView.collectionView.cellForItem(at: IndexPath(item: index, section: 0)) else { continue }
            element.accessibilityFrameInContainerSpace = cell.convert(cell.bounds, to: segmentedView)
            element.accessibilityTraits = index == segmentedView.selectedIndex ? [.button, .selected] : .button
        }
    }

    func updateLiveRooms(_ rooms: [LiveModel]) {
        liveRooms = rooms
        pages[0]?.updateLiveRooms(rooms)
    }

    func cancelPendingNavigation() {
        pages.values.forEach { $0.cancelPendingNavigation() }
    }

    func reloadPosters(_ kind: HistoryContentKind) {
        if let index = availableTabs.firstIndex(of: kind) {
            pages[index]?.reloadPosters()
        }
    }
}

extension HistoryListViewController: JXSegmentedViewDelegate {
    func segmentedView(_ segmentedView: JXSegmentedView, didSelectedItemAt index: Int) {
        updateTypeAccessibility()
        cancelPendingNavigation()
        onSelectionChanged?(availableTabs[index])
    }
}

extension HistoryListViewController: JXSegmentedListContainerViewDataSource {
    func numberOfLists(in listContainerView: JXSegmentedListContainerView) -> Int { availableTabs.count }

    func listContainerView(_ listContainerView: JXSegmentedListContainerView,
                           initListAt index: Int) -> JXSegmentedListContainerViewListDelegate {
        let page = HistoryContentListViewController(
            historyModel: historyModel, navigationState: navigationState,
            namespace: namespace, favoriteModel: favoriteModel, kind: availableTabs[index],
            progressStore: progressStore, vodStore: vodStore, liveRooms: liveRooms
        )
        page.toastPresenter = toastPresenter
        page.onOpenShortDrama = { [weak self] room in self?.onOpenShortDrama?(room) }
        pages[index] = page
        return page
    }
}

final class HistoryContentListViewController: UIViewController {

    // MARK: - Properties

    private var historyModel: HistoryModel
    private let kind: HistoryContentKind
    private let progressStore: ShortDramaProgressStore
    private let vodStore: VodProgressStore
    private var liveCheckTask: Task<Void, Never>?
    private var liveCheckToken = UUID()
    var onOpenShortDrama: ((LiveModel) -> Void)?

    private var liveRooms: [LiveModel]

    private var historyEntries: [PosterHistoryItem] = []
    private var itemCount: Int { kind == .live ? liveRooms.count : historyEntries.count }
    private let navigationState: LiveRoomNavigationState
    private let namespace: Namespace.ID
    private weak var favoriteModel: AppFavoriteModel?
    private lazy var gridLayout = LiveRoomGridLayout(collectionView: collectionView, usesPosters: kind != .live)

    /// 由 SwiftUI wrapper 注入,用来弹 swiftui-toasts 的 toast。
    var toastPresenter: ((ToastValue) -> Void)?

    private lazy var collectionView: UICollectionView = {
        let layout = LiveRoomGridLayout.listLayout(usesPosters: kind != .live)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        cv.contentInsetAdjustmentBehavior = .automatic
        AppNavigationStyle.configure(cv)
        cv.backgroundColor = .clear
        cv.delegate = self
        cv.dataSource = self
        cv.register(LiveRoomCollectionViewCell.self, forCellWithReuseIdentifier: LiveRoomCollectionViewCell.reuseIdentifier)
        cv.translatesAutoresizingMaskIntoConstraints = false
        // 见 RoomListViewController:同样的 SwiftUI Button 卡 tap 修复(iOS 专属,macOS 不需要)
        cv.delaysContentTouches = false
        cv.panGestureRecognizer.delaysTouchesBegan = false
        cv.alwaysBounceVertical = true
        cv.accessibilityIdentifier = "history.list.\(kind.identifier)"
        return cv
    }()

    private var emptyHostingController: UIHostingController<AnyView>?

    // MARK: - Initialization

    init(historyModel: HistoryModel, navigationState: LiveRoomNavigationState, namespace: Namespace.ID, favoriteModel: AppFavoriteModel? = nil, kind: HistoryContentKind,
         progressStore: ShortDramaProgressStore, vodStore: VodProgressStore, liveRooms: [LiveModel]) {
        self.historyModel = historyModel
        self.liveRooms = liveRooms
        self.kind = kind
        self.progressStore = progressStore
        self.vodStore = vodStore
        self.navigationState = navigationState
        self.namespace = namespace
        self.favoriteModel = favoriteModel
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        gridLayout.observeChanges(in: view)
        reloadPosters()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        view.setNeedsLayout()
        navigationController?.navigationBar.prefersLargeTitles = true
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        cancelPendingNavigation()
    }

    func cancelPendingNavigation() {
        liveCheckToken = UUID()
        liveCheckTask?.cancel()
        liveCheckTask = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        gridLayout.updateIfNeeded()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)

        coordinator.animate(alongsideTransition: { [weak self] _ in
            self?.collectionView.collectionViewLayout.invalidateLayout()
        }, completion: { [weak self] _ in
            self?.view.setNeedsLayout()
        })
    }

    // MARK: - Setup

    private func setupUI() {
        view.backgroundColor = UIColor(AppConstants.Colors.primaryBackground)
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    // MARK: - Data

    func updateLiveRooms(_ rooms: [LiveModel]) {
        // A context-menu deletion can already have updated this page locally.
        guard !liveRooms.matchesRoomListContent(rooms) else { return }
        liveRooms = rooms
        updateViewState()
    }

    func reloadPosters() {
        guard isViewLoaded else { return }
        switch kind {
        case .live: break
        case .shortDrama: historyEntries = progressStore.historyEntries.map(PosterHistoryItem.drama)
        case .vod: historyEntries = vodStore.historyEntries.map(PosterHistoryItem.vod)
        }
        updateViewState()
    }

    private func updateViewState() {
        hideAllStateViews()

        if itemCount == 0 {
            showEmptyView()
        } else {
            collectionView.isHidden = false
            collectionView.reloadData()
        }
    }

    // MARK: - State Views

    private func hideAllStateViews() {
        emptyHostingController?.view.removeFromSuperview()
        emptyHostingController?.removeFromParent()
        emptyHostingController = nil

        collectionView.isHidden = true
    }

    private func showEmptyView() {
        let emptyView = AnyView(
            AppEmptyStateView(
                icon: .history, tone: .neutral, surface: .page,
                title: "暂无观看记录",
                message: kind.emptyMessage
            )
        )

        let hostingController = UIHostingController(rootView: AnyView(emptyView.arcLoadingStyle().appWindowContext()))
        hostingController.view.backgroundColor = UIColor(AppConstants.Colors.primaryBackground)
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false
        hostingController.view.accessibilityIdentifier = "history.empty.\(kind.identifier)"

        addChild(hostingController)
        view.addSubview(hostingController.view)

        NSLayoutConstraint.activate([
            hostingController.view.topAnchor.constraint(equalTo: view.topAnchor),
            hostingController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hostingController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hostingController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        hostingController.didMove(toParent: self)
        emptyHostingController = hostingController
    }

    /// 收藏/取消收藏失败时通过 SwiftUI wrapper 注入的 toast 通道反馈,避免静默失败。
    @MainActor
    fileprivate func presentFavoriteFailureToast(title: String, error: Error) {
        let menu = RoomOriginalLinkMenu(displayScale: traitCollection.displayScale)
        let detail = FavoriteService.formatErrorCode(error: error)
        toastPresenter?(menu.toast(.circleAlert, message: "\(title):\(detail)"))
        Logger.warning("\(title): \(error)", category: .general)
    }
}

// MARK: - UICollectionViewDataSource

extension HistoryContentListViewController: UICollectionViewDataSource {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return itemCount
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: LiveRoomCollectionViewCell.reuseIdentifier, for: indexPath) as? LiveRoomCollectionViewCell else {
            return UICollectionViewCell()
        }

        guard indexPath.item < itemCount, let favoriteModel else { return cell }
        let grid = gridLayout.metrics
        if let metrics = grid.poster {
            let entry = historyEntries[indexPath.item]
            cell.accessibilityIdentifier = "history.item.\(entry.identifier)"
            cell.configurePoster(entry.displayRoom, metrics: metrics, namespace: namespace,
                                 showsSource: true, progress: entry.progress)
        } else {
            let room = liveRooms[indexPath.item]
            let cardWidth = grid.itemWidth
            cell.accessibilityIdentifier = "history.item.live.\(room.liveType.rawValue).\(room.roomId)"
            cell.configure(with: room, favoriteModel: favoriteModel, navigationState: navigationState,
                           namespace: namespace, liveCheckMode: .remote, onDelete: { [weak self] in
                self?.historyModel.removeHistories(ids: [room.id])
                self?.liveRooms.removeAll { $0.id == room.id }
                self?.updateViewState()
            }, showsCoverBadge: true, cardWidth: cardWidth)
        }
        cell.attachHostingController(to: self)

        return cell
    }
}

// MARK: - UICollectionViewDelegate

extension HistoryContentListViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell,
                        forItemAt indexPath: IndexPath) {
        (cell as? LiveRoomCollectionViewCell)?.updatePreview(in: collectionView)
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
        if kind != .live {
            guard indexPath.item < historyEntries.count else { return }
            let entry = historyEntries[indexPath.item]
            guard let room = entry.playbackRoom else {
                let alert = UIAlertController(title: "暂时无法播放", message: "此作品的来源尚未安装或不可用。安装对应插件后可继续观看，观看进度仍会保留。", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "好的", style: .default))
                present(alert, animated: true)
                return
            }
            if kind == .shortDrama { onOpenShortDrama?(room) }
            else { navigationState.navigate(to: room) }
            return
        }
        let watchList = liveRooms
        guard indexPath.item < watchList.count else { return }
        let room = watchList[indexPath.item]
        // mode = .remote:异步请求 API 查询直播状态
        cancelPendingNavigation()
        if room.isDirectStreamRoom || VodRouting.declaresVod(room)
            || ShortDramaRouting.isShortDrama(room) || PlatformHostBehavior.isPlayableRoom(room) {
            navigationState.navigate(to: room)
            return
        }
        let token = liveCheckToken
        liveCheckTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let state = try await ApiManager.getCurrentRoomLiveState(
                    roomId: room.roomId,
                    userId: room.userId,
                    liveType: room.liveType
                )
                guard !Task.isCancelled, self.liveCheckToken == token,
                      self.viewIfLoaded?.window != nil else { return }
                if state == .live {
                    self.navigationState.navigate(to: room)
                } else {
                    let alert = UIAlertController(title: "主播已下播", message: nil, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "好的", style: .default))
                    self.present(alert, animated: true)
                }
            } catch {
                guard !Task.isCancelled, self.liveCheckToken == token,
                      self.viewIfLoaded?.window != nil else { return }
                // 查询失败仍放行,让播放页自行处理
                self.navigationState.navigate(to: room)
            }
            collectionView.deselectItem(at: indexPath, animated: true)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        let menu = RoomOriginalLinkMenu(displayScale: collectionView.traitCollection.displayScale)
        if kind != .live {
            guard indexPath.item < historyEntries.count else { return nil }
            let entry = historyEntries[indexPath.item]
            return menu.configuration(for: entry.playbackRoom, toastPresenter: toastPresenter) { [weak self] in
                [UIAction(title: "删除记录", image: menu.actionImage(.trash), attributes: .destructive) { _ in
                    guard let self else { return }
                    do {
                        try entry.remove(drama: self.progressStore, vod: self.vodStore)
                    } catch {
                        self.toastPresenter?(menu.toast(.circleAlert, message: "删除记录失败，请重试"))
                    }
                }]
            }
        }
        let watchList = liveRooms
        guard indexPath.item < watchList.count else { return nil }
        let room = watchList[indexPath.item]
        let favoriteModel = self.favoriteModel
        let historyModel = self.historyModel

        return menu.configuration(for: room, toastPresenter: toastPresenter) { [weak self] in
            var actions: [UIAction] = []

            if let favoriteModel {
                if favoriteModel.isFavorited(room: room) {
                    actions.append(UIAction(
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
                                self?.presentFavoriteFailureToast(title: "取消收藏失败", error: error)
                            }
                        }
                    })
                } else {
                    actions.append(UIAction(
                        title: "收藏",
                        image: menu.actionImage(.heart, variant: .fill)
                    ) { [weak self] _ in
                        let toastPresenter = self?.toastPresenter
                        Task { @MainActor in
                            do {
                                try await favoriteModel.addFavorite(room: room)
                                toastPresenter?(menu.toast(.heart, variant: .fill, message: "收藏成功"))
                            } catch {
                                self?.presentFavoriteFailureToast(title: "收藏失败", error: error)
                            }
                        }
                    })
                }
            }

            actions.append(UIAction(
                title: "删除记录",
                image: menu.actionImage(.trash),
                attributes: .destructive
            ) { _ in
                Task { @MainActor in
                    historyModel.removeHistories(ids: [room.id])
                    self?.liveRooms.removeAll { $0.id == room.id }
                    self?.updateViewState()
                }
            })

            return menu.addingDirectStreamActions(to: actions, for: room, presenter: self, toast: self?.toastPresenter)
        }
    }

}

extension HistoryContentListViewController: JXSegmentedListContainerViewListDelegate {
    func listView() -> UIView { view }
    func listWillAppear() { view.setNeedsLayout() }
    func listWillDisappear() { cancelPendingNavigation() }
}
