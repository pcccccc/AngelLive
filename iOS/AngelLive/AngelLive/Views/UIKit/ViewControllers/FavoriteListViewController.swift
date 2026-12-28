//
//  FavoriteListViewController.swift
//  AngelLive
//
//  收藏列表 UICollectionView 实现 - 直播网格与其他分组横向滚动
//

import UIKit
import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDependencies

private enum FavoriteSectionLayout {
    static let headerHeight = FavoritePosterHeaderMetrics.liveHeaderHeight
    // 标题与卡片之间的留白已计入分组头。
    static let topInset: CGFloat = 0
    static let bottomInset: CGFloat = 24
}

private extension LiveRoomGridMetrics {
    func favoriteItemWidth(compatibleWith traits: UITraitCollection, horizontalRail: Bool) -> CGFloat {
        if horizontalRail { return horizontalRailItemWidth }
        // 固定数量的子项必须完整放入一行，沿用收藏网格向下取整到物理像素的规则。
        let scale = traits.displayScale
        return scale > 0 ? (itemWidth * scale).rounded(.down) / scale : itemWidth
    }
}

class FavoriteListViewController: UIViewController {

    // MARK: - Properties

    private let viewModel: AppFavoriteModel
    private let page: FavoritePageState
    private let usesPosters: Bool
    private var posterProgress: [String: OnDemandFavoriteProgressSummary] = [:]
    private var filteredSections: [FavoriteLiveSectionModel] = []
    private var searchText: String = ""
    private enum StateView: Equatable {
        case content, loading, empty, searchEmpty
        case error(String, SyncError?, Bool)
    }
    private var displayedState: StateView?
    /// 共享导航状态 - 用于解决 PiP 导航状态丢失问题
    private let navigationState: LiveRoomNavigationState
    /// 共享命名空间 - 用于 zoom 过渡动画
    private let namespace: Namespace.ID
    /// 由 SwiftUI wrapper 注入,用来在 contextMenu 失败时弹 swiftui-toasts 的 toast。
    var toastPresenter: ((ToastValue) -> Void)?
    private let haloDecoration = AngelHaloRefreshControlDecoration()
    private var refreshTask: Task<Void, Never>?
    private var headerClockTimer: Timer?

    private lazy var collectionView: UICollectionView = {
        let layout = createCompositionalLayout()
        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        AppNavigationStyle.configure(cv)
        cv.backgroundColor = .clear
        cv.delegate = self
        cv.dataSource = self
        cv.register(LiveRoomCollectionViewCell.self, forCellWithReuseIdentifier: LiveRoomCollectionViewCell.reuseIdentifier)
        cv.register(FavoriteSectionHeaderView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader, withReuseIdentifier: FavoriteSectionHeaderView.reuseIdentifier)
        cv.refreshControl = refreshControl
        cv.translatesAutoresizingMaskIntoConstraints = false
        // 见 RoomListViewController:同样的 SwiftUI Button 卡 tap 修复(iOS 专属,macOS 不需要)
        cv.delaysContentTouches = false
        cv.panGestureRecognizer.delaysTouchesBegan = false
        cv.alwaysBounceVertical = true
        return cv
    }()

    private lazy var refreshControl: UIRefreshControl = {
        let rc = UIRefreshControl()
        // 保留系统下拉刷新手势与状态机，由 AngelHaloRefreshControlDecoration 在槽位内 120Hz 渲染 3D 光环。
        rc.tintColor = .clear
        rc.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        return rc
    }()

    private var skeletonHostingController: UIHostingController<FavoriteSkeletonView>?
    private var errorHostingController: UIHostingController<AnyView>?
    private var emptyHostingController: UIHostingController<AnyView>?
    private lazy var gridLayout = LiveRoomGridLayout(collectionView: collectionView, usesPosters: usesPosters)
    private weak var navigationScrollOwner: UIViewController?

    // MARK: - Initialization

