import AngelLiveCore
import SharedAssets
import SwiftUI
import UIKit

enum HomeNavigationMetrics {
    static let barHeight: CGFloat = 44
    /// The stack contributes 28 points between the hero and its first rail.
    /// Pull back 20 so the title groups remain distinct without leaving a
    /// large empty band below the banner.
    static let heroSectionSpacingAdjustment: CGFloat = -20
}

/// Reports the enclosing scroll view's travel without going through
/// `GeometryProxy`. A proxy measured next to `ignoresSafeArea` anchors to the
/// pre-expansion layout frame, so its resting value silently carries the top
/// safe-area inset; `contentOffset` relative to `adjustedContentInset` is
/// exact and stays correct when the refresh control changes the inset mid
/// gesture.
struct HomeScrollOffsetProbe: UIViewRepresentable {
    let onChange: (CGFloat, CGFloat) -> Void

    func makeUIView(context: Context) -> HomeScrollOffsetProbeView {
        HomeScrollOffsetProbeView(onChange: onChange)
    }

    func updateUIView(_ uiView: HomeScrollOffsetProbeView, context: Context) {
        uiView.onChange = onChange
    }
}

final class HomeScrollOffsetProbeView: UIView {
    var onChange: (CGFloat, CGFloat) -> Void

    private weak var observedScrollView: UIScrollView?
    private var offsetObservation: NSKeyValueObservation?
    private var insetObservation: NSKeyValueObservation?

    init(onChange: @escaping (CGFloat, CGFloat) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else {
            stopObserving()
            return
        }
        startObserving()
    }

    private func startObserving() {
        guard let scrollView = enclosingScrollView(), scrollView !== observedScrollView else {
            return
        }

        stopObserving()
        observedScrollView = scrollView

        offsetObservation = scrollView.observe(
            \.contentOffset,
            options: [.initial, .new]
        ) { [weak self] scrollView, _ in
            MainActor.assumeIsolated {
                self?.report(for: scrollView)
            }
        }

        insetObservation = scrollView.observe(
            \.adjustedContentInset,
            options: [.new]
        ) { [weak self] scrollView, _ in
            MainActor.assumeIsolated {
                self?.report(for: scrollView)
            }
        }
    }

    private func stopObserving() {
        offsetObservation = nil
        insetObservation = nil
        observedScrollView = nil
    }

    private func report(for scrollView: UIScrollView) {
        // safeAreaInsets.top 始终为导航栏/安全区高度且不含 UIRefreshControl 的 60pt 悬停 inset：
        // - scrollOffset 相对基准 inset 计算，避免 loading 中微上滑就提前触发 `"首页"` inline 标题与光环叠字；
        // - pullDistance 使 Hero 在下拉、悬停刷新、平滑回弹全程始终无缝贴顶，绝不暴露纯白/纯黑断层。
        let scrollOffset = scrollView.contentOffset.y + scrollView.safeAreaInsets.top
        let pullDistance = max(0, -scrollView.contentOffset.y - scrollView.safeAreaInsets.top)
        onChange(scrollOffset, pullDistance)
    }

    private func enclosingScrollView() -> UIScrollView? {
        var candidate = superview
        while let view = candidate {
            if let scrollView = view as? UIScrollView {
                return scrollView
            }
            candidate = view.superview
        }
        return nil
    }
}

@MainActor
@Observable
final class HomeNavigationModel {
    /// 非观察式下拉刷新桥接器：消除刷新开始/结束瞬间触发首页 SwiftUI 整树重算。
    @ObservationIgnored let pullRefreshBridge = AngelHaloRefreshBridge()
    private(set) var showsNavigationTitle = false
    /// 首页顶部下拉及悬停刷新的无缝弹性拉距（pt），用于 Hero 视觉贴顶延伸，绝不改 cardHeight 避免回弹抖动。
    private(set) var overscrollPull: CGFloat = 0

    func updateScrollMetrics(scrollOffset offset: CGFloat, pullDistance: CGFloat) {
        if showsNavigationTitle && offset < 0.5 {
            showsNavigationTitle = false
        } else if !showsNavigationTitle && offset > 2 {
            showsNavigationTitle = true
        }
        let clampedPull = min(max(0, pullDistance), 260)
        if abs(overscrollPull - clampedPull) > 0.25 {
            overscrollPull = clampedPull
        }
    }
}

struct HomeAfterFavoritesPadding: ViewModifier {
    @Environment(AppFavoriteModel.self) private var favoriteModel
    let whenEmpty: CGFloat

    func body(content: Content) -> some View {
        content.padding(.top, favoriteModel.liveRoomList.isEmpty ? whenEmpty : 0)
    }
}

struct HomeCompactHeader: View {
    @Environment(\.homePageMargin) private var pageMargin

    var body: some View {
        HStack {
            // Keep the original header spacing when there is no banner.
            Color.clear
                .frame(height: HomeNavigationMetrics.barHeight)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, AppConstants.Spacing.sm)
        .padding(.horizontal, pageMargin)
        .padding(.bottom, AppConstants.Spacing.md)
        .background(AppConstants.Colors.primaryBackground)
        .accessibilityElement(children: .combine)
    }
}

