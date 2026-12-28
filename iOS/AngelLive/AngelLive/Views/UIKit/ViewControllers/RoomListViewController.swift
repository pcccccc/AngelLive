//
//  RoomListViewController.swift
//  AngelLive
//
//  Created by pangchong on 10/21/25.
//

import UIKit
import SwiftUI
import SharedAssets
import Observation
import AngelLiveCore
import AngelLiveDiagnosticsUI
import AngelLiveDependencies
import JXSegmentedView

class RoomListViewController: UIViewController {

    // MARK: - Properties

    private weak var viewModel: PlatformDetailViewModel?
    private let mainCategoryIndex: Int
    private let subCategoryIndex: Int
    private let navigationState: LiveRoomNavigationState?
    private let namespace: Namespace.ID?
    private weak var favoriteModel: AppFavoriteModel?
    private let pluginAvailability: PluginAvailabilityService?
    private var rooms: [LiveModel] = []
    private let usesStaticRooms: Bool
    private let canLoadMoreStaticRooms: (() -> Bool)?
    private let onLoadMoreStaticRooms: (() async -> [LiveModel])?
    private var onSelectRoom: ((LiveModel) -> Void)?
    private let emptyTitle: String
    private let emptyMessage: String
    private let emptySymbolName: String
    /// 由 SwiftUI wrapper(经 PlatformDetailVC / SubCategoryVC)透传过来,用来弹 swiftui-toasts 的 toast。
    var toastPresenter: ((ToastValue) -> Void)?

    private lazy var collectionView: UICollectionView = {
        let cv = UICollectionView(frame: .zero, collectionViewLayout: RoomListFlowLayout())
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
        cv.refreshControl = usesStaticRooms ? nil : refreshControl
        cv.translatesAutoresizingMaskIntoConstraints = false
        // iOS UIScrollView 默认 delaysContentTouches=true 会让 SwiftUI Button 的 gesture 卡 150ms,
        // 在 UIHostingController-in-cell 这种场景下会导致 tap 经常被吞。macOS Catalyst 不存在这个机制,所以那边都正常。
        cv.delaysContentTouches = false
        cv.panGestureRecognizer.delaysTouchesBegan = false
        // 关键修复:内容不足时强制可垂直滚,锁定 gesture 优先级。
        // 否则当 contentSize.height <= bounds.height,JX 外层横向 pan 会把内层 tap 吞掉(场次少时点不动的根因)。
        cv.alwaysBounceVertical = true
        return cv
    }()

    private lazy var refreshControl: UIRefreshControl = {
        let rc = UIRefreshControl()
        rc.tintColor = .clear
        rc.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        return rc
    }()
    private let haloDecoration = AngelHaloRefreshControlDecoration()
    private var refreshTask: Task<Void, Never>?

    private var errorHostingController: UIHostingController<AnyView>?
    private var emptyHostingController: UIHostingController<AnyView>?
    private var skeletonHostingController: UIHostingController<RoomListSkeletonGrid>?
    private var displayedLoadingMore = false
    private var displayedEmptyRetrying: Bool?
    private var displayedErrorSignature: String?
    private var isLoadingMore = false
    private var isLoadingMoreStaticRooms = false
    private lazy var profile = OnDemandListProfile.profile(for: viewModel.map {
        PlatformHostBehavior.presentationKind(for: $0.platform.liveType)
    } ?? .live)
    private lazy var gridLayout = LiveRoomGridLayout(collectionView: collectionView, usesPosters: profile.kind.usesPosterPresentation)

    // MARK: - Initialization