    init(viewModel: AppFavoriteModel, page: FavoritePageState, navigationState: LiveRoomNavigationState, namespace: Namespace.ID) {
        self.viewModel = viewModel
        self.page = page
        self.usesPosters = page.segment == .onDemand
        self.navigationState = navigationState
        self.namespace = namespace
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        setContentScrollView(collectionView, for: .top)
        gridLayout.observeChanges(in: view)
        updateFilteredSections()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        view.setNeedsLayout()
        // 确保导航栏大标题与 .searchable 可以 100% 原生折叠
        navigationController?.navigationBar.prefersLargeTitles = true
        setContentScrollView(collectionView, for: .top)
        // The SwiftUI hosting controller owns the navigation item. Bind its
        // top edge to the list even when the tab swaps its root content in place.
        if let navigationController,
           let owner = sequence(first: self as UIViewController, next: { $0.parent })
               .first(where: { $0.parent === navigationController }) {
            owner.setContentScrollView(collectionView, for: .top)
            navigationScrollOwner = owner
        }
        if !usesPosters {
            startHeaderClockTimer()
            refreshVisibleSectionHeaders()
        }
        haloDecoration.isActiveOnScreen = true
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        haloDecoration.isActiveOnScreen = false
        stopHeaderClockTimer()
        if navigationScrollOwner?.contentScrollView(for: .top) === collectionView {
            navigationScrollOwner?.setContentScrollView(nil, for: .top)
        }
        navigationScrollOwner = nil
    }

    isolated deinit {
        headerClockTimer?.invalidate()
        haloDecoration.detach()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if gridLayout.updateIfNeeded(), skeletonHostingController != nil {
            showSkeletonView()
        }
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

        haloDecoration.themeAccentProvider = { AngelHaloThemeAccent.current() }
        haloDecoration.hasNewlyLiveProvider = { [weak self] in
            self?.viewModel.hasNewlyLiveRoomsFromLastRefresh ?? false
        }
        haloDecoration.attach(to: refreshControl, in: collectionView, isRefreshing: false)
    }