struct HomeCardButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(
                reduceMotion ? nil : .snappy(duration: 0.18),
                value: configuration.isPressed
            )
    }
}

typealias HomeCategoryRoute = PluginHomeCategoryRoute

struct HomeCategoryView: View {
    private var posterEnvironment = PosterGridEnvironment()
    let route: HomeCategoryRoute
    let namespace: Namespace.ID
    @State private var navigationState = LiveRoomNavigationState()
    @State private var model: PluginHomeCategoryModel
    @State private var pullRefreshBridge = AngelHaloRefreshBridge()

    init(
        route: HomeCategoryRoute,
        namespace: Namespace.ID
    ) {
        self.route = route
        self.namespace = namespace
        model = PluginHomeCategoryModel(route: route)
    }

    var body: some View {
        GeometryReader { geometry in
            roomList(containerWidth: geometry.size.width)
        }
        .background(AppConstants.Colors.groupedBackground)
        .navigationTitle(route.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .tabBarHidden()
        .task {
            guard model.rooms.isEmpty else { return }
            await model.load(refresh: true)
        }
        .roomPlayerPushDestination(navigationState) { route in
            playerDestination(route)
        }
        .roomPlayerZoomCover(navigationState, namespace: namespace) { route in
            playerDestination(route)
        }
    }

    @ViewBuilder
    private func playerDestination(_ route: RoomPlayerRoute) -> some View {
        DetailPlayerView(route)
        .roomEntryTransition(route.animation)
        .tabBarHidden()
    }

    private func roomList(containerWidth: CGFloat) -> some View {
        let poster = route.presentation.kind.usesPosterPresentation ? posterEnvironment.metrics(in: containerWidth) : nil
        let pageMargin = PosterGridMetrics.pageMargin(for: containerWidth)
        let availableWidth = max(1, containerWidth - pageMargin * 2)
        let columnCount = max(1, Int((availableWidth + AppConstants.Spacing.lg) / (154 + AppConstants.Spacing.lg)))
        let totalSpacing = AppConstants.Spacing.lg * CGFloat(columnCount - 1)
        let cardWidth = min(280, (availableWidth - totalSpacing) / CGFloat(columnCount))

        return ScrollView {
            LazyVGrid(
                // 列数和卡片共用同一份容器尺寸，避免网格与卡片各自计算列宽后互相溢出。
                columns: poster?.gridItems ?? Array(
                    repeating: GridItem(.fixed(cardWidth), spacing: AppConstants.Spacing.lg, alignment: .top),
                    count: columnCount
                ),
                spacing: poster?.lineSpacing ?? AppConstants.Spacing.xl
            ) {
                if let poster, model.isLoading && model.rooms.isEmpty {
                    ForEach(0..<(poster.columns * 2), id: \.self) { _ in
                        PosterCardSkeleton(compact: poster.compact).safeShimmering()
                    }
                }
                ForEach(model.rooms) { room in
                    Button {
                        navigationState.navigate(to: room, category: .init(pages: model))
                    } label: {
                        if let poster {
                            PosterCardView(room: room, compact: poster.compact, namespace: namespace)
                        } else {
                            LiveRoomCard(room: room, width: cardWidth, liveCheckMode: .none, disableTapGesture: true)
                                .environment(\.roomTransitionNamespace, namespace)
                        }
                    }
                    .buttonStyle(HomeCardButtonStyle())
                    .liveRoomCardContextMenu(for: room)
                    .onAppear {
                        loadMoreIfNeeded(after: room)
                    }
                }
            }
            .padding(.horizontal, pageMargin)
            .padding(.vertical, AppConstants.Spacing.xl)
            .background {
                AngelHaloRefreshIndicator(bridge: pullRefreshBridge)
                    .frame(width: 0, height: 0)
            }

            if model.isLoading && (poster == nil || !model.rooms.isEmpty) {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(AppConstants.Spacing.xl)
            } else if model.rooms.isEmpty && !model.isLoading {
                AppEmptyStateView(
                    icon: .tv, tone: .neutral, surface: .page, title: route.presentation.emptyTitle,
                    message: model.errorMessage ?? String(localized: "当前分类暂时没有可显示的内容。")
                )
                .padding(.vertical, 60)
            }
        }
        .refreshable {
            guard !pullRefreshBridge.isRefreshing else { return }
            pullRefreshBridge.beginRefreshing()
            defer {
                pullRefreshBridge.endRefreshing()
            }
            await AngelHaloRefreshPacing.run(
                scrollViewIDProvider: { pullRefreshBridge.scrollViewID },
                onWillComplete: { outcome in
                    pullRefreshBridge.willComplete(outcome: outcome)
                },
                operation: {
                    await model.load(refresh: true)
                    return model.errorMessage == nil ? .success : .failure
                }
            )
        }
    }

    private func loadMoreIfNeeded(after room: LiveModel) {
        guard room.id == model.rooms.last?.id else { return }
        Task { await model.loadMore() }
    }
}
