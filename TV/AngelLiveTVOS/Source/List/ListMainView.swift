import SwiftUI
import Combine
import TipKit
import AngelLiveDependencies
import AngelLiveCore
import SharedAssets
#if DEBUG
import os
#endif

enum FocusableField: Hashable {
    case leftMenu(Int, Int)
    case mainContent(Int)
    case historyClear
    case historyKind(TVHistoryKind)
    case historyContent(String)
    case leftFavorite(Int, Int)
    case platformInfo
    case platformSearch
    case platformRefresh
    case emptyContent
    case leftTrigger
}

private struct PlatformRoomLayout {
    static let columnCount = TVFullUILayout.gridColumns
    static let spacing = TVFullUILayout.gridCardSpacing
    let cardWidth: CGFloat

    var gridWidth: CGFloat {
        CGFloat(Self.columnCount) * cardWidth + CGFloat(Self.columnCount - 1) * Self.spacing
    }

    var columns: [GridItem] {
        Array(repeating: GridItem(.fixed(cardWidth), spacing: Self.spacing), count: Self.columnCount)
    }
}

private typealias PlatformRoomMoves = PassthroughSubject<(direction: MoveCommandDirection, index: Int), Never>

struct ListMainView: View {

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.usesFullUI) private var usesFullUI
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isVisible = false
    @State private var inactiveSince: ContinuousClock.Instant?
    @State private var showsSidebarTip = false
    @State private var refreshCycle = 0
    @State private var coveredRooms: (rooms: [LiveModel], revision: Int)?
    @State private var hasSetInitialFocus: Bool = false
    @State private var pendingCategoryFocus = false
    @State private var pendingSidebarFocus: FocusableField?
    @State private var showCapabilitySheet: Bool = false
    @State private var showPlatformSearch = false
    @State private var authenticationRecovery: AuthenticationRecoveryRequest?
    @State private var hasStartedInitialLoad = false
    @State private var platformRoomMoves = PlatformRoomMoves()
    private let sidebarTip = SidebarTip()
    #if DEBUG
    private static let navigationLog = OSLog(
        subsystem: Bundle.main.bundleIdentifier ?? "AngelLiveTVOS",
        category: "RoomListNavigation"
    )
    #endif
    private let headerToGridSpacing: CGFloat = 24
    private let headerActionSpacing: CGFloat = 24

    private let platform: Platformdescription
    private var liveType: LiveType { platform.liveType }
    @State private var liveViewModel: LiveViewModel
    @FocusState var focusState: FocusableField?
    var appViewModel: AppState
    
    init(platform: Platformdescription, appViewModel: AppState) {
        self.platform = platform
        self.appViewModel = appViewModel
        let model = LiveViewModel(
            roomListType: .live,
            liveType: platform.liveType,
            appViewModel: appViewModel,
            shouldLoadData: false
        )
        model.usesCategoryRoomCache = true
        _liveViewModel = State(initialValue: model)
    }

    private func handleMoveCommand(_ direction: MoveCommandDirection, from cardIndex: Int? = nil) {
        guard !hasPresentedContent, blockingError == nil else { return }
        logNavigation("move direction=\(direction) cardIndex=\(String(describing: cardIndex)) selectedIndex=\(liveViewModel.selectedRoomListIndex)")
        cancelPendingFocus()

        // 侧栏收起重建时焦点可能暂时为空，卡片闭包仍明确提供事件来源。
        switch focusState ?? cardIndex.map({ FocusableField.mainContent($0) }) {
        case .leftMenu, .leftFavorite:
            if direction == .right {
                closeSidebar()
            }
        case .mainContent(let focusedIndex):
            let index = cardIndex ?? focusedIndex
            if direction == .left && isSidebarTriggerSource(.mainContent(index)) {
                openSidebar()
            } else if direction == .up && index < PlatformRoomLayout.columnCount {
                focusState = canSearchPlatform ? .platformSearch : .platformInfo
            }
        case .emptyContent:
            if direction == .left {
                openSidebar()
            } else if direction == .up {
                focusState = canSearchPlatform ? .platformSearch : .platformInfo
            }
        default:
            break
        }
    }

    private var hasPresentedContent: Bool {
        showCapabilitySheet || showPlatformSearch || authenticationRecovery != nil ||
            coveredRooms != nil || appViewModel.showDeepLinkPlayer
    }

    private var canRefresh: Bool {
        usesFullUI && isVisible && scenePhase == .active && !hasPresentedContent &&
            !liveViewModel.isSidebarExpanded && blockingError == nil &&
            (roomPhase == .content || roomPhase == .empty)
    }

    private func refreshRooms() {
        guard !liveViewModel.isLoading, canRefresh else { return }
        refreshCycle &+= 1
        liveViewModel.refreshDisplayedRooms()
    }

    private func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .inactive, .background:
            if inactiveSince == nil, isVisible, !hasPresentedContent { inactiveSince = .now }
        case .active:
            defer { inactiveSince = nil }
            guard let inactiveSince, inactiveSince.duration(to: .now) >= .seconds(300) else { return }
            refreshRooms()
        @unknown default:
            break
        }
    }

    private func updateFocusedPlatformRoom(_ focus: FocusableField?) {
        guard appViewModel.pluginAvailability.hasAvailablePlugins, !hasPresentedContent,
              !liveViewModel.isSidebarExpanded,
              case .mainContent(let index) = focus else { return }
        let rooms = liveViewModel.roomList
        guard rooms.indices.contains(index) else { return }
        liveViewModel.currentRoom = rooms[index]
        liveViewModel.selectedRoomListIndex = index
        if index >= rooms.count - PlatformRoomLayout.columnCount {
            liveViewModel.loadMoreDisplayedRooms()
        }
    }

    private var platformTitleView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: headerActionSpacing) {
                HStack(alignment: .firstTextBaseline, spacing: 20) {
                    Text(liveViewModel.livePlatformName.isEmpty ? platform.title : liveViewModel.livePlatformName)
                        .font(TVFullUIType.pageTitle)
                        .accessibilityAddTraits(.isHeader)
                    if let parent = liveViewModel.selectedMainListCategory, let child = liveViewModel.selectedCategory {
                        HStack(spacing: 10) {
                            Text(parent.title)
                            Text("/")
                            Text(child.title)
                        }
                        .font(TVFullUIType.cardMeta)
                        .foregroundStyle(.secondary)
                        .accessibilityElement(children: .combine)
                    }
                }
                .lineLimit(1)
                if usesFullUI {
                    Spacer(minLength: 0)
                        .overlay(alignment: .leading) {
                            if showsSidebarTip && !hidesRefreshControl {
                                // 长平台名优先占用顶栏，提示只在余量足够时显示。
                                ViewThatFits(in: .horizontal) {
                                    sidebarTip.inlineHint
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                    Color.clear.allowsHitTesting(false)
                                }
                                .transition(.opacity)
                            }
                        }
                        .animation(TVFullUIMotion.focusCrossfade(reduceMotion: reduceMotion), value: showsSidebarTip)
                    refreshIndicator
                        .opacity(hidesRefreshControl ? 0 : 1)
                } else {
                    Spacer(minLength: 0)
                }
                platformHeaderActions
            }

            if !usesFullUI {
                HStack(spacing: headerActionSpacing) {
                    Label("刷新", systemImage: "playpause")
                        .font(TVFullUIType.cardMeta)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityLabel("按遥控器播放或暂停键刷新直播列表")
                    Spacer(minLength: 0)
                        .overlay(alignment: .leading) {
                            if showsSidebarTip {
                                sidebarTip.inlineHint
                                    .transition(.opacity)
                            }
                        }
                    refreshIndicator
                }
                .opacity(hidesRefreshControl ? 0 : 1)
                .animation(TVFullUIMotion.focusCrossfade(reduceMotion: reduceMotion), value: showsSidebarTip)
            }
        }
    }

    private var hidesRefreshControl: Bool {
        liveViewModel.isSidebarExpanded || (roomPhase == .skeleton && focusState != .platformRefresh)
    }

    private var refreshIndicator: some View {
        TVFavoriteRefreshIndicator(
            isRefreshing: refreshCycle > 0 && liveViewModel.isLoading && !liveViewModel.isLoadingMoreRooms,
            refreshCycle: refreshCycle
        )
        .accessibilityLabel("正在刷新直播列表")
    }

    private var canSearchPlatform: Bool {
        appViewModel.pluginAvailability.hasAvailablePlugins && !RoomSearchKind.platformOptions(for: liveType).isEmpty
    }

    private var platformHeaderActions: some View {
        HStack(spacing: headerActionSpacing) {
            if canSearchPlatform {
                platformSearchButton
            }
            Button {
                guard !liveViewModel.isSidebarExpanded, !hasPresentedContent else { return }
                cancelPendingFocus()
                showCapabilitySheet = true
            } label: {
                headerIcon("info.circle")
            }
            .modifier(PlatformHeaderButtonModifier(isFocused: focusState == .platformInfo))
            .focused($focusState, equals: .platformInfo)
            .accessibilityLabel("查看平台能力")
            .onMoveCommand { direction in
                cancelPendingFocus()
                if direction == .left && canSearchPlatform {
                    focusState = .platformSearch
                }
            }
            if usesFullUI {
                platformRefreshButton
            }
        }
        .fixedSize()
        .focusSection()
    }

    private func headerIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(TVFullUIType.panelSection)
            .frame(width: TVFullUILayout.minControlSize, height: TVFullUILayout.minControlSize)
            .contentShape(Circle())
    }

    private var platformSearchButton: some View {
        Button {
            guard !liveViewModel.isSidebarExpanded, !hasPresentedContent else { return }
            cancelPendingFocus()
            showPlatformSearch = true
        } label: {
            headerIcon("magnifyingglass")
        }
        .modifier(PlatformHeaderButtonModifier(isFocused: focusState == .platformSearch))
        .focused($focusState, equals: .platformSearch)
        .accessibilityLabel("搜索当前平台")
        .onMoveCommand { _ in cancelPendingFocus() }
    }

    private var platformRefreshButton: some View {
        Button {
            cancelPendingFocus()
            refreshRooms()
        } label: {
            Label("刷新", systemImage: "playpause")
                .font(TVFullUIType.cardMeta)
                .padding(.horizontal, 20)
                .frame(height: TVFullUILayout.minControlSize)
        }
        .modifier(PlatformHeaderButtonModifier(isFocused: focusState == .platformRefresh))
        .focused($focusState, equals: .platformRefresh)
        .accessibilityLabel("刷新直播列表")
        .accessibilityHint("也可按遥控器播放或暂停键刷新")
        .disabled(hidesRefreshControl)
        .opacity(hidesRefreshControl ? 0 : 1)
        .onMoveCommand { direction in
            cancelPendingFocus()
            if direction == .left { focusState = .platformInfo }
        }
    }

    private var roomPhase: RoomListDisplayPhase {
        coveredRooms == nil ? liveViewModel.roomListPhase : .content
    }

    private var showsLoadMoreFooter: Bool {
        roomPhase == .content && liveViewModel.isLoadingMoreRooms
    }

    private var blockingError: Error? {
        guard coveredRooms == nil else { return nil }
        if liveViewModel.hasError, let error = liveViewModel.currentError {
            return error
        }
        return liveViewModel.displayedRoomError
    }

    private var sidebarOwnsFocus: Bool {
        switch focusState {
        case .leftMenu, .leftFavorite:
            return true
        default:
            return false
        }
    }

    private func isSidebarTriggerSource(_ focus: FocusableField?) -> Bool {
        switch focus {
        case .mainContent(let index):
            return liveViewModel.roomList.indices.contains(index) && index % PlatformRoomLayout.columnCount == 0
        case .emptyContent:
            return roomPhase == .empty
        default:
            return false
        }
    }

    private var canFocusSidebarTrigger: Bool {
        guard liveViewModel.selectedCategory != nil,
              roomPhase == .content || roomPhase == .empty,
              !liveViewModel.isSidebarExpanded || focusState == .leftTrigger,
              blockingError == nil,
              !hasPresentedContent,
              appViewModel.pluginAvailability.hasAvailablePlugins || !liveViewModel.showAlert,
              !pendingCategoryFocus,
              pendingSidebarFocus == nil else { return false }
        // 焦点移入透明按钮后，保持可聚焦直到侧栏接管，避免回调前先失焦。
        return focusState == .leftTrigger || isSidebarTriggerSource(focusState)
    }

    private var leftSidebarTrigger: some View {
        Button {
            guard canFocusSidebarTrigger else { return }
            openSidebar()
        } label: {
            Rectangle()
                .fill(Color.clear)
        }
        .frame(width: 1)
        .frame(maxHeight: .infinity)
        .opacity(0.001)
        .contentShape(Rectangle())
        .buttonStyle(.plain)
        .disabled(!canFocusSidebarTrigger)
        // 保留透明 label 外层的焦点区域，供左缘方向搜索使用。
        .focusable(canFocusSidebarTrigger)
        .focusEffectDisabled()
        .focused($focusState, equals: .leftTrigger)
        .accessibilityLabel("打开分类")
    }

    private func openSidebar() {
        guard !hasPresentedContent, blockingError == nil,
              !liveViewModel.isSidebarExpanded,
              liveViewModel.selectedCategory != nil else { return }
        logNavigation("openSidebar")
        cancelPendingFocus()
        showsSidebarTip = false
        sidebarTip.invalidate(reason: .actionPerformed)
        liveViewModel.isSidebarExpanded = true
    }

    private func selectCategory(parentIndex: Int, subIndex: Int) {
        guard liveViewModel.selectCategory(parentIndex: parentIndex, subIndex: subIndex) else { return }

        cancelPendingFocus()
        pendingCategoryFocus = true
        closeSidebar(restoreContentFocus: false)
    }

    private func cancelPendingFocus() {
        pendingCategoryFocus = false
        pendingSidebarFocus = nil
        hasSetInitialFocus = true
    }

    private var focusAfterSidebarClose: FocusableField {
        switch roomPhase {
        case .content:
            let selectedIndex = liveViewModel.selectedRoomListIndex
            let validIndex = liveViewModel.roomList.indices.contains(selectedIndex) ? selectedIndex : 0
            return .mainContent(validIndex)
        case .empty:
            return .emptyContent
        case .skeleton, .failure:
            return .platformInfo
        }
    }

    private func closeSidebar(restoreContentFocus: Bool = true) {
        logNavigation("closeSidebar target=\(focusAfterSidebarClose)")
        pendingSidebarFocus = restoreContentFocus ? focusAfterSidebarClose : nil
        liveViewModel.isSidebarExpanded = false
    }

    private func handleBackCommand() {
        guard !hasPresentedContent else { return }
        cancelPendingFocus()
        if blockingError == nil && liveViewModel.isSidebarExpanded {
            closeSidebar()
        } else if showsSidebarTip && blockingError == nil {
            showsSidebarTip = false
        } else {
            logNavigation("dismissList")
            dismiss()
        }
    }

    private var canShowSidebarTip: Bool {
        canRefresh && !liveViewModel.isLoading && liveViewModel.selectedCategory != nil &&
            !pendingCategoryFocus && pendingSidebarFocus == nil && hasSetInitialFocus
    }

    private func presentSidebarTipWhenReady() async {
        guard canShowSidebarTip else {
            showsSidebarTip = false
            return
        }
        do {
            try await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, canShowSidebarTip, sidebarTip.shouldDisplay else { return }
            showsSidebarTip = true
            try await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            showsSidebarTip = false
        } catch {
            // 进入其他页面或切换分类会取消当前展示周期。
            return
        }
    }

    private func logNavigation(_ event: String) {
        let message = "RoomListNavigation \(event) model=\(ObjectIdentifier(liveViewModel)) focus=\(String(describing: focusState)) expanded=\(liveViewModel.isSidebarExpanded) loading=\(liveViewModel.isLoading) pendingCategory=\(pendingCategoryFocus) roomCount=\(liveViewModel.roomList.count) triggerEnabled=\(canFocusSidebarTrigger)"
        Logger.debug(message, category: .ui)
        #if DEBUG
        // 保留非调试器启动后的返回记录，避免设备会话结束时丢失现场。
        os_log("%{public}@", log: Self.navigationLog, type: .default, message)
        #endif
    }

    private var pendingFocusTarget: FocusableField? {
        guard roomPhase != .skeleton,
              roomPhase != .failure,
              blockingError == nil,
              !hasPresentedContent,
              !liveViewModel.isSidebarExpanded else {
            return nil
        }

        if pendingCategoryFocus {
            return roomPhase == .empty ? .emptyContent : .mainContent(0)
        }

        guard !hasSetInitialFocus else { return nil }
        return roomPhase == .empty ? .emptyContent : .mainContent(0)
    }

    @ViewBuilder private var emptyStateView: some View {
        if appViewModel.pluginAvailability.hasAvailablePlugins {
            FullUIEmptyStateView(
                icon: .videoOff, tone: .neutral, surface: .page, title: "暂无直播",
                message: "当前分类暂时没有正在开播的房间"
            ) {
                emptyRetryButton
                    .focused($focusState, equals: .emptyContent)
                    .onMoveCommand { handleMoveCommand($0) }
            }
        } else {
            VStack(spacing: 28) {
                Image(systemName: "video.slash")
                    .font(.system(size: 64))
                Text("暂无直播")
                    .font(.title2.bold())
                Text("换个分类看看，或稍后再试")
                    .foregroundStyle(.secondary)
                emptyRetryButton
            }
            .padding()
            .focused($focusState, equals: .emptyContent)
            .onMoveCommand { direction in
                handleMoveCommand(direction)
            }
        }
    }

    private var emptyRetryButton: some View {
        let isRetrying = liveViewModel.isLoading
        return Button {
            refreshRooms()
        } label: {
            if isRetrying {
                ProgressView()
                    .controlSize(.small)
            } else {
                Label("重试", systemImage: "arrow.clockwise")
            }
        }
        .accessibilityLabel(isRetrying ? "正在加载" : "重试")
    }

    private var roomListView: some View {
        GeometryReader { geometry in
            let available = geometry.size.width - 2 * TVFullUILayout.horizontalSafeArea
            let layout = PlatformRoomLayout(cardWidth: TVFullUILayout.roomCardWidth(in: available))
            VStack(spacing: 0) {
                platformTitleView
                    .frame(width: layout.gridWidth)
                if roomPhase == .empty {
                    emptyStateView
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .focusSection()
                } else {
                    ScrollView {
                        roomGrid(layout)
                            .frame(width: layout.gridWidth)
                            .padding(.top, headerToGridSpacing)
                            .padding(.bottom, TVFullUILayout.verticalSafeArea)
                    }
                    .id(liveViewModel.displayedCategoryModel.map(ObjectIdentifier.init))
                    .focusSection()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, max(0, TVFullUILayout.verticalSafeArea - geometry.safeAreaInsets.top))
        }
    }

    private func roomGrid(_ layout: PlatformRoomLayout) -> some View {
        VStack(spacing: headerToGridSpacing) {
            if roomPhase == .skeleton {
                TVRoomSkeletonGrid(
                    columns: layout.columns, spacing: PlatformRoomLayout.spacing,
                    cardWidth: layout.cardWidth,
                    coverHeight: TVFullUILayout.roomCoverHeight(for: layout.cardWidth),
                    cardHeight: TVFullUILayout.roomCardHeight(for: layout.cardWidth)
                )
            } else if appViewModel.pluginAvailability.hasAvailablePlugins,
                      let category = liveViewModel.displayedCategoryModel {
                PlatformRoomGrid(
                    category: category,
                    rooms: coveredRooms?.rooms ?? category.rooms,
                    contentRevision: coveredRooms?.revision ?? liveViewModel.platformRoomContentRevision,
                    cardWidth: layout.cardWidth,
                    focus: $focusState,
                    moves: platformRoomMoves,
                    onCoverPresentationChange: handleCardCover
                )
                .equatable()
                .environment(liveViewModel)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(380), spacing: 50), count: 4), spacing: 50) {
                    ForEach(liveViewModel.roomList.indices, id: \.self) { index in
                        LiveCardView(index: index, externalFocusState: $focusState, onMoveCommand: { direction in
                            handleMoveCommand(direction, from: index)
                        })
                        .environment(liveViewModel)
                        .frame(width: 370, height: 280)
                    }
                }
            }

            if showsLoadMoreFooter {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("正在加载更多")
            } else if !liveViewModel.hasMoreRooms && !liveViewModel.roomList.isEmpty {
                Text("已经到底了")
                    .font(TVFullUIType.cardMeta)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func handleCardCover(_ presented: Bool) {
        // 全屏页由卡片呈现，保留打开时的网格，避免先前的刷新移除呈现者。
        if presented {
            coveredRooms = (liveViewModel.roomList, liveViewModel.platformRoomContentRevision)
        } else {
            coveredRooms = nil
        }
    }

    private var listContainerView: some View {
        ZStack(alignment: .leading) {
            // 菜单接到焦点之前保留原卡片，确保快速“左 → 返回”仍有命令接收者。
            Group {
                if usesFullUI {
                    roomListView
                } else {
                    roomListView
                        .blur(radius: liveViewModel.isSidebarExpanded ? 5 : 0)
                        .animation(TVFullUIMotion.focusCrossfade(reduceMotion: reduceMotion), value: liveViewModel.isSidebarExpanded)
                }
            }
            .disabled(liveViewModel.isSidebarExpanded && sidebarOwnsFocus)
            .accessibilityHidden(liveViewModel.isSidebarExpanded && sidebarOwnsFocus)

            if liveViewModel.isSidebarExpanded {
                (usesFullUI ? TVFullUISurface.drawerScrim : Color.black.opacity(0.4))
                    .ignoresSafeArea()
                    .onTapGesture {
                        logNavigation("dimmingTap")
                        cancelPendingFocus()
                        closeSidebar()
                    }
                    .accessibilityHidden(true)
                    .transition(usesFullUI ? .opacity.animation(TVFullUIMotion.focusCrossfade(reduceMotion: reduceMotion)) : .opacity)
            }

            if liveViewModel.selectedCategory != nil {
                SidebarView(
                    focusState: $focusState,
                    onSelectCategory: selectCategory,
                    onExitSidebar: {
                        logNavigation("sidebarExitCommand")
                        cancelPendingFocus()
                        closeSidebar()
                    }
                )
                .environment(liveViewModel)
                .zIndex(2)
                .onMoveCommand { direction in
                    cancelPendingFocus()
                    if direction == .right {
                        closeSidebar()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
        .onChange(of: roomPhase) { previous, _ in
            // 刷新可能替换整个内容区。沿用分类切换的挂载时机，不抢走顶栏或弹层的焦点。
            guard usesFullUI, previous == .empty || previous == .content,
                  !liveViewModel.isSidebarExpanded, !hasPresentedContent,
                  pendingSidebarFocus == nil, blockingError == nil else { return }
            switch focusState {
            case .mainContent, .emptyContent, nil:
                pendingCategoryFocus = true
            default:
                break
            }
        }
        .task(id: pendingSidebarFocus) {
            guard let target = pendingSidebarFocus,
                  !hasPresentedContent,
                  !liveViewModel.isSidebarExpanded,
                  !Task.isCancelled else { return }
            // 等背景在新视图树中重新启用，再请求恢复焦点。
            focusState = target
            pendingSidebarFocus = nil
        }
        .task(id: pendingFocusTarget) {
            guard let target = pendingFocusTarget else { return }
            guard !Task.isCancelled else { return }
            focusState = target
            pendingCategoryFocus = false
            hasSetInitialFocus = true
        }
    }

    private func errorView(_ error: Error) -> some View {
        let authTitle: String = {
            if error.isAuthRequired {
                let platformName = LiveParseTools.getLivePlatformName(liveViewModel.liveType)
                return "加载失败-请登录\(platformName)账号"
            }
            return "加载失败"
        }()

        return ErrorView(
            title: authTitle,
            message: error.liveParseMessage,
            detailMessage: error.liveParseDetail,
            curlCommand: error.liveParseCurl,
            showRetry: true,
            showLoginButton: error.showsLoginAction,
            isRetrying: liveViewModel.isLoading,
            onDismiss: handleBackCommand,
            onRetry: {
                guard !hasPresentedContent, !liveViewModel.isLoading else { return }
                pendingCategoryFocus = true
                liveViewModel.refreshDisplayedRooms()
            },
            onLogin: {
                let pluginIDs = SandboxPluginCatalog.platform(for: liveViewModel.liveType).map { [$0.pluginId] } ?? []
                authenticationRecovery = AuthenticationRecoveryRequest(pluginIDs: pluginIDs)
            }
        )
        .onAppear {
            // 空列表刷新期间也能展开侧栏。请求失败后，错误页已取代整个列表。
            if liveViewModel.isSidebarExpanded { closeSidebar(restoreContentFocus: false) }
        }
        .overlay(alignment: .topTrailing) {
            if canSearchPlatform {
                // 搜索按钮不在 ErrorView 的返回命令子树中。
                platformSearchButton
                    .tvFullUIBackCommand(enabled: focusState == .platformSearch && !hasPresentedContent,
                                         perform: handleBackCommand)
                    .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
                    .padding(.top, TVFullUILayout.verticalSafeArea)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .ignoresSafeArea(.container)
                    .focusSection()
            }
        }
    }

    var body: some View {
        @Bindable var liveModel = liveViewModel

        ZStack {
            if let error = blockingError {
                errorView(error)
            } else {
                listContainerView
            }

            // 菜单真正接到焦点前保留入口，不能在展开瞬间删掉当前焦点源。
            if blockingError == nil && !liveViewModel.categories.isEmpty &&
                (!liveViewModel.isSidebarExpanded || focusState == .leftTrigger) {
                HStack(spacing: 0) {
                    leftSidebarTrigger
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .ignoresSafeArea()
            }
        }
        .background {
            if usesFullUI {
                TVFullUICanvasBackground()
            } else {
                Rectangle()
                    .fill(appViewModel.pluginAvailability.hasAvailablePlugins &&
                          appViewModel.generalSettingsViewModel.generalDisableMaterialBackground
                          ? AnyShapeStyle(Color.shared("sl-background")) : AnyShapeStyle(.thinMaterial))
                    .ignoresSafeArea()
            }
        }
        .interactiveDismissDisabled()
        .task {
            guard !hasStartedInitialLoad else { return }
            hasStartedInitialLoad = true
            liveViewModel.refreshDisplayedRooms()
        }
        .task(id: canShowSidebarTip) { await presentSidebarTipWhenReady() }
        .tvFullUIBackCommand(enabled: blockingError == nil && !hasPresentedContent) {
            logNavigation("exitCommand")
            handleBackCommand()
        }
        .onChange(of: focusState) { oldValue, newValue in
            logNavigation("focusChanged from=\(String(describing: oldValue)) to=\(String(describing: newValue))")
            updateFocusedPlatformRoom(newValue)
            if newValue == .leftTrigger,
               canFocusSidebarTrigger,
               isSidebarTriggerSource(oldValue) {
                openSidebar()
            }
        }
        .onReceive(platformRoomMoves) { move in
            handleMoveCommand(move.direction, from: move.index)
        }
        .onAppear {
            isVisible = true
            logNavigation("listAppeared")
        }
        .onDisappear {
            isVisible = false
            inactiveSince = nil
            showsSidebarTip = false
            logNavigation("listDisappeared")
        }
        .simpleToast(isPresented: $liveModel.showToast, options: liveModel.toastOptions) {
            VStack(alignment: .leading) {
                Label("提示", systemImage: liveModel.toastTypeIsSuccess ? "checkmark.circle" : "xmark.circle")
                    .font(TVFullUIType.cardTitle)
                Text(liveModel.toastTitle)
                    .font(TVFullUIType.cardMeta)
                    .tvReadableCopy()
            }
            .padding()
            .background(.black.opacity(0.6))
            .foregroundColor(Color.white)
            .cornerRadius(10)
        }
        .onPlayPauseCommand(perform: refreshRooms)
        .onChange(of: scenePhase) { _, phase in handleScenePhase(phase) }
        .overlay {
            if !appViewModel.pluginAvailability.hasAvailablePlugins && !liveViewModel.roomList.isEmpty && !liveViewModel.isSidebarExpanded {
                VStack {
                    Spacer()
                    HStack {
                        ZStack {
                            HStack(spacing: 10) {
                                Image(systemName: "playpause.circle")
                                Text("刷新")
                            }
                            .frame(width: 190, height: 60)
                            .background(Color("hintBackgroundColor", bundle: .main).opacity(0.4))
                            .font(.callout.bold())
                            .cornerRadius(8)
                        }
                        .frame(width: 200, height: 100)
                        Spacer()
                    }
                }
            }
        }
        .fullScreenCover(item: $authenticationRecovery) { request in
            AccountManagementView(recoveryPluginIDs: request.pluginIDs)
                .frame(maxWidth: 1000)
                .padding(80)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.ultraThinMaterial)
        }
        .fullScreenCover(isPresented: $showCapabilitySheet, onDismiss: { focusState = .platformInfo }) {
            TVPlatformCapabilitySheet(liveType: liveType)
                .environment(appViewModel)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.ultraThinMaterial)
        }
        .fullScreenCover(isPresented: $showPlatformSearch, onDismiss: {
            if canSearchPlatform {
                focusState = .platformSearch
            }
        }) {
            TVPlatformSearchView(platform: platform, appViewModel: appViewModel)
        }
    }
}

private struct PlatformHeaderButtonModifier: ViewModifier {
    let isFocused: Bool
    @Environment(\.usesFullUI) private var usesFullUI
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if usesFullUI {
            content
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .tvFullUIRowSurface(isFocused: isFocused, cornerRadius: TVFullUILayout.minControlSize / 2)
                .animation(TVFullUIMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
        } else {
            content.buttonBorderShape(.circle)
        }
    }
}

private struct PlatformRoomGrid: View, Equatable {
    let category: CategoryRoomListModel
    let rooms: [LiveModel]
    let contentRevision: Int
    let cardWidth: CGFloat
    let focus: FocusState<FocusableField?>.Binding
    let moves: PlatformRoomMoves
    let onCoverPresentationChange: @MainActor (Bool) -> Void

    private struct Item: Identifiable {
        struct ID: Hashable {
            let liveType: LiveType
            let roomID: String
            let occurrence: Int
        }

        let id: ID
        let index: Int
        let room: LiveModel
    }

    // 同一分类网格挂载期间，焦点绑定和命令发布者始终由同一个页面持有。
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.category === rhs.category && lhs.contentRevision == rhs.contentRevision && lhs.cardWidth == rhs.cardWidth
    }

    private var items: [Item] {
        var occurrences: [LiveModel: Int] = [:]
        return rooms.enumerated().map { index, room in
            let occurrence = occurrences[room, default: 0]
            occurrences[room] = occurrence + 1
            return Item(
                id: Item.ID(liveType: room.liveType, roomID: room.roomId, occurrence: occurrence),
                index: index,
                room: room
            )
        }
    }

    var body: some View {
        let layout = PlatformRoomLayout(cardWidth: cardWidth)
        LazyVGrid(columns: layout.columns, alignment: .center, spacing: PlatformRoomLayout.spacing) {
            ForEach(items) { item in
                PlatformRoomCard(
                    index: item.index, room: item.room, contentRevision: contentRevision, cardWidth: cardWidth,
                    focus: focus, moves: moves, onCoverPresentationChange: onCoverPresentationChange
                )
                .equatable()
            }
        }
    }
}

private struct PlatformRoomCard: View, Equatable {
    let index: Int
    let room: LiveModel
    let contentRevision: Int
    let cardWidth: CGFloat
    let focus: FocusState<FocusableField?>.Binding
    let moves: PlatformRoomMoves
    let onCoverPresentationChange: @MainActor (Bool) -> Void

    // LiveModel 的 == 只比较身份。分页保留已有卡片，同身份刷新时也核对显示和动作使用的字段。
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.cardWidth == rhs.cardWidth && lhs.index == rhs.index && lhs.room == rhs.room &&
        lhs.room.userName == rhs.room.userName && lhs.room.roomTitle == rhs.room.roomTitle &&
        lhs.room.roomCover == rhs.room.roomCover && lhs.room.userHeadImg == rhs.room.userHeadImg &&
        lhs.room.liveWatchedCount == rhs.room.liveWatchedCount && lhs.room.liveState == rhs.room.liveState &&
        lhs.room.userId == rhs.room.userId && lhs.room.identityUpdatedAt == rhs.room.identityUpdatedAt
    }

    var body: some View {
        LiveCardView(
            index: index,
            externalFocusState: focus,
            onMoveCommand: { direction in moves.send((direction, index)) },
            currentLiveModel: room,
            parentHandlesRoomFocus: true,
            contentRevision: contentRevision,
            cardWidth: cardWidth,
            coverHeight: TVFullUILayout.roomCoverHeight(for: cardWidth),
            onCoverPresentationChange: onCoverPresentationChange
        )
        .frame(width: cardWidth)
        .frame(minHeight: TVFullUILayout.roomCardHeight(for: cardWidth), alignment: .top)
    }
}