    private func startHeaderClockTimer() {
        headerClockTimer?.invalidate()
        headerClockTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshVisibleSectionHeaders()
            }
        }
    }

    private func stopHeaderClockTimer() {
        headerClockTimer?.invalidate()
        headerClockTimer = nil
    }

    private var groupsByPlatform: Bool {
        AngelLiveFavoriteStyle(rawValue: GeneralSettingModel().globalGeneralSettingFavoriteStyle) == .section
    }

    private func pluginIdentifier(for section: FavoriteLiveSectionModel) -> String {
        SandboxPluginCatalog.platform(for: section.type)?.pluginId ?? section.type.rawValue
    }

    func refreshVisibleSectionHeaders() {
        for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(
            ofKind: UICollectionView.elementKindSectionHeader
        ) {
            guard filteredSections.indices.contains(indexPath.section),
                  let header = collectionView.supplementaryView(
                      forElementKind: UICollectionView.elementKindSectionHeader,
                      at: indexPath
                  ) as? FavoriteSectionHeaderView else { continue }
            configure(header: header, sectionIndex: indexPath.section)
        }
    }

    private func configure(header: FavoriteSectionHeaderView, sectionIndex: Int) {
        let section = filteredSections[sectionIndex]
        let isFirstSection = sectionIndex == 0
        let relativeText = isFirstSection ? viewModel.relativeLastRefreshText() : nil
        if groupsByPlatform {
            let pluginId = pluginIdentifier(for: section)
            let isRefreshingPlugin = viewModel.refreshingPluginIds.contains(pluginId)
            header.configure(
                title: section.title,
                count: section.roomList.count,
                trailingMode: .platformRefresh(
                    relativeText: relativeText,
                    isRefreshing: isRefreshingPlugin,
                    onRefreshPlatform: { [weak self] in
                        guard let self else { return }
                        Task { @MainActor in
                            await self.viewModel.refreshPlugin(pluginId)
                            self.refreshVisibleSectionHeaders()
                        }
                    }
                )
            )
        } else if isFirstSection, let relativeText {
            header.configure(
                title: section.title,
                count: section.roomList.count,
                trailingMode: .relativeTime(
                    text: relativeText,
                    isStale: viewModel.isFavoriteDataStale(),
                    isRefreshing: viewModel.isFavoriteStatusRefreshing,
                    onRefreshAll: { [weak self] in
                        guard let self else { return }
                        Task { @MainActor in
                            await self.page.refresh(self.viewModel)
                            self.refreshVisibleSectionHeaders()
                        }
                    }
                )
            )
        } else {
            header.configure(title: section.title, count: section.roomList.count, trailingMode: .none)
        }
    }

    // MARK: - Compositional Layout

    private func isLiveSection(at index: Int) -> Bool {
        filteredSections.indices.contains(index) && filteredSections[index].title == "正在直播"
    }

    private func createCompositionalLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { [weak self] sectionIndex, environment in
            guard let self else { return nil }
            let usesGrid = self.usesPosters || self.isLiveSection(at: sectionIndex)
            let metrics = LiveRoomGridMetrics(
                containerWidth: environment.container.effectiveContentSize.width,
                traitCollection: environment.traitCollection,
                usesPosters: self.usesPosters
            )
            let width = metrics.favoriteItemWidth(compatibleWith: environment.traitCollection, horizontalRail: !usesGrid)
            let size = metrics.itemSize(compatibleWith: environment.traitCollection, width: width)
            guard size.width > 0 else { return nil }

            let itemSize = NSCollectionLayoutSize(widthDimension: .absolute(size.width), heightDimension: .absolute(size.height))
            let item = NSCollectionLayoutItem(layoutSize: itemSize)
            let group: NSCollectionLayoutGroup
            if usesGrid {
                let rowSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(size.height))
                group = .horizontal(layoutSize: rowSize, repeatingSubitem: item, count: metrics.columns)
                group.interItemSpacing = .flexible(metrics.interitemSpacing)
            } else {
                group = .horizontal(layoutSize: itemSize, subitems: [item])
            }

            let section = NSCollectionLayoutSection(group: group)
            if !usesGrid { section.orthogonalScrollingBehavior = .continuous }
            section.interGroupSpacing = usesGrid ? metrics.lineSpacing : metrics.interitemSpacing
            section.contentInsets = NSDirectionalEdgeInsets(
                top: self.usesPosters ? FavoritePosterHeaderMetrics.gridTopInset : FavoriteSectionLayout.topInset,
                leading: metrics.horizontalPadding,
                bottom: FavoriteSectionLayout.bottomInset, trailing: metrics.horizontalPadding
            )
            if self.usesPosters { return section }
            let headerSize = NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1),
                heightDimension: .absolute(FavoriteSectionLayout.headerHeight)
            )
            section.boundarySupplementaryItems = [
                NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: headerSize, elementKind: UICollectionView.elementKindSectionHeader, alignment: .top
                )
            ]
            return section
        }
    }

    // MARK: - Data

    func updateSearchText(_ text: String) {
        // 只在搜索文本真正变化时才更新
        guard searchText != text else { return }
        searchText = text
        updateFilteredSections()
    }

    func updatePosters(searchText: String) {
        self.searchText = searchText
        let rooms = page.posters(in: viewModel, searchText: searchText)
        let previous = filteredSections.first?.roomList ?? []
        if !previous.matchesRoomListContent(rooms) || posterProgress != page.progressByRoomID {
            var section = FavoriteLiveSectionModel()
            section.roomList = rooms
            filteredSections = rooms.isEmpty ? [] : [section]
            posterProgress = page.progressByRoomID
            collectionView.reloadData()
        }
        updateStateViewsOnly()
    }

    private func updateFilteredSections() {
        if usesPosters {
            updatePosters(searchText: searchText)
            return
        }
        let sections = viewModel.liveGroupedRoomList.map { section in
            var current = section
            current.roomList = section.roomList.refreshingDirectStreamTitles()
            return current
        }
        let nextSections: [FavoriteLiveSectionModel]
        if searchText.isEmpty {
            nextSections = sections
        } else {
            let keyword = searchText.lowercased()
            nextSections = sections.compactMap { section in
                let rooms = section.roomList.filter { room in
                    room.userName.lowercased().contains(keyword) ||
                    room.roomTitle.lowercased().contains(keyword)
                }
                guard !rooms.isEmpty else { return nil }
                var newSection = FavoriteLiveSectionModel()
                newSection.roomList = rooms
                newSection.title = section.title
                newSection.type = section.type
                return newSection
            }
        }
        let unchanged = filteredSections.elementsEqual(nextSections) { old, new in
            old.title == new.title && old.roomList.matchesRoomListContent(new.roomList)
        }
        filteredSections = nextSections
        if !unchanged { collectionView.reloadData() }
        updateStateViewsOnly()
    }

    func reloadData() {
        updateFilteredSections()
    }

    /// 仅更新状态视图（skeleton/error/empty），不触发 collectionView.reloadData()
    /// 用于 syncStatus、isLoading 等状态变化但数据未变时
    func updateStateViewsOnly() {
        let state: StateView
        if viewModel.isLoading && viewModel.roomList.isEmpty {
            state = .loading
        } else if viewModel.shouldShowBlockingCloudError {
            // 云同步失败不遮挡已加载的本地收藏；仅本地也无数据时显示整页错误。
            state = .error(viewModel.cloudKitStateString, viewModel.lastSyncError, viewModel.isCloudSyncing)
        } else if filteredSections.isEmpty {
            state = searchText.isEmpty ? .empty : .searchEmpty
        } else {
            state = .content
        }

        guard displayedState != state else { return }
        displayedState = state
        hideAllStateViews()
        switch state {
        case .content: break
        case .loading: showSkeletonView()
        case .error(let message, _, _): showErrorView(message: message)
        case .empty: showEmptyView()
        case .searchEmpty: showSearchEmptyView()
        }
    }

    // MARK: - State Views

    private func hideAllStateViews() {
        skeletonHostingController?.view.removeFromSuperview()
        skeletonHostingController?.removeFromParent()
        skeletonHostingController = nil

        errorHostingController?.view.removeFromSuperview()
        errorHostingController?.removeFromParent()
        errorHostingController = nil

        emptyHostingController?.view.removeFromSuperview()
        emptyHostingController?.removeFromParent()
        emptyHostingController = nil
    }

    private func showSkeletonView() {
        let skeletonView = FavoriteSkeletonView(metrics: gridLayout.metrics, traits: collectionView.traitCollection,
                                               groupsByPlatform: groupsByPlatform)
        if let skeletonHostingController {
            skeletonHostingController.rootView = skeletonView
            return
        }
        let hostingController = UIHostingController(rootView: skeletonView)
        hostingController.view.backgroundColor = UIColor(AppConstants.Colors.primaryBackground)
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false

        addChild(hostingController)
        view.addSubview(hostingController.view)

        NSLayoutConstraint.activate([
            hostingController.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            hostingController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hostingController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hostingController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        hostingController.didMove(toParent: self)
        skeletonHostingController = hostingController
    }

    private func showErrorView(message: String) {
        let errorView = AnyView(
            FavoriteCloudUnavailableView(
                statusMessage: message,
                syncError: viewModel.lastSyncError,
                hasLocalFavorites: !viewModel.roomList.isEmpty,
                isRefreshing: viewModel.isCloudSyncing,
                onRetry: { [weak self] in
                    self?.handleRefresh()
                }
            )
        )
        showStateView(errorView, storeIn: &errorHostingController)
    }

    private func showEmptyView() {
        let emptyView = AnyView(
            AppEmptyStateView(
                icon: .heart, tone: .accent, surface: .page,
                title: usesPosters ? "暂无作品收藏" : "暂无收藏",
                message: usesPosters ? "收藏喜欢的作品后，会显示在这里。" : "在其他页面添加喜欢的直播间后，会显示在这里。"
            )
        )
        showStateView(emptyView, storeIn: &emptyHostingController)
        emptyHostingController?.view.isUserInteractionEnabled = false
    }

    private func showSearchEmptyView() {
        let emptyView = AnyView(
            AppEmptyStateView(
                icon: usesPosters ? .heart : .user, tone: .neutral, surface: .page,
                title: usesPosters ? "未找到相关作品" : "未找到相关主播",
                message: usesPosters ? "换个片名或剧名试试。" : "换个关键词试试，或者直接搜索房间号和分享链接。"
            )
        )
        showStateView(emptyView, storeIn: &emptyHostingController)
        emptyHostingController?.view.isUserInteractionEnabled = false
    }

    private func showStateView(_ view: AnyView, storeIn controller: inout UIHostingController<AnyView>?) {
        let hostingController = UIHostingController(rootView: AnyView(view.arcLoadingStyle().appWindowContext()))
        hostingController.view.backgroundColor = UIColor(AppConstants.Colors.primaryBackground)
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false

        addChild(hostingController)
        self.view.addSubview(hostingController.view)

        NSLayoutConstraint.activate([
            hostingController.view.topAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.topAnchor),
            hostingController.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
            hostingController.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
            hostingController.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor)
        ])

        hostingController.didMove(toParent: self)
        controller = hostingController
    }

    // MARK: - Actions

    @objc private func handleRefresh() {
        guard refreshTask == nil else { return }
        haloDecoration.update(isRefreshing: true)
        refreshTask = Task { @MainActor in
            defer {
                refreshControl.endRefreshing()
                refreshTask = nil
                refreshVisibleSectionHeaders()
            }
            await AngelHaloRefreshPacing.run(
                scrollViewIDProvider: { [weak self] in self?.haloDecoration.pacingScrollViewID },
                onWillComplete: { [weak self] outcome in
                    guard let self else { return }
                    self.haloDecoration.notifyRefreshFinished(
                        outcome: outcome,
                        hasNewlyLiveRooms: !self.usesPosters && self.viewModel.hasNewlyLiveRoomsFromLastRefresh
                    )
                },
                operation: { [weak self] in
                    guard let self else { return .failure }
                    await self.viewModel.pullToRefresh()
                    guard !Task.isCancelled else { return .failure }
                    self.updateFilteredSections()
                    return self.viewModel.shouldShowBlockingCloudError ? .failure : .success
                }
            )
            if Task.isCancelled {
                haloDecoration.update(isRefreshing: false, hasNewlyLiveRooms: false)
            }
        }
    }

    func cancelPendingRefresh() {
        refreshTask?.cancel()
        haloDecoration.detach()
    }
}

