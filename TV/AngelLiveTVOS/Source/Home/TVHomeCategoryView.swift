import AngelLiveCore
import AngelLiveDependencies
import SwiftUI

struct TVHomeCategoryView: View {
    let route: PluginHomeCategoryRoute
    private var posters: Bool { route.presentation.kind.usesPosterPresentation }
    private let appViewModel: AppState
    private let playback: TVHomePlaybackCoordinator

    @Environment(\.dismiss) private var dismiss
    @State private var model: PluginHomeCategoryModel
    @State private var liveViewModel: LiveViewModel
    @State private var retryGeneration = 0
    @FocusState private var retryFocused: Bool

    init(route: PluginHomeCategoryRoute, appViewModel: AppState, playback: TVHomePlaybackCoordinator) {
        self.route = route
        self.appViewModel = appViewModel
        self.playback = playback
        _model = State(initialValue: PluginHomeCategoryModel(route: route))
        _liveViewModel = State(
            initialValue: LiveViewModel(
                roomListType: .live,
                liveType: route.liveType,
                appViewModel: appViewModel,
                shouldLoadData: false
            )
        )
    }

    var body: some View {
        GeometryReader { geometry in
            let contentWidth = geometry.size.width - 2 * TVLayout.horizontalSafeArea
            categoryContent(cardWidth: posters ? TVPosterLayout.cardWidth(in: contentWidth) : TVLayout.roomCardWidth(in: contentWidth))
        }
        .ignoresSafeArea(.container, edges: TVHomeMetrics.ignoredEdges)
        .background { TVCanvasBackground() }
        .toolbar(.hidden, for: .navigationBar)
        .tvBackCommand(enabled: playback.acceptsInput, perform: goBack)
        .task(id: retryGeneration) {
            if model.rooms.isEmpty {
                await model.load(refresh: true)
                guard !Task.isCancelled else { return }
                retryFocused = model.rooms.isEmpty
            } else if model.errorMessage != nil {
                await model.loadMore()
            }
        }
        .onChange(of: model.rooms) { _, rooms in
            liveViewModel.roomList = rooms
        }
    }

    private func categoryContent(cardWidth: CGFloat) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 34) {
                Text(route.title)
                    .font(TVTypography.pageTitle)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)

                if model.rooms.isEmpty {
                    emptyCategory(cardWidth: cardWidth)
                } else {
                    roomGrid(cardWidth: cardWidth)
                    if model.isLoading {
                        ProgressView("正在加载更多内容")
                            .frame(maxWidth: .infinity)
                    } else if model.errorMessage != nil {
                        Button("重试加载更多") { retryGeneration &+= 1 }
                            .buttonStyle(.bordered)
                    }
                }
            }
            .padding(.horizontal, TVLayout.horizontalSafeArea)
            .padding(.top, TVHomeMetrics.topInset)
            .padding(.bottom, TVLayout.verticalSafeArea)
        }
        .scrollClipDisabled()
    }

    private func emptyCategory(cardWidth: CGFloat) -> some View {
        // 返回始终可聚焦，重试期间也保留退出路径。
        let waitingForRooms = model.isLoading || (model.hasMore && model.errorMessage == nil)
        return VStack(spacing: 28) {
            if waitingForRooms && posters {
                TVPosterSkeleton(width: cardWidth)
            } else if waitingForRooms {
                ProgressView("正在加载分类")
            } else {
                Text(model.errorMessage ?? (posters ? route.presentation.emptyTitle : "该分类暂无内容"))
                    .font(.title3)
                    .lineLimit(4)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: TVLayout.maxReadableMeasure)
            }
            HStack(spacing: 28) {
                if !waitingForRooms {
                    Button("重试") { retryGeneration &+= 1 }
                        .buttonStyle(.borderedProminent)
                        .focused($retryFocused)
                }
                Button("返回", action: goBack)
                    .buttonStyle(.bordered)
                    .accessibilityHint("返回推荐首页")
            }
            .focusSection()
        }
        .frame(maxWidth: .infinity, minHeight: 440)
    }

    private func roomGrid(cardWidth: CGFloat) -> some View {
        let spacing = TVLayout.gridCardSpacing
        let columns = posters ? TVPosterLayout.columns(width: cardWidth)
            : Array(repeating: GridItem(.fixed(cardWidth), spacing: spacing), count: TVLayout.gridColumns)
        return LazyVGrid(columns: columns, alignment: .leading, spacing: posters ? TVPosterLayout.posterRowSpacing : spacing) {
            ForEach(model.rooms.tvIndexedRooms, id: \.element.id) { index, room in
                let card = TVHomePlaybackCoordinator.Card.category(route, room)
                LiveCardView(
                    index: index,
                    currentLiveModel: room,
                    onToast: playback.show,
                    cardWidth: cardWidth,
                    coverHeight: posters ? cardWidth / OnDemandListProfile.posterAspectRatio : TVLayout.roomCoverHeight(for: cardWidth),
                    usesPoster: posters,
                    homeSelection: { playback.open(room: room, rooms: model.rooms, mode: .direct, card: card) },
                    onCoverPresentationChange: playback.cardCoverChanged,
                    isCheckingHomeRoom: playback.validatingCard == card,
                    cancelHomeCheck: { playback.cancelValidation(for: card) }
                )
                .environment(liveViewModel)
                .environment(appViewModel)
                .frame(width: cardWidth)
                .frame(minHeight: posters ? nil : TVLayout.roomCardHeight(for: cardWidth), alignment: .top)
                .task {
                    if index >= model.rooms.count - columns.count, model.errorMessage == nil {
                        await model.loadMore()
                    }
                }
            }
        }
        .focusSection()
    }

    private func goBack() {
        guard playback.acceptsInput else { return }
        playback.cancelValidation()
        dismiss()
    }
}