    init(
        viewModel: PlatformDetailViewModel,
        mainCategoryIndex: Int,
        subCategoryIndex: Int,
        navigationState: LiveRoomNavigationState,
        namespace: Namespace.ID,
        favoriteModel: AppFavoriteModel? = nil,
        pluginAvailability: PluginAvailabilityService
    ) {
        self.viewModel = viewModel
        self.mainCategoryIndex = mainCategoryIndex
        self.subCategoryIndex = subCategoryIndex
        self.navigationState = navigationState
        self.namespace = namespace
        self.favoriteModel = favoriteModel
        self.pluginAvailability = pluginAvailability
        self.usesStaticRooms = false
        self.canLoadMoreStaticRooms = nil
        self.onLoadMoreStaticRooms = nil
        self.emptyTitle = "暂无直播间"
        self.emptyMessage = "当前分区暂时没有可显示的直播间。"
        self.emptySymbolName = "tv"
        super.init(nibName: nil, bundle: nil)
    }

    init(
        rooms: [LiveModel],
        emptyTitle: String,
        emptyMessage: String,
        emptySymbolName: String,
        favoriteModel: AppFavoriteModel?,
        canLoadMore: (() -> Bool)? = nil,
        onLoadMore: (() async -> [LiveModel])? = nil,
        onSelectRoom: @escaping (LiveModel) -> Void
    ) {
        self.viewModel = nil
        self.mainCategoryIndex = 0
        self.subCategoryIndex = 0
        self.navigationState = nil
        self.namespace = nil
        self.favoriteModel = favoriteModel
        self.pluginAvailability = nil
        self.rooms = rooms
        self.usesStaticRooms = true
        self.canLoadMoreStaticRooms = canLoadMore
        self.onLoadMoreStaticRooms = onLoadMore
        self.onSelectRoom = onSelectRoom
        self.emptyTitle = emptyTitle
        self.emptyMessage = emptyMessage
        self.emptySymbolName = emptySymbolName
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
        observeRoomState()
        loadData()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        view.setNeedsLayout()
        if !usesStaticRooms {
            haloDecoration.isActiveOnScreen = true
            if profile.kind.usesPosterPresentation {
                collectionView.reconfigureItems(at: collectionView.indexPathsForVisibleItems)
            }
            collectionView.preferCategoryNavigationGestures(in: navigationController)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if !usesStaticRooms {
            haloDecoration.isActiveOnScreen = false
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if gridLayout.updateIfNeeded(), skeletonHostingController != nil {
            showSkeleton()
        }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)

        coordinator.animate(alongsideTransition: { [weak self] _ in
            self?.collectionView.collectionViewLayout.invalidateLayout()
        }, completion: { [weak self] _ in
            self?.refreshLayoutForCurrentBounds()
        })
    }

    // MARK: - Setup

    private func setupUI() {
        view.backgroundColor = usesStaticRooms ? .clear : UIColor(AppConstants.Colors.primaryBackground)
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        if !usesStaticRooms {
            haloDecoration.themeAccentProvider = { AngelHaloThemeAccent.current() }
            haloDecoration.attach(to: refreshControl, in: collectionView, isRefreshing: false)
        }
    }

    isolated deinit {
        haloDecoration.detach()
    }

    // MARK: - Data Loading

    private func loadData() {
        if usesStaticRooms {
            updateStaticViewState()
            return
        }

        updateRooms()
    }

    private func observeRoomState() {
        guard !usesStaticRooms, let viewModel else { return }
        withObservationTracking {
            _ = viewModel.rooms(
                mainCategoryIndex: mainCategoryIndex,
                subCategoryIndex: subCategoryIndex
            )
            _ = viewModel.roomError(
                mainCategoryIndex: mainCategoryIndex,
                subCategoryIndex: subCategoryIndex
            )
            _ = viewModel.isLoadingRooms(
                mainCategoryIndex: mainCategoryIndex,
                subCategoryIndex: subCategoryIndex
            )
            _ = viewModel.isLoadingMoreRooms(
                mainCategoryIndex: mainCategoryIndex,
                subCategoryIndex: subCategoryIndex
            )
            _ = viewModel.roomListPhase(
                mainCategoryIndex: mainCategoryIndex,
                subCategoryIndex: subCategoryIndex
            )
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateRooms()
                self.observeRoomState()
            }
        }
    }