// MARK: - UICollectionViewDataSource

extension FavoriteListViewController: UICollectionViewDataSource {
    func numberOfSections(in collectionView: UICollectionView) -> Int {
        // 使用局部快照避免数据竞争导致的崩溃
        let sections = filteredSections
        return sections.count
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        // 使用局部快照避免数据竞争导致的崩溃
        let sections = filteredSections
        guard section >= 0, section < sections.count else {
            return 0
        }
        return sections[section].roomList.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: LiveRoomCollectionViewCell.reuseIdentifier, for: indexPath) as? LiveRoomCollectionViewCell else {
            return UICollectionViewCell()
        }

        // 使用局部快照避免数据竞争导致的崩溃
        let sections = filteredSections
        guard indexPath.section < sections.count else {
            return cell
        }
        let rooms = sections[indexPath.section].roomList
        guard indexPath.item < rooms.count else {
            return cell
        }
        let room = rooms[indexPath.item]
        if let poster = gridLayout.metrics.poster {
            cell.configurePoster(room, metrics: poster, namespace: namespace,
                                 showsSource: true, progress: posterProgress[room.id])
            cell.attachHostingController(to: self)
            return cell
        }
        let cardWidth = gridLayout.metrics.favoriteItemWidth(
            compatibleWith: collectionView.traitCollection,
            horizontalRail: !isLiveSection(at: indexPath.section)
        )
        cell.configure(with: room, favoriteModel: viewModel, navigationState: navigationState,
                       namespace: namespace, showsCoverBadge: true, cardWidth: cardWidth)
        cell.attachHostingController(to: self)

