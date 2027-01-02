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

class FavoriteListViewController: UIViewController {

    // MARK: - Properties

    let viewModel: AppFavoriteModel
    private let page: FavoritePageState
    private typealias Section = FavoriteListContent.Section
    private typealias Item = FavoriteListContent.Item
    private typealias DataSource = UICollectionViewDiffableDataSource<Section, Item>
    private var dataSource: DataSource!
    private(set) var content = FavoriteListContent(groups: [], segment: .live, byPlatform: false, key: \.id)
    private var hasDeferredRegroup = false
    private(set) var usesPosters: Bool
    private(set) var hasCategories: Bool
    private(set) var headerLayout: FavoritePosterHeaderMetrics.Layout
    private var posterProgress: [String: OnDemandFavoriteProgressSummary] = [:]
    private var searchText = ""
    private enum StateView: Equatable {
        case content, loading, empty, searchEmpty
        case error(String, SyncError?, Bool)
    }
    private var displayedState: StateView?
    /// 共享导航状态 - 用于解决 PiP 导航状态丢失问题
    let navigationState: LiveRoomNavigationState
    /// 共享命名空间 - 用于 zoom 过渡动画
    private let namespace: Namespace.ID
    /// 由 SwiftUI wrapper 注入,用来在 contextMenu 失败时弹 swiftui-toasts 的 toast。
    var toastPresenter: ((ToastValue) -> Void)?
    private let haloDecoration = AngelHaloRefreshControlDecoration()
    private var pullRefresh: (request: FavoritePageState.ManualRefresh, task: Task<Void, Never>)?
    private var headerClockTimer: Timer?

    private lazy var collectionView: UICollectionView = {
        let layout = createCompositionalLayout()
        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        AppNavigationStyle.configure(cv)
        cv.backgroundColor = .clear
        cv.delegate = self
        cv.contentInsetAdjustmentBehavior = .automatic
        cv.register(FavoriteCategorySwitcher.self, forSupplementaryViewOfKind: FavoriteCategorySwitcher.kind,
                    withReuseIdentifier: FavoriteCategorySwitcher.kind)
        cv.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "FavoriteState")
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

    private lazy var gridLayout = LiveRoomGridLayout(collectionView: collectionView, usesPosters: usesPosters,
                                                    reloadsDataOnChange: false)
    private weak var navigationScrollOwner: UIViewController?

    // MARK: - Initialization

    init(viewModel: AppFavoriteModel, page: FavoritePageState, navigationState: LiveRoomNavigationState, namespace: Namespace.ID) {
        self.viewModel = viewModel
        self.page = page
        self.hasCategories = page.categoryTitle(in: viewModel) != nil
        self.usesPosters = hasCategories && page.segment == .onDemand
        self.headerLayout = .init(usesPosters: usesPosters, favorites: viewModel)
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
        configureDataSource()
        gridLayout.observeChanges(in: view)
        updateFilteredSections()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        collectionView.updatePlaylistPreviews()
        view.setNeedsLayout()
        // 导航项属于外层导航页面。两个入口共用同一根滚动源，子页不再接管大标题。
        let owner = sequence(first: self as UIViewController, next: { $0.parent })
            .first(where: { $0.parent is UINavigationController }) ?? self
        owner.setContentScrollView(collectionView, for: .top)
        navigationScrollOwner = owner
        if !usesPosters {
            startHeaderClockTimer()
            refreshVisibleSectionHeaders()
        }
        haloDecoration.isActiveOnScreen = true
    }