@MainActor
@Observable
final class TVHomePlaybackCoordinator {
    /// 同一房间可以同时出现在收藏行、推荐行和分类页。只有发起核验的卡片显示进度并拥有取消权。
    enum Card: Equatable {
        case rail(String, String)
        case category(PluginHomeCategoryRoute, LiveModel)
    }

    enum Destination {
        case live(RoomInfoViewModel)
        case shortDrama(LiveModel)
        case vod(LiveModel)
    }

    private let appViewModel: AppState

    private(set) var destination: Destination?
    var generalSettings: GeneralSettingModel { appViewModel.generalSettingsViewModel }
    var isPresented = false
    var showToast = false
    var toastTitle = ""
    var toastSymbol = "checkmark.circle.fill"
    private var isPresentingCardCover = false
    private(set) var validatingCard: Card?
    @ObservationIgnored private var validationTask: Task<Void, Never>?

    init(appViewModel: AppState) {
        self.appViewModel = appViewModel
    }

    // 播放器的内容保留到 onDismiss，退场过程中也不把遥控器按键交给首页。
    var acceptsInput: Bool {
        appViewModel.selection == 4 && appViewModel.pluginAvailability.hasAvailablePlugins
            && !appViewModel.showPluginManagement && !appViewModel.pluginSourceSyncService.isInstalling
            && !appViewModel.showDeepLinkPlayer && !isPresentingCardCover
            && !isPresented && destination == nil
    }

    func cardCoverChanged(_ presented: Bool) {
        if presented { cancelValidation() }
        isPresentingCardCover = presented
    }

    func playerDismissed() {
        destination = nil
    }

    func cancelValidation(for card: Card? = nil) {
        if let card, validatingCard != card { return }
        validationTask?.cancel()
        validationTask = nil
        validatingCard = nil
    }