        return cell
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        guard kind == UICollectionView.elementKindSectionHeader,
              let header = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: FavoriteSectionHeaderView.reuseIdentifier, for: indexPath) as? FavoriteSectionHeaderView else {
            return UICollectionReusableView()
        }

        // 使用局部快照避免数据竞争导致的崩溃
        let sections = filteredSections
        guard indexPath.section < sections.count else {
            return header
        }
        configure(header: header, sectionIndex: indexPath.section)

        return header
    }
}

// MARK: - UICollectionViewDelegate

extension FavoriteListViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        defer { collectionView.deselectItem(at: indexPath, animated: true) }
        let sections = filteredSections
        guard indexPath.section < sections.count else { return }
        let rooms = sections[indexPath.section].roomList
        guard indexPath.item < rooms.count else { return }
        let room = rooms[indexPath.item]
        if usesPosters {
            guard PlatformHostBehavior.isOnDemand(room.liveType) else {
                let menu = RoomOriginalLinkMenu(displayScale: collectionView.traitCollection.displayScale)
                toastPresenter?(menu.toast(.circleAlert, message: "当前来源不可用，请检查来源配置"))
                return
            }
            navigationState.navigate(to: room)
            return
        }
        // mode = .local:用本地 liveState 判断
        // liveState 为 nil 或非 close 视为在播
        let isLive: Bool = {
            guard let raw = room.liveState, let state = LiveState(rawValue: raw) else { return true }
            return state != .close
        }()
        if room.isDirectStreamRoom || isLive || VodRouting.declaresVod(room) || ShortDramaRouting.isShortDrama(room)
            || PlatformHostBehavior.isPlayableRoom(room) {
            navigationState.navigate(to: room)
        } else {
            let alert = UIAlertController(title: "主播已下播", message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好的", style: .default))
            present(alert, animated: true)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        let menu = RoomOriginalLinkMenu(displayScale: collectionView.traitCollection.displayScale)
        let sections = filteredSections
        guard indexPath.section < sections.count else { return nil }
        let rooms = sections[indexPath.section].roomList
        guard indexPath.item < rooms.count else { return nil }
        let room = rooms[indexPath.item]
        let viewModel = self.viewModel

        return menu.configuration(for: room, toastPresenter: toastPresenter) { [weak self] in
            let refreshStatus = UIAction(
                title: "刷新直播状态",
                image: menu.actionImage(.rotateCw)
            ) { [weak self] _ in
                let toastPresenter = self?.toastPresenter
                Task { @MainActor in
                    let result = await viewModel.refreshRoom(room)
                    if result.succeeded {
                        let statusText = result.updatedRoom.liveState == LiveState.live.rawValue ? "正在直播" : "暂未开播"
                        toastPresenter?(menu.toast(.circleCheck, message: "状态已更新：\(statusText)"))
                    } else {
                        toastPresenter?(menu.toast(.circleAlert, message: "刷新直播状态失败"))
                    }
                }
            }
            let unfavorite = UIAction(
                title: "取消收藏",
                image: menu.actionImage(.heart),
                attributes: .destructive
            ) { [weak self] _ in
                let toastPresenter = self?.toastPresenter
                Task { @MainActor in
                    do {
                        try await viewModel.removeFavoriteRoom(room: room)
                        toastPresenter?(menu.toast(.heart, message: "已取消收藏"))
                    } catch {
                        let detail = FavoriteService.formatErrorCode(error: error)
                        toastPresenter?(menu.toast(.circleAlert, message: "取消收藏失败:\(detail)"))
                        Logger.warning("取消收藏失败: \(error)", category: .favorite)
                    }
                }
            }
            if self?.usesPosters == true { return [unfavorite] }
            return menu.addingDirectStreamActions(to: [refreshStatus, unfavorite], for: room, presenter: self, toast: self?.toastPresenter)
        }
    }
}

