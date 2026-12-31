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

class RoomListViewController: UIViewController {

    // MARK: - Properties

    private(set) weak var viewModel: PlatformDetailViewModel?
    let mainCategoryIndex: Int
    let subCategoryIndex: Int
    let navigationState: LiveRoomNavigationState?
    let namespace: Namespace.ID?
    private(set) weak var favoriteModel: AppFavoriteModel?
    private let pluginAvailability: PluginAvailabilityService?
    private(set) var rooms: [LiveModel] = []
    let usesStaticRooms: Bool
    let canLoadMoreStaticRooms: (() -> Bool)?
    let onLoadMoreStaticRooms: (() async -> [LiveModel])?
    private(set) var onSelectRoom: ((LiveModel) -> Void)?
    private let emptyTitle: String
    private let emptyMessage: String
    private let emptySymbolName: String
    /// 由 SwiftUI wrapper(经 PlatformDetailVC / SubCategoryVC)透传过来,用来弹 swiftui-toasts 的 toast。
    var toastPresenter: ((ToastValue) -> Void)?

    private lazy var collectionView: UICollectionView = {
        let layout = LiveRoomGridLayout.listLayout(usesPosters: profile.kind.usesPosterPresentation) { [weak self] in
            guard let self else { return false }
            return !usesStaticRooms && displayedLoadingMore
        }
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
    let haloDecoration = AngelHaloRefreshControlDecoration()
    private var refreshTask: Task<Void, Never>?

    private var errorHostingController: UIHostingController<AnyView>?
    private var emptyHostingController: UIHostingController<AnyView>?
    private var skeletonHostingController: UIHostingController<RoomListSkeletonGrid>?
    private var displayedLoadingMore = false
    private var displayedEmptyRetrying: Bool?
    private var displayedErrorSignature: String?
    var isLoadingMore = false
    var isLoadingMoreStaticRooms = false
    private lazy var profile = OnDemandListProfile.profile(for: viewModel.map {
        PlatformHostBehavior.presentationKind(for: $0.platform.liveType)
    } ?? .live)
    private(set) lazy var gridLayout = LiveRoomGridLayout(collectionView: collectionView, usesPosters: profile.kind.usesPosterPresentation)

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
            haloDecoration.prepareForNativeRetraction()
            refreshControl.endRefreshing()
            return
        }
        guard refreshTask == nil else { return }

        haloDecoration.update(isRefreshing: true)
        refreshTask = Task { @MainActor in
            defer {
                haloDecoration.prepareForNativeRetraction()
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
                collectionView.collectionViewLayout.invalidateLayout()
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
            Button("重试") {
                guard !isRetrying else { return }
                self.retryCurrentCategory()
            }
            .buttonStyle(AppCTAButtonStyle(.primary, isLoading: isRetrying))
            .disabled(isRetrying)
            .accessibilityIdentifier("rooms.empty.retry")
            .accessibilityLabel(isRetrying ? "正在加载" : "重试")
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