    #if DEBUG
    private var openedChatDemo = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Enter through a mounted card so zoom has the same source as a tap.
        guard PosterDemoPage.current == .portraitLiveChat, !openedChatDemo,
              !ProcessInfo.processInfo.arguments.contains("-AngelLiveChatManualEntry"),
              let path = collectionView.indexPathsForVisibleItems.first(where: {
                  room(at: $0) == PosterDemoPage.portraitLiveChat.room
              }) else { return }
        openedChatDemo = true
        collectionView(collectionView, didSelectItemAt: path)
    }
    #endif

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        collectionView.updatePlaylistPreviews(moving: true)
        haloDecoration.isActiveOnScreen = false
        finishPullRefresh(cancelled: true)
        page.cancelManualRefresh()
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
        collectionView.updatePlaylistPreviews()
        guard gridLayout.updateIfNeeded() else { return }
        refreshCategoryHeader()
        for path in collectionView.indexPathsForVisibleItems {
            guard let cell = collectionView.cellForItem(at: path) else { continue }
            if let card = cell as? LiveRoomCollectionViewCell, let room = room(at: path) {
                configure(card, room: room, section: path.section)
            } else if dataSource.itemIdentifier(for: path) == .placeholder {
                configureState(cell)
            }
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

    private func configureDataSource() {
        dataSource = DataSource(collectionView: collectionView) { [weak self] list, path, item in
            guard let self else { return nil }
            if item == .placeholder {
                let cell = list.dequeueReusableCell(withReuseIdentifier: "FavoriteState", for: path)
                configureState(cell)
                return cell
            }
            let cell = list.dequeueReusableCell(
                withReuseIdentifier: LiveRoomCollectionViewCell.reuseIdentifier, for: path
            ) as! LiveRoomCollectionViewCell
            if let room = content.rooms[item] {
                configure(cell, room: room, section: path.section)
            }
            return cell
        }
        dataSource.supplementaryViewProvider = { [weak self] list, kind, path in
            guard let self else { return nil }
            if kind == FavoriteCategorySwitcher.kind {
                let header = list.dequeueReusableSupplementaryView(
                    ofKind: kind, withReuseIdentifier: kind, for: path
                ) as! FavoriteCategorySwitcher
                configureCategories(header)
                return header
            }
            let header = list.dequeueReusableSupplementaryView(
                ofKind: kind, withReuseIdentifier: FavoriteSectionHeaderView.reuseIdentifier, for: path
            ) as! FavoriteSectionHeaderView
            configure(header: header, sectionIndex: path.section)
            return header
        }
    }

    private func configure(_ cell: LiveRoomCollectionViewCell, room: LiveModel, section: Int) {
        let metrics = gridLayout.metrics
        if let poster = metrics.poster {
            cell.configurePoster(room, metrics: poster, namespace: namespace,
                                 showsSource: true, progress: posterProgress[room.id])
        } else {
            let width = isLiveSection(at: section) ? metrics.itemWidth : metrics.horizontalRailItemWidth
            cell.configure(with: room, favoriteModel: viewModel, navigationState: navigationState,
                           namespace: namespace, showsCoverBadge: true, cardWidth: width)
        }
        cell.attachHostingController(to: self)
    }

    private func configureCategories(_ header: FavoriteCategorySwitcher) {
        header.update(page: page, favorites: viewModel, margin: gridLayout.metrics.horizontalPadding,
                      layout: headerLayout)
    }

    private func refreshCategoryHeader() {
        for case let header as FavoriteCategorySwitcher in collectionView.visibleSupplementaryViews(
            ofKind: FavoriteCategorySwitcher.kind
        ) {
            configureCategories(header)
        }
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
            guard let header = collectionView.supplementaryView(
                      forElementKind: UICollectionView.elementKindSectionHeader,
                      at: indexPath
                  ) as? FavoriteSectionHeaderView else { continue }
            configure(header: header, sectionIndex: indexPath.section)
        }
    }

    private func configure(header: FavoriteSectionHeaderView, sectionIndex: Int) {
        guard let id = dataSource.sectionIdentifier(for: sectionIndex),
              let section = content.groups[id], id != .posters else { return }
        let isFirstSection = sectionIndex == 0
        let relativeText = isFirstSection ? viewModel.relativeLastRefreshText() : nil
        if case .platform = id {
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
                            await self.page.refreshFromButton(self.viewModel)
                            self.refreshVisibleSectionHeaders()
                        }
                    }
                )
            )
        } else {
            header.configure(title: section.title, count: section.roomList.count, trailingMode: .none)
        }
    }

    // MARK: - Data

    func updateContent(searchText: String) {
        let searchChanged = self.searchText != searchText
        self.searchText = searchText
        loadViewIfNeeded()
        let nextHasCategories = page.categoryTitle(in: viewModel) != nil
        let nextUsesPosters = nextHasCategories && page.segment == .onDemand
        let switched = nextUsesPosters != usesPosters
        if switched {
            finishPullRefresh(cancelled: true)
            usesPosters = nextUsesPosters
            gridLayout.usesPosters = usesPosters
            if usesPosters {
                stopHeaderClockTimer()
            } else if view.window != nil {
                startHeaderClockTimer()
            }
        }
        let previousLayout = headerLayout
        headerLayout = .init(usesPosters: usesPosters, favorites: viewModel)
        if hasCategories != nextHasCategories {
            hasCategories = nextHasCategories
            (collectionView.collectionViewLayout as? UICollectionViewCompositionalLayout)?.configuration = layoutConfiguration()
        }
        if hasCategories {
            refreshCategoryHeader()
        }
        if headerLayout.height() != previousLayout.height() {
            // 只有筛选行增减需要改页头高度。同行排序不改变分栏的尺寸和位置。
            collectionView.collectionViewLayout.invalidateLayout()
        }
        updateFilteredSections(animated: switched, searchChanged: searchChanged)
    }

    private func updateFilteredSections(animated: Bool = false, searchChanged: Bool = false) {
        let groups: [FavoriteLiveSectionModel]
        if usesPosters {
            var group = FavoriteLiveSectionModel()
            group.roomList = page.posters(in: viewModel, searchText: searchText)
            groups = [group]
        } else {
            let keyword = searchText.lowercased()
            groups = viewModel.liveGroupedRoomList.compactMap { group in
                var filtered = group
                filtered.roomList = group.roomList.refreshingDirectStreamTitles()
                if !keyword.isEmpty {
                    filtered.roomList.removeAll {
                        !$0.userName.lowercased().contains(keyword) && !$0.roomTitle.lowercased().contains(keyword)
                    }
                }
                return filtered.roomList.isEmpty ? nil : filtered
            }
        }

        let next = FavoriteListContent(groups: groups, segment: usesPosters ? .onDemand : .live,
                                       byPlatform: !usesPosters && groupsByPlatform, key: viewModel.favoriteKey(for:))
        let update = next.update(from: content, refreshing: !searchChanged && viewModel.isFavoriteStatusRefreshing)
        hasDeferredRegroup = update == .deferRegroup
        if hasDeferredRegroup {
            refreshVisibleSectionHeaders()
            return
        }
        let progress = usesPosters ? page.progressByRoomID : [:]
        let changed = next.rooms.compactMap { item, room -> Item? in
            guard let old = content.rooms[item] else { return nil }
            let same = old.matchesCardDisplay(room, poster: usesPosters)
                && posterProgress[old.id] == progress[room.id]
            return same ? nil : item
        }
        let wasEmpty = content.rooms.isEmpty
        content = next
        posterProgress = progress
        let previousState = displayedState
        displayedState = currentState
        let stateChanged = previousState != displayedState && content.rooms.isEmpty
        if update == .inPlace, !stateChanged, !animated {
            // 固定尺寸的卡片原位更新。尚未准备的单元格在出队时直接读取最新 content。
            for item in changed {
                guard let path = dataSource.indexPath(for: item),
                      let cell = collectionView.cellForItem(at: path) as? LiveRoomCollectionViewCell,
                      let room = next.rooms[item] else { continue }
                configure(cell, room: room, section: path.section)
            }
        } else {
            var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
            snapshot.appendSections(content.sections)
            for section in content.sections {
                snapshot.appendItems(content.items[section] ?? [], toSection: section)
            }
            snapshot.reconfigureItems(changed)
            if wasEmpty, content.rooms.isEmpty, previousState != nil {
                snapshot.reconfigureItems([.placeholder])
            }
            if update == .regroup {
                UIView.performWithoutAnimation {
                    let before = viewport
                    dataSource.apply(snapshot, animatingDifferences: false)
                    collectionView.layoutIfNeeded()
                    if let y = before.offsetToRestore(after: viewport, contentHeight: collectionView.contentSize.height) {
                        collectionView.contentOffset.y = y
                    }
                }
            } else {
                dataSource.apply(snapshot, animatingDifferences: animated && !UIAccessibility.isReduceMotionEnabled)
            }
        }
        refreshVisibleSectionHeaders()
    }

    private var viewport: FavoriteListViewport {
        let inset = collectionView.adjustedContentInset
        return FavoriteListViewport(
            bounds: collectionView.bounds, topInset: inset.top, bottomInset: inset.bottom,
            moving: collectionView.isTracking || collectionView.isDragging || collectionView.isDecelerating
                || refreshControl.isRefreshing || haloDecoration.haloView.physics.phase != .idle
        )
    }

    private var currentState: StateView {
        if !content.rooms.isEmpty { return .content }
        if viewModel.isLoading && viewModel.roomList.isEmpty { return .loading }
        if viewModel.shouldShowBlockingCloudError {
            return .error(viewModel.cloudKitStateString, viewModel.lastSyncError, viewModel.isCloudSyncing)
        }
        return searchText.isEmpty ? .empty : .searchEmpty
    }

    func updateStateViewsOnly() {
        if hasDeferredRegroup, !viewModel.isFavoriteStatusRefreshing {
            updateFilteredSections()
            return
        }
        let state = currentState
        guard displayedState != state else { return }
        displayedState = state
        if let path = dataSource.indexPath(for: .placeholder), let cell = collectionView.cellForItem(at: path) {
            configureState(cell)
        }
    }

    // MARK: - State Views

    private func configureState(_ cell: UICollectionViewCell) {
        let metrics = gridLayout.metrics
        let traits = collectionView.traitCollection
        let available = collectionView.bounds.inset(by: collectionView.adjustedContentInset).height
        let minimumHeight = max(0, available - (hasCategories ? headerLayout.height() : 0))
        let stateView: AnyView
        switch displayedState {
        case .loading:
            stateView = AnyView(FavoriteSkeletonView(metrics: metrics, traits: traits, groupsByPlatform: groupsByPlatform,
                                                     posterTopInset: headerLayout.posterTopInset))
        case .error(let message, let error, let refreshing):
            stateView = AnyView(FavoriteCloudUnavailableView(
                statusMessage: message, syncError: error, hasLocalFavorites: !viewModel.roomList.isEmpty,
                isRefreshing: refreshing, onRetry: { [page, viewModel] in
                    Task { await page.refreshFromButton(viewModel) }
                }
            ))
        case .searchEmpty:
            stateView = AnyView(AppEmptyStateView(
                icon: usesPosters ? .heart : .user, tone: .neutral, surface: .page,
                title: usesPosters ? "未找到相关作品" : "未找到相关主播",
                message: usesPosters ? "换个片名或剧名试试。" : "换个关键词试试，或者直接搜索房间号和分享链接。"
            ))
        case .empty:
            stateView = AnyView(AppEmptyStateView(
                icon: .heart, tone: .accent, surface: .page,
                title: usesPosters ? "暂无作品收藏" : "暂无收藏",
                message: usesPosters ? "收藏喜欢的作品后，会显示在这里。" : "在其他页面添加喜欢的直播间后，会显示在这里。"
            ))
        case nil, .content: return
        }
        cell.contentConfiguration = UIHostingConfiguration {
            stateView.arcLoadingStyle().appWindowContext()
                .frame(maxWidth: .infinity, minHeight: minimumHeight)
        }.margins(.all, 0)
    }

    func room(at indexPath: IndexPath) -> LiveModel? {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return content.rooms[item]
    }

    // MARK: - Actions

    @objc private func handleRefresh() {
        guard pullRefresh == nil else { return }
        let request = page.beginManualRefresh()
        haloDecoration.update(isRefreshing: true)
        let task = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            await AngelHaloRefreshPacing.run(
                scrollViewIDProvider: { [weak self] in
                    guard let self, self.page.manualRefresh == request else { return nil }
                    return self.haloDecoration.pacingScrollViewID
                },
                onWillComplete: { [weak self] outcome in
                    guard let self, self.page.manualRefresh == request else { return }
                    self.haloDecoration.notifyRefreshFinished(
                        outcome: outcome,
                        hasNewlyLiveRooms: !self.usesPosters && self.viewModel.hasNewlyLiveRoomsFromLastRefresh
                    )
                },
                operation: { [weak self] in
                    guard let page = self?.page, let model = self?.viewModel,
                          page.manualRefresh == request else { return .failure }
                    await page.refresh(model)
                    return model.shouldShowBlockingCloudError ? .failure : .success
                }
            )
            // 节奏控制器内部任务独立于调用者。迟到的旧任务不能收起下一次下拉。
            guard let self, self.pullRefresh?.request == request else { return }
            self.finishPullRefresh(cancelled: self.page.manualRefresh != request)
            self.refreshVisibleSectionHeaders()
        }
        pullRefresh = (request, task)
    }

    private func finishPullRefresh(cancelled: Bool) {
        let current = pullRefresh
        pullRefresh = nil
        if cancelled {
            current?.task.cancel()
            haloDecoration.cancelRefresh()
        }
        if let current { page.endManualRefresh(current.request) }
        if refreshControl.isRefreshing {
            if !cancelled { haloDecoration.prepareForNativeRetraction() }
            refreshControl.endRefreshing()
        }
    }

    func cancelPendingRefresh() {
        finishPullRefresh(cancelled: true)
        page.cancelManualRefresh()
        haloDecoration.detach()
    }
}