// MARK: - Section Header View

class FavoriteSectionHeaderView: UICollectionReusableView {
    static let reuseIdentifier = "FavoriteSectionHeaderView"
    private typealias Metrics = FavoritePosterHeaderMetrics

    enum TrailingMode {
        case none
        case relativeTime(text: String, isStale: Bool, isRefreshing: Bool, onRefreshAll: () -> Void)
        case platformRefresh(relativeText: String?, isRefreshing: Bool, onRefreshPlatform: () -> Void)
    }

    private let statusDot: UIView = {
        let view = UIView()
        view.layer.cornerRadius = Metrics.liveDotDiameter / 2
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: Metrics.liveTitleSize, weight: .semibold)
        label.textColor = .label
        label.accessibilityTraits.insert(.header)
        return label
    }()

    private let countLabel: UILabel = {
        let label = UILabel()
        label.font = .monospacedDigitSystemFont(ofSize: Metrics.liveCountSize, weight: .medium)
        label.textColor = .secondaryLabel
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let trailingStack: UIStackView = {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = Metrics.liveSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private let relativeTimeLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: Metrics.liveTimeSize, weight: .regular)
        label.textColor = .tertiaryLabel
        label.isHidden = true
        return label
    }()

    private lazy var trailingActionButton: UIButton = {
        var configuration = UIButton.Configuration.plain()
        configuration.baseForegroundColor = .tertiaryLabel
        configuration.contentInsets = .zero
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: Metrics.liveTimeSize, weight: .regular)
            return outgoing
        }
        let button = UIButton(configuration: configuration)
        button.contentHorizontalAlignment = .trailing
        button.isHidden = true
        button.addTarget(self, action: #selector(handleTrailingAction), for: .touchUpInside)
        return button
    }()

    private let trailingSpinner: UIActivityIndicatorView = {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.hidesWhenStopped = true
        spinner.transform = CGAffineTransform(scaleX: 0.78, y: 0.78)
        return spinner
    }()

    private var trailingAction: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        trailingAction = nil
        relativeTimeLabel.isHidden = true
        trailingActionButton.isHidden = true
        trailingSpinner.stopAnimating()
    }

    private func setupUI() {
        let titleStack = UIStackView(arrangedSubviews: [statusDot, titleLabel])
        titleStack.alignment = .center
        titleStack.spacing = Metrics.liveSpacing
        titleStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleStack)
        addSubview(countLabel)
        addSubview(trailingStack)
        trailingStack.addArrangedSubview(relativeTimeLabel)
        trailingStack.addArrangedSubview(trailingActionButton)
        trailingStack.addArrangedSubview(trailingSpinner)

        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        // UIStackView 会给隐藏的子视图添加零宽约束。
        let dotWidth = statusDot.widthAnchor.constraint(equalToConstant: Metrics.liveDotDiameter)
        let buttonWidth = trailingActionButton.widthAnchor.constraint(greaterThanOrEqualToConstant: Metrics.hitHeight)
        dotWidth.priority = .defaultHigh
        buttonWidth.priority = .defaultHigh

        NSLayoutConstraint.activate([
            dotWidth,
            statusDot.heightAnchor.constraint(equalToConstant: Metrics.liveDotDiameter),
            titleStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleStack.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.liveHeaderTop),
            titleStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Metrics.liveHeaderBottom),
            countLabel.leadingAnchor.constraint(equalTo: titleStack.trailingAnchor, constant: Metrics.liveSpacing),
            countLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
            buttonWidth,
            trailingActionButton.heightAnchor.constraint(equalToConstant: Metrics.hitHeight),
            trailingStack.leadingAnchor.constraint(greaterThanOrEqualTo: countLabel.trailingAnchor, constant: Metrics.liveSpacing),
            trailingStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            trailingStack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @objc private func handleTrailingAction() {
        trailingAction?()
    }

    func configure(title: String, count: Int, trailingMode: TrailingMode = .none) {
        titleLabel.text = title
        countLabel.text = "\(count)"

        statusDot.backgroundColor = title == "正在直播" ? .systemGreen : .tertiaryLabel

        trailingAction = nil
        relativeTimeLabel.isHidden = true
        trailingActionButton.isHidden = true
        trailingSpinner.stopAnimating()

        switch trailingMode {
        case .none:
            statusDot.isHidden = false
        case let .relativeTime(text, isStale, isRefreshing, onRefreshAll):
            statusDot.isHidden = false
            if isRefreshing {
                relativeTimeLabel.text = "刷新中"
                relativeTimeLabel.isHidden = false
            } else if isStale {
                trailingAction = onRefreshAll
                var configuration = trailingActionButton.configuration ?? .plain()
                configuration.title = "\(text) ↻"
                trailingActionButton.configuration = configuration
                trailingActionButton.accessibilityLabel = "上次刷新 \(text)，轻点刷新收藏"
                trailingActionButton.isHidden = false
            } else {
                relativeTimeLabel.text = text
                relativeTimeLabel.isHidden = false
            }
        case let .platformRefresh(relativeText, isRefreshing, onRefreshPlatform):
            statusDot.isHidden = true
            if let relativeText {
                relativeTimeLabel.text = relativeText
                relativeTimeLabel.isHidden = false
            }
            if isRefreshing {
                trailingSpinner.startAnimating()
            } else {
                trailingAction = onRefreshPlatform
                var configuration = trailingActionButton.configuration ?? .plain()
                configuration.title = "刷新本平台"
                trailingActionButton.configuration = configuration
                trailingActionButton.accessibilityLabel = "刷新\(title)"
                trailingActionButton.isHidden = false
            }
        }
    }
}