    @objc private func handleRefresh() {
        guard let viewModel = viewModel else {
            refreshControl.endRefreshing()
            return
        }
        guard refreshTask == nil else { return }

        haloDecoration.update(isRefreshing: true)
        refreshTask = Task { @MainActor in
            defer {
                refreshControl.endRefreshing()
                refreshTask = nil
            }
            await AngelHaloRefreshPacing.run(
                scrollViewIDProvider: { [weak self] in self?.haloDecoration.pacingScrollViewID },
                onWillComplete: { [weak self] outcome in
                    self?.haloDecoration.notifyRefreshFinished(outcome: outcome, hasNewlyLiveRooms: false)
                },
                operation: { [weak self] in
                    guard let self else { return .failure }
                    await viewModel.loadRoomList(
                        mainCategoryIndex: self.mainCategoryIndex,
                        subCategoryIndex: self.subCategoryIndex,
                        force: true
                    )
                    self.updateRooms()
                    let phase = viewModel.roomListPhase(
                        mainCategoryIndex: self.mainCategoryIndex,
                        subCategoryIndex: self.subCategoryIndex
                    )
                    let hasError = phase == .failure
                        || viewModel.roomError(
                            mainCategoryIndex: self.mainCategoryIndex,
                            subCategoryIndex: self.subCategoryIndex
                        ) != nil
                    return hasError ? .failure : .success
                }
            )
            if Task.isCancelled {
                haloDecoration.update(isRefreshing: false, hasNewlyLiveRooms: false)
            }
        }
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

    func updateRooms() {
        guard !usesStaticRooms else { return }
        guard let viewModel = viewModel else { return }
        let phase = viewModel.roomListPhase(mainCategoryIndex: mainCategoryIndex, subCategoryIndex: subCategoryIndex)
        let isLoading = viewModel.isLoadingRooms(mainCategoryIndex: mainCategoryIndex, subCategoryIndex: subCategoryIndex)
        let isLoadingMore = viewModel.isLoadingMoreRooms(mainCategoryIndex: mainCategoryIndex, subCategoryIndex: subCategoryIndex)
        let isRetrying = isLoading && (phase == .empty || phase == .failure)

        switch phase {
        case .content:
            hideSkeleton()
            hideEmptyView()
            hideErrorView()
            collectionView.isHidden = false
            let nextRooms = viewModel.rooms(mainCategoryIndex: mainCategoryIndex, subCategoryIndex: subCategoryIndex)
            let contentChanged = !rooms.matchesRoomListContent(nextRooms)
            let footerChanged = isLoadingMore != displayedLoadingMore
            rooms = nextRooms
            displayedLoadingMore = isLoadingMore
            if contentChanged {
                collectionView.reloadData()
            } else if footerChanged {
                let context = UICollectionViewFlowLayoutInvalidationContext()
                context.invalidateFlowLayoutDelegateMetrics = true
                context.invalidateFlowLayoutAttributes = true
                collectionView.collectionViewLayout.invalidateLayout(with: context)
            }
        case .skeleton:
            rooms = []
            displayedLoadingMore = false
            hideEmptyView()
            hideErrorView()
            collectionView.isHidden = true
            if skeletonHostingController == nil { showSkeleton() }
        case .empty:
            rooms = []
            displayedLoadingMore = false
            hideSkeleton()
            hideErrorView()
            collectionView.isHidden = true
            showPlatformEmpty(isRetrying: isRetrying)
        case .failure:
            rooms = []
            displayedLoadingMore = false
            hideSkeleton()
            hideEmptyView()
            collectionView.isHidden = true
            if let error = viewModel.roomError(mainCategoryIndex: mainCategoryIndex, subCategoryIndex: subCategoryIndex) {
                showErrorView(error: error, isRetrying: isRetrying)
            }
        }
    }

    func updateStaticRooms(_ rooms: [LiveModel]) {
        guard usesStaticRooms else { return }
        guard !self.rooms.matchesRoomListContent(rooms) else { return }
        self.rooms = rooms
        updateStaticViewState()
    }

    func refreshLayoutForCurrentBounds() {
        if collectionView.bounds.size != view.bounds.size {
            view.setNeedsLayout()
            view.layoutIfNeeded()
        }
        // JX can attach a populated page without registering any visible cells.
        // Keep its tap recovery, skipping the forced pass for a settled grid.
        guard !collectionView.isHidden, !rooms.isEmpty, gridLayout.metrics.itemWidth > 0,
              collectionView.visibleCells.isEmpty else { return }
        collectionView.collectionViewLayout.invalidateLayout()
        collectionView.setNeedsLayout()
        collectionView.layoutIfNeeded()
    }

    private func updateStaticViewState() {
        hideErrorView()
        hideEmptyView()

        guard rooms.isEmpty else {
            collectionView.isHidden = false
            collectionView.reloadData()
            return
        }

        collectionView.isHidden = true
        let emptyView = AnyView(
            AppEmptyStateView(
                sfSymbol: emptySymbolName, tone: .neutral, surface: .page, title: emptyTitle, message: emptyMessage
            )
        )
        let hostingController = UIHostingController(rootView: AnyView(emptyView.arcLoadingStyle()))
        hostingController.view.backgroundColor = .clear
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false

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

    private func hideEmptyView() {
        displayedEmptyRetrying = nil
        guard let emptyHostingController else { return }
        emptyHostingController.willMove(toParent: nil)
        emptyHostingController.view.removeFromSuperview()
        emptyHostingController.removeFromParent()
        self.emptyHostingController = nil
    }

    private func showPlatformEmpty(isRetrying: Bool) {
        let root = AnyView(platformEmptyContent(isRetrying: isRetrying).arcLoadingStyle())
        if let emptyHostingController {
            if displayedEmptyRetrying != isRetrying {
                emptyHostingController.rootView = root
                displayedEmptyRetrying = isRetrying
            }
            return
        }
        let hostingController = UIHostingController(rootView: root)
        hostingController.view.backgroundColor = .clear
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false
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
        displayedEmptyRetrying = isRetrying
    }

    private func platformEmptyContent(isRetrying: Bool) -> some View {
        let direct = viewModel.map { DirectStreamPlatformIdentity.isDirectStream($0.platform.liveType) } ?? false
        return AppEmptyStateView(
            icon: direct ? .link : (profile.kind.isOnDemand ? .film : .tv), tone: .neutral, surface: .page,
            title: direct ? "暂无直链" : profile.emptyTitle,
            message: direct ? "添加直链后，即可在这里播放。" : profile.emptyMessage
        ) {
            Button {
                guard !isRetrying else { return }
                self.retryCurrentCategory()
            } label: {
                Group {
                    if isRetrying {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("重试")
                    }
                }
                .frame(minWidth: 128, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
        }
    }

    private func showSkeleton() {
        let grid = gridLayout.metrics.skeletonGrid(compatibleWith: collectionView.traitCollection)
        if let skeletonHostingController {
            skeletonHostingController.rootView = grid
            return
        }
        let hostingController = UIHostingController(rootView: grid)
        hostingController.view.backgroundColor = UIColor(AppConstants.Colors.primaryBackground)
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(hostingController)
        view.addSubview(hostingController.view)
        NSLayoutConstraint.activate([
            hostingController.view.topAnchor.constraint(equalTo: view.topAnchor),
            hostingController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hostingController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hostingController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        hostingController.didMove(toParent: self)
        skeletonHostingController = hostingController
    }

    private func hideSkeleton() {
        guard let skeletonHostingController else { return }
        skeletonHostingController.willMove(toParent: nil)
        skeletonHostingController.view.removeFromSuperview()
        skeletonHostingController.removeFromParent()
        self.skeletonHostingController = nil
    }

    private func retryCurrentCategory() {
        guard let viewModel else { return }
        Task { @MainActor in
            await viewModel.loadRoomList(
                mainCategoryIndex: mainCategoryIndex,
                subCategoryIndex: subCategoryIndex
            )
            updateRooms()
        }
    }

    // MARK: - Error Handling

    private func showErrorView(error: Error, isRetrying: Bool) {
        let signature = "\(error.liveParseMessage)|\(isRetrying)|\(error.showsLoginAction)"
        let root = AnyView(
            makeErrorView(error: error, isRetrying: isRetrying)
                .supportDiagnosticsEnabled()
                .arcLoadingStyle()
                .appWindowContext()
        )
        if let errorHostingController {
            if displayedErrorSignature != signature {
                errorHostingController.rootView = root
                displayedErrorSignature = signature
            }
            collectionView.isHidden = true
            return
        }

        let hostingController = UIHostingController(rootView: root)
        hostingController.view.backgroundColor = UIColor(AppConstants.Colors.primaryBackground)
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false

        addChild(hostingController)
        view.addSubview(hostingController.view)

        NSLayoutConstraint.activate([
            hostingController.view.topAnchor.constraint(equalTo: view.topAnchor),
            hostingController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hostingController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hostingController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        hostingController.didMove(toParent: self)
        errorHostingController = hostingController
        displayedErrorSignature = signature

        // 隐藏 collectionView
        collectionView.isHidden = true
    }

    private func makeErrorView(error: Error, isRetrying: Bool) -> ErrorView {
        let authTitle: String
        if error.isAuthRequired, let liveType = viewModel?.platform.liveType {
            let platformName = LiveParseTools.getLivePlatformName(liveType)
            authTitle = "加载失败-请登录\(platformName)账号"
        } else {
            authTitle = "加载失败"
        }
        return ErrorView(
            title: authTitle,
            message: error.liveParseMessage,
            detailMessage: error.liveParseDetail,
            curlCommand: error.liveParseCurl,
            showRetry: true,
            showLoginButton: error.showsLoginAction,
            showDetailButton: error.liveParseDetail != nil && !error.liveParseDetail!.isEmpty,
            isRetrying: isRetrying,
            onRetry: { [weak self] in
                self?.retryCurrentCategory()
            },
            onLogin: error.showsLoginAction ? { [weak self] in
                self?.presentAuthenticationRecovery()
            } : nil
        )
    }

    @MainActor
    private func presentAuthenticationRecovery() {
        guard let pluginAvailability else { return }
        let pluginIDs = viewModel.flatMap { SandboxPluginCatalog.platform(for: $0.platform.liveType) }
            .map { [$0.pluginId] } ?? []
        let recoveryView = NavigationStack {
            PlatformAccountLoginView(recoveryPluginIDs: pluginIDs)
        }
        .environment(pluginAvailability)
        .arcLoadingStyle()
        let hostingController = UIHostingController(rootView: recoveryView)
        hostingController.modalPresentationStyle = .pageSheet
        present(hostingController, animated: true)
    }

    private func hideErrorView() {
        displayedErrorSignature = nil
        guard let errorHostingController = errorHostingController else { return }

        errorHostingController.willMove(toParent: nil)
        errorHostingController.view.removeFromSuperview()
        errorHostingController.removeFromParent()
        self.errorHostingController = nil

        // 显示 collectionView
        collectionView.isHidden = false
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
        let cardWidth = gridLayout.metrics.itemWidth
        if let poster = gridLayout.metrics.poster {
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
}

// MARK: - UICollectionViewDelegate

extension RoomListViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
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
    private let collectionView: UICollectionView
    private weak var containerView: UIView?
    private var appliedMetrics: LiveRoomGridMetrics?
    private var appliedCategory: UIContentSizeCategory?

    var usesPosters: Bool
    private let reloadsDataOnChange: Bool

    init(collectionView: UICollectionView, usesPosters: Bool = false, reloadsDataOnChange: Bool = true) {
        self.reloadsDataOnChange = reloadsDataOnChange
        self.collectionView = collectionView
        self.usesPosters = usesPosters
    }

    var metrics: LiveRoomGridMetrics {
        let insets = collectionView.adjustedContentInset
        let width = max(0, collectionView.bounds.width - insets.left - insets.right)
        return LiveRoomGridMetrics(containerWidth: width, traitCollection: collectionView.traitCollection, usesPosters: usesPosters)
    }

    func observeChanges(in view: UIView) {
        containerView = view
        let center = NotificationCenter.default
        for name in [Notification.Name.platformAppearanceDidChange, UIContentSizeCategory.didChangeNotification] {
            center.addObserver(self, selector: #selector(requestLayout(_:)), name: name, object: nil)
        }
        collectionView.registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self, UITraitPreferredContentSizeCategory.self]) {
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
        let layout = collectionView.collectionViewLayout
        if let flow = layout as? UICollectionViewFlowLayout {
            flow.minimumInteritemSpacing = current.interitemSpacing
            flow.minimumLineSpacing = current.lineSpacing
            flow.sectionInset = UIEdgeInsets(top: usesPosters ? CategoryBarMetrics.gridTopInset : 20,
                                            left: current.horizontalPadding, bottom: CategoryBarMetrics.gridBottomInset,
                                            right: current.horizontalPadding)
        }
        guard current.itemWidth > 0 else { return false }
        layout.invalidateLayout()
        if reloadsDataOnChange { collectionView.reloadData() }
        return true
    }
}

extension LiveRoomGridMetrics {
    func itemSize(compatibleWith traits: UITraitCollection, width: CGFloat? = nil) -> CGSize {
        if let poster { return poster.itemSize(compatibleWith: traits) }
        let width = width ?? itemWidth
        guard width > 0 else { return .zero }
        return CGSize(width: width, height: AppConstants.AspectRatio.cardHeight(width: width, traitCollection: traits))
    }

    func skeletonGrid(compatibleWith traits: UITraitCollection) -> RoomListSkeletonGrid {
        RoomListSkeletonGrid(
            posterCompact: poster?.compact,
            cardSize: itemSize(compatibleWith: traits),
            columns: columns,
            horizontalSpacing: interitemSpacing,
            verticalSpacing: lineSpacing,
            horizontalPadding: horizontalPadding
        )
    }
}

/// A resized JX page must re-query item sizes, not just rearrange cached widths.
final class RoomListFlowLayout: UICollectionViewFlowLayout {
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        collectionView?.bounds.width != newBounds.width
            || super.shouldInvalidateLayout(forBoundsChange: newBounds)
    }

    override func invalidationContext(forBoundsChange newBounds: CGRect) -> UICollectionViewLayoutInvalidationContext {
        let context = super.invalidationContext(forBoundsChange: newBounds)
        if collectionView?.bounds.width != newBounds.width,
           let flowContext = context as? UICollectionViewFlowLayoutInvalidationContext {
            flowContext.invalidateFlowLayoutDelegateMetrics = true
            flowContext.invalidateFlowLayoutAttributes = true
        }
        return context
    }
}

// MARK: - UICollectionViewDelegateFlowLayout

extension RoomListViewController: UICollectionViewDelegateFlowLayout {
    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        gridLayout.metrics.itemSize(compatibleWith: collectionView.traitCollection)
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, referenceSizeForFooterInSection section: Int) -> CGSize {
        guard !usesStaticRooms, displayedLoadingMore else { return .zero }
        return CGSize(width: collectionView.bounds.width, height: 44)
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
        if !usesStaticRooms {
            haloDecoration.isActiveOnScreen = false
        }
    }
}

private final class RoomListLoadMoreFooter: UICollectionReusableView {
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
