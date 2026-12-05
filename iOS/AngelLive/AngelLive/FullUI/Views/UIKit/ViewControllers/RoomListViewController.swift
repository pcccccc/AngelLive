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
        let layout = createLayout()
        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        FullUINavigationStyle.configure(cv)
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
        rc.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        return rc
    }()

    private var errorHostingController: UIHostingController<AnyView>?
    private var emptyHostingController: UIHostingController<AnyView>?
    private var skeletonHostingController: UIHostingController<RoomListSkeletonGrid>?
    private var displayedRoomSignature: [String] = []
    private var displayedLoadingMore = false
    private var displayedEmptyRetrying: Bool?
    private var displayedErrorSignature: String?
    private var isLoadingMore = false
    private var isLoadingMoreStaticRooms = false
    private var lastKnownCollectionWidth: CGFloat = 0
    private var lastKnownHorizontalSizeClass: UIUserInterfaceSizeClass?

    private var effectiveCollectionWidth: CGFloat {
        max(0, collectionView.bounds.width - collectionView.adjustedContentInset.left - collectionView.adjustedContentInset.right)
    }

    // MARK: - Initialization

    init(
        viewModel: PlatformDetailViewModel,
        mainCategoryIndex: Int,
        subCategoryIndex: Int,
        navigationState: LiveRoomNavigationState? = nil,
        namespace: Namespace.ID? = nil,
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
        observeRoomState()
        loadData()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !usesStaticRooms {
            collectionView.preferCategoryNavigationGestures(in: navigationController)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()

        let currentWidth = effectiveCollectionWidth
        let currentHorizontalSizeClass = traitCollection.horizontalSizeClass
        if abs(currentWidth - lastKnownCollectionWidth) > 1 || currentHorizontalSizeClass != lastKnownHorizontalSizeClass {
            lastKnownCollectionWidth = currentWidth
            lastKnownHorizontalSizeClass = currentHorizontalSizeClass
            collectionView.collectionViewLayout.invalidateLayout()
            if skeletonHostingController != nil {
                showSkeleton()
            }
        }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)

        coordinator.animate(alongsideTransition: { [weak self] _ in
            self?.collectionView.collectionViewLayout.invalidateLayout()
        }, completion: { [weak self] _ in
            self?.collectionView.reloadData()
            self?.collectionView.layoutIfNeeded()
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
    }

    private func createLayout() -> UICollectionViewLayout {
        let layout = RoomListFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumInteritemSpacing = 15
        layout.minimumLineSpacing = 24
        layout.sectionInset = UIEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        return layout
    }

    private func calculateItemSize(for width: CGFloat) -> CGSize {
        guard let flowLayout = collectionView.collectionViewLayout as? UICollectionViewFlowLayout else {
            return .zero
        }

        var columns: CGFloat = traitCollection.horizontalSizeClass == .regular ? 3 : 2
        let horizontalSpacing = flowLayout.minimumInteritemSpacing
        let insets = flowLayout.sectionInset

        let availableWidth = max(0, width - insets.left - insets.right)

        while columns > 1 {
            let totalSpacing = horizontalSpacing * (columns - 1)
            let remainingWidth = availableWidth - totalSpacing
            if remainingWidth > 0 {
                break
            }
            columns -= 1
        }

        columns = max(1, columns)

        let totalSpacing = horizontalSpacing * max(0, columns - 1)
        let itemWidth = (availableWidth - totalSpacing) / columns
        let normalizedItemWidth = max(0, itemWidth)

        guard normalizedItemWidth > 0 else {
            return .zero
        }

        let itemHeight = normalizedItemWidth / AppConstants.AspectRatio.card(width: normalizedItemWidth)

        return CGSize(width: normalizedItemWidth, height: itemHeight)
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

        Task { @MainActor in
            await viewModel.loadRoomList(
                mainCategoryIndex: mainCategoryIndex,
                subCategoryIndex: subCategoryIndex
            )

            updateRooms()
            refreshControl.endRefreshing()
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
            let signature = nextRooms.map { "\($0.id)|\($0.roomTitle)|\($0.roomCover)" }
            let contentChanged = signature != displayedRoomSignature || isLoadingMore != displayedLoadingMore
            rooms = nextRooms
            displayedRoomSignature = signature
            displayedLoadingMore = isLoadingMore
            guard contentChanged else { return }
            collectionView.reloadData()
            collectionView.layoutIfNeeded()
        case .skeleton:
            rooms = []
            displayedRoomSignature = []
            displayedLoadingMore = false
            hideEmptyView()
            hideErrorView()
            collectionView.isHidden = true
            showSkeleton()
        case .empty:
            rooms = []
            displayedRoomSignature = []
            displayedLoadingMore = false
            hideSkeleton()
            hideErrorView()
            collectionView.isHidden = true
            showPlatformEmpty(isRetrying: isRetrying)
        case .failure:
            rooms = []
            displayedRoomSignature = []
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
        guard self.rooms != rooms else { return }
        self.rooms = rooms
        updateStaticViewState()
    }

    func refreshLayoutForCurrentBounds() {
        view.setNeedsLayout()
        view.layoutIfNeeded()

        let currentWidth = effectiveCollectionWidth
        guard currentWidth > 0 else { return }
        lastKnownCollectionWidth = currentWidth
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
            collectionView.layoutIfNeeded()
            return
        }

        collectionView.isHidden = true
        let emptyView = AnyView(
            FullUIEmptyStateView(
                sfSymbol: emptySymbolName, tone: .neutral, surface: .page, title: emptyTitle, message: emptyMessage
            )
        )
        let hostingController = UIHostingController(rootView: AnyView(emptyView.fullUIArcLoadingStyle()))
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
        let root = AnyView(platformEmptyContent(isRetrying: isRetrying).fullUIArcLoadingStyle())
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
        FullUIEmptyStateView(
            icon: .tv, tone: .neutral, surface: .page, title: "暂无直播", message: "换个分类看看，或稍后再试"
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
        let metrics = gridMetrics()
        let grid = RoomListSkeletonGrid(
            cardSize: metrics.itemSize,
            columns: metrics.columns,
            horizontalSpacing: metrics.horizontalSpacing,
            verticalSpacing: metrics.verticalSpacing,
            horizontalPadding: metrics.horizontalPadding
        )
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

    private func gridMetrics() -> (columns: Int, itemSize: CGSize, horizontalSpacing: CGFloat, verticalSpacing: CGFloat, horizontalPadding: CGFloat) {
        let flowLayout = collectionView.collectionViewLayout as? UICollectionViewFlowLayout
        let horizontalSpacing = flowLayout?.minimumInteritemSpacing ?? 15
        let verticalSpacing = flowLayout?.minimumLineSpacing ?? 24
        let insets = flowLayout?.sectionInset ?? UIEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        var columns = traitCollection.horizontalSizeClass == .regular ? 3 : 2
        let availableWidth = max(0, effectiveCollectionWidth - insets.left - insets.right)
        while columns > 1 {
            let totalSpacing = horizontalSpacing * CGFloat(columns - 1)
            if availableWidth - totalSpacing > 0 { break }
            columns -= 1
        }
        columns = max(columns, 1)
        let itemSize = calculateItemSize(for: effectiveCollectionWidth)
        return (columns, itemSize, horizontalSpacing, verticalSpacing, insets.left)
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
                .fullUIArcLoadingStyle()
                .fullUIWindowContext()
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
        .fullUIArcLoadingStyle()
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
        if usesStaticRooms {
            cell.configureForSelection(with: room, favoriteModel: favoriteModel, liveCheckMode: .none)
        } else if let navigationState, let namespace {
            cell.configure(with: room, favoriteModel: favoriteModel, navigationState: navigationState, namespace: namespace, liveCheckMode: .none)
        } else {
            cell.configure(with: room, favoriteModel: favoriteModel, liveCheckMode: .none)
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

    /// 长按弹"收藏 / 取消收藏"菜单(UICollectionView 接管,因为 cell-based 路径下
    /// hostingView 关掉了 isUserInteractionEnabled,SwiftUI .contextMenu 收不到事件)。
    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let favoriteModel else { return nil }
        let currentRooms = rooms
        guard indexPath.item < currentRooms.count else { return nil }
        let room = currentRooms[indexPath.item]

        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let isFavorited = Self.isFavorited(room: room, in: favoriteModel)
            let action: UIAction
            if isFavorited {
                action = UIAction(
                    title: "取消收藏",
                    image: UIImage(systemName: "heart.slash.fill"),
                    attributes: .destructive
                ) { [weak self] _ in
                    let toastPresenter = self?.toastPresenter
                    Task { @MainActor in
                        do {
                            try await favoriteModel.removeFavoriteRoom(room: room)
                            toastPresenter?(ToastValue(
                                icon: Image(systemName: "heart.slash.fill"),
                                message: "已取消收藏"
                            ))
                        } catch {
                            let detail = FavoriteService.formatErrorCode(error: error)
                            toastPresenter?(ToastValue(
                                icon: Image(systemName: "xmark.circle.fill"),
                                message: "取消收藏失败:\(detail)"
                            ))
                            Logger.warning("取消收藏失败: \(error)", category: .favorite)
                        }
                    }
                }
            } else {
                action = UIAction(
                    title: "收藏",
                    image: UIImage(systemName: "heart.fill")
                ) { [weak self] _ in
                    let toastPresenter = self?.toastPresenter
                    Task { @MainActor in
                        do {
                            try await favoriteModel.addFavorite(room: room)
                            toastPresenter?(ToastValue(
                                icon: Image(systemName: "heart.fill"),
                                message: "收藏成功"
                            ))
                        } catch {
                            let detail = FavoriteService.formatErrorCode(error: error)
                            toastPresenter?(ToastValue(
                                icon: Image(systemName: "xmark.circle.fill"),
                                message: "收藏失败:\(detail)"
                            ))
                            Logger.warning("收藏失败: \(error)", category: .favorite)
                        }
                    }
                }
            }
            return UIMenu(title: "", children: [action])
        }
    }

    /// 与 LiveRoomCard.isFavorited 同源:优先按 (liveType, userId) 匹配,空 userId 退回 roomId。
    private static func isFavorited(room: LiveModel, in favoriteModel: AppFavoriteModel) -> Bool {
        favoriteModel.roomList.contains { item in
            if !room.userId.isEmpty, !item.userId.isEmpty {
                return item.liveType == room.liveType && item.userId == room.userId
            }
            return item.liveType == room.liveType && item.roomId == room.roomId
        }
    }
}

/// A resized JX page must re-query item sizes, not just rearrange cached widths.
private final class RoomListFlowLayout: UICollectionViewFlowLayout {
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
        return calculateItemSize(for: effectiveCollectionWidth)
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
        refreshLayoutForCurrentBounds()
    }

    func listDidAppear() {
        refreshLayoutForCurrentBounds()
        guard !usesStaticRooms, let viewModel else { return }
        Task { @MainActor in
            await viewModel.activateCategory(
                mainCategoryIndex: mainCategoryIndex,
                subCategoryIndex: subCategoryIndex
            )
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
                .fullUIArcLoadingStyle()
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