// MARK: - Skeleton View

struct FavoriteSkeletonView: View {
    let metrics: LiveRoomGridMetrics
    let traits: UITraitCollection
    let groupsByPlatform: Bool

    var body: some View {
        if let poster = metrics.poster {
            ScrollView {
                poster.skeletonRows().padding(.top, FavoritePosterHeaderMetrics.gridTopInset)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("正在加载")
        } else {
            ScrollView {
                VStack(spacing: FavoriteSectionLayout.bottomInset) {
                    skeletonSection(horizontalRail: groupsByPlatform)
                    skeletonSection(horizontalRail: true)
                }
            }
            .safeShimmering()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("正在加载")
        }
    }

    @ViewBuilder
    private func skeletonSection(horizontalRail: Bool) -> some View {
        let width = metrics.favoriteItemWidth(compatibleWith: traits, horizontalRail: horizontalRail)
        let size = metrics.itemSize(compatibleWith: traits, width: width)
        if size.width > 0 {
            VStack(alignment: .leading, spacing: FavoriteSectionLayout.topInset) {
                HStack(spacing: FavoritePosterHeaderMetrics.liveSpacing) {
                    if !groupsByPlatform {
                        Circle()
                            .fill(Color.gray.opacity(0.3))
                            .frame(width: FavoritePosterHeaderMetrics.liveDotDiameter,
                                   height: FavoritePosterHeaderMetrics.liveDotDiameter)
                    }
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.gray.opacity(0.3))
                        .frame(width: 60, height: FavoritePosterHeaderMetrics.liveTitleSize)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.gray.opacity(0.2))
                        .frame(width: 10, height: FavoritePosterHeaderMetrics.liveCountSize)
                }
                .padding(.top, FavoritePosterHeaderMetrics.liveHeaderTop)
                .padding(.bottom, FavoritePosterHeaderMetrics.liveHeaderBottom)
                .frame(height: FavoriteSectionLayout.headerHeight)
                .padding(.horizontal, metrics.horizontalPadding)

                if horizontalRail {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: metrics.interitemSpacing) {
                            skeletonCards(count: Int(ceil(metrics.horizontalRailVisibleItems)), size: size)
                        }
                        .padding(.horizontal, metrics.horizontalPadding)
                    }
                } else {
                    let column = GridItem(.fixed(size.width), spacing: metrics.interitemSpacing)
                    LazyVGrid(columns: Array(repeating: column, count: metrics.columns), spacing: metrics.lineSpacing) {
                        skeletonCards(count: metrics.columns * 2, size: size)
                    }
                    .padding(.horizontal, metrics.horizontalPadding)
                }
            }
        }
    }

    private func skeletonCards(count: Int, size: CGSize) -> some View {
        ForEach(0..<count, id: \.self) { _ in
            LiveRoomCardSkeleton(width: size.width, shimmers: false)
                .frame(width: size.width, height: size.height)
        }
    }
}