    func open(room: LiveModel, rooms: [LiveModel], mode: TVHomePlaybackMode, card: Card? = nil) {
        guard acceptsInput else { return }
        if let card, validatingCard == card { return }
        cancelValidation()
        if TVVodRoute.matches(room: room, appViewModel: appViewModel) {
            present(.vod(room))
            return
        }
        if TVShortDramaRoute.matches(room: room, appViewModel: appViewModel) {
            present(.shortDrama(room))
            return
        }
        if PlatformHostBehavior.isPlayableRoom(room) {
            openLive(room: room, rooms: rooms, mode: mode)
            return
        }
        guard PlatformCapability.supports(.liveState, for: room.liveType) else {
            // 推荐协议的状态字段可选。来源也未提供状态查询时，保留未知状态房间的直接播放入口。
            let state = room.liveState?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if mode == .direct, state.isEmpty || state == LiveState.unknow.rawValue {
                openLive(room: room, rooms: rooms, mode: mode)
            } else {
                show(success: false, title: "该房间暂不可播放")
            }
            return
        }

        validatingCard = card
        validationTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled {
                    self?.validationTask = nil
                    self?.validatingCard = nil
                }
            }
            do {
                let state = try await ApiManager.getCurrentRoomLiveState(
                    roomId: room.roomId,
                    userId: room.userId,
                    liveType: room.liveType
                )
                guard !Task.isCancelled, let self, acceptsInput else { return }
                var updatedRoom = room
                updatedRoom.liveState = state.rawValue
                guard PlatformHostBehavior.isPlayableRoom(updatedRoom) else {
                    show(success: false, title: state == .close ? "主播已经下播" : "该房间暂不可播放")
                    return
                }
                var updatedRooms = rooms
                for index in rooms.indices where rooms[index] == room && rooms[index].userId == room.userId {
                    updatedRooms[index].liveState = state.rawValue
                }
                openLive(room: updatedRoom, rooms: updatedRooms, mode: mode)
            } catch {
                guard !Task.isCancelled, let self, acceptsInput else { return }
                show(success: false, title: "状态获取失败，请稍后再试")
            }
        }
    }

    private func openLive(room: LiveModel, rooms: [LiveModel], mode: TVHomePlaybackMode) {
        appViewModel.historyViewModel.addHistory(room: room)
        let roomType: LiveRoomListType = mode == .favorite ? .favorite : .live
        let infoModel = RoomInfoViewModel(
            currentRoom: room,
            appViewModel: appViewModel,
            enterFromLive: mode == .direct,
            roomType: roomType
        )
        infoModel.roomList = rooms
        present(.live(infoModel))
    }

    private func present(_ destination: Destination) {
        self.destination = destination
        isPresented = true
    }

    func show(success: Bool, title: String) {
        toastSymbol = success ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
        toastTitle = title
        showToast = true
    }

    func showRefreshing() {
        toastSymbol = "arrow.clockwise"
        toastTitle = "正在刷新推荐"
        showToast = true
    }
}

private struct TVHomePlaybackPresentationModifier: ViewModifier {
    let coordinator: TVHomePlaybackCoordinator

    func body(content: Content) -> some View {
        @Bindable var coordinator = coordinator

        content
            .fullScreenCover(isPresented: $coordinator.isPresented, onDismiss: coordinator.playerDismissed) {
                switch coordinator.destination {
                case .vod(let room):
                    TVVodContainerView(room: room, settings: coordinator.generalSettings) {
                        coordinator.isPresented = false
                    }
                    .id(room.id)
                case .shortDrama(let room):
                    TVShortDramaPlayerView(room: room) {
                        coordinator.isPresented = false
                    }
                    .id(room.id)
                case .live(let roomInfoViewModel):
                    DetailPlayerView { isPresented, _ in
                        coordinator.isPresented = isPresented
                    }
                    .environment(roomInfoViewModel)
                    .environment(roomInfoViewModel.appViewModel)
                    .ignoresSafeArea()
                case nil:
                    EmptyView()
                }
            }
            .tvRoomToast(
                isPresented: $coordinator.showToast,
                symbol: coordinator.toastSymbol,
                title: coordinator.toastTitle
            )
    }
}

extension View {
    @MainActor
    func tvRoomCardFeedback(_ model: LiveViewModel) -> some View {
        @Bindable var liveModel = model
        return tvRoomToast(
            isPresented: $liveModel.showToast,
            symbol: model.toastTypeIsSuccess ? "checkmark.circle.fill" : "exclamationmark.circle.fill",
            title: model.toastTitle
        )
    }

    fileprivate func tvRoomToast(isPresented: Binding<Bool>, symbol: String, title: String) -> some View {
        simpleToast(
            isPresented: isPresented,
            options: SimpleToastOptions(alignment: .top, hideAfter: 1.8)
        ) {
            Label(title, systemImage: symbol)
                .font(TVTypography.cardMeta)
                .padding(20)
                .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 14))
                .foregroundStyle(.white)
                .allowsHitTesting(false)
        }
    }

    func tvHomePlaybackPresentation(_ coordinator: TVHomePlaybackCoordinator) -> some View {
        modifier(TVHomePlaybackPresentationModifier(coordinator: coordinator))
    }
}

enum TVHomePlaybackMode: Equatable {
    case direct
    case favorite
}
