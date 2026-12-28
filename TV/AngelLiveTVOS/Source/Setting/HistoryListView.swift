//
//  HistoryListView.swift
//  SimpleLiveTVOS
//
//  Created by pc on 2024/1/10.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies
import SharedAssets

typealias TVHistoryKind = HistoryContentKind

private extension HistoryContentKind {
    var icon: String {
        switch self {
        case .live: "tv"
        case .shortDrama: "film"
        case .vod: "play.rectangle"
        }
    }
}

private struct TVHistoryRefreshIdentity: Equatable {
    let kind: TVHistoryKind
    let roomIDs: [String]
}

private struct TVHistoryLoadRequest: Equatable {
    let rooms: [LiveModel]
    let catalogRevision: UInt
}

/// 菜单和焦点都按记录身份定位，避免删除或重排后下标指向另一张卡。
private enum TVHistoryRecord {
    case live(String)
    case shortDrama(ShortDramaProgressKey)
    case vod(VodProgressKey)

    var focusID: String {
        switch self {
        case .live(let id):
            "live:\(id)"
        case .shortDrama(let key):
            "drama:\(key.pluginID.utf8.count):\(key.pluginID)\(key.roomID.utf8.count):\(key.roomID)"
        case .vod(let key):
            "vod:\(key.pluginID.utf8.count):\(key.pluginID)\(key.workID.utf8.count):\(key.workID)"
        }
    }
}

struct TVHistoryListView: View {
    let appViewModel: AppState
    let onClose: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var liveViewModel: LiveViewModel
    @State private var progressStore: ShortDramaProgressStore
    private let vodProgressStore: VodProgressStore
    @State private var liveRooms: [LiveModel] = []
    @State private var titleRevision = 0
    @State private var classification: ShortDramaHistoryClassification?
    @State private var vodLoadTask: Task<Void, Never>?
    @State private var selectedKind: TVHistoryKind = .live
    @State private var showClearAlert = false
    @State private var feedbackMessage: String?
    @State private var isPresentingCardCover = false
    @State private var playingDrama: LiveModel?
    @State private var playingVod: LiveModel?
    @State private var playbackFocusID: String?
    @State private var isVisible = false
    @State private var pendingHistoryRemoval: TVHistoryRecord?
    @FocusState private var focus: FocusableField?

    init(appViewModel: AppState, progressStore: ShortDramaProgressStore = .shared,
         vodStore: VodProgressStore = .shared, onClose: (() -> Void)? = nil) {
        self.appViewModel = appViewModel
        self.onClose = onClose
        self.vodProgressStore = vodStore
        _progressStore = State(initialValue: progressStore)
        _liveViewModel = State(initialValue: LiveViewModel(
            roomListType: .history, liveType: .placeholder,
            appViewModel: appViewModel, shouldLoadData: false
        ))
    }

    private var streamTitles: TVDirectStreamTitles {
        let hasStreams = liveRooms.contains { DirectStreamPlatformIdentity.isDirectStream($0.liveType) }
        return TVDirectStreamTitles(bookmarks: hasStreams ? appViewModel.bookmarkService.bookmarks : [])
    }

    private var historyRequest: TVHistoryLoadRequest {
        TVHistoryLoadRequest(
            rooms: appViewModel.historyViewModel.watchList,
            catalogRevision: appViewModel.pluginAvailability.catalogRevision
        )
    }

    private func refreshHistory(_ request: TVHistoryLoadRequest) async {
        // Keep the displayed rows until both classification and legacy migration agree on this catalog.
        guard !Task.isCancelled, request == historyRequest else { return }
        classification = nil
        let snapshot = await progressStore.historyClassificationAsync(for: request.rooms)
        guard !Task.isCancelled, request == historyRequest else { return }
        await progressStore.loadHistoryAsync(legacyRooms: request.rooms, classification: snapshot)
        guard !Task.isCancelled, request == historyRequest else { return }
        classification = snapshot
        refreshLiveRooms()
    }

    private func refreshLiveRooms() {
        guard let classification else { return }
        liveRooms = progressStore.liveHistory(from: appViewModel.historyViewModel.watchList, classification: classification)
    }

    private var recordCount: Int {
        switch selectedKind {
        case .live: liveRooms.count
        case .shortDrama: progressStore.historyEntries.count
        case .vod: vodProgressStore.historyEntries.count
        }
    }

    private var historyFocusIDs: [String] {
        switch selectedKind {
        case .live: liveRooms.map { TVHistoryRecord.live($0.id).focusID }
        case .shortDrama: progressStore.historyEntries.map { TVHistoryRecord.shortDrama($0.key).focusID }
        case .vod: vodProgressStore.historyEntries.map { TVHistoryRecord.vod($0.key).focusID }
        }
    }

    private var acceptsHistoryActions: Bool {
        isVisible && scenePhase == .active && !isPresentingCardCover && playingDrama == nil
            && playingVod == nil && !showClearAlert && feedbackMessage == nil
    }

    private var capabilities: OnDemandCapabilities { appViewModel.favoriteViewModel.installedOnDemandCapabilities }
    private var availableTabs: [TVHistoryKind] { capabilities.historyTabs }

    private var initialFocus: FocusableField? {
        if availableTabs.count > 1 { return .historyKind(selectedKind) }
        return historyFocusIDs.first.map(FocusableField.historyContent)
    }

    var body: some View {
        let request = historyRequest
        historyPage
            .tvRoomCardFeedback(liveViewModel)
            .environment(liveViewModel)
            .environment(appViewModel)
            .defaultFocus($focus, initialFocus)
            .onChange(of: capabilities, initial: true) { _, next in
                pendingHistoryRemoval = nil
                showClearAlert = false
                let selection = next.historySelection(selectedKind)
                if selection != selectedKind {
                    vodLoadTask?.cancel()
                    liveViewModel.currentRoom = nil
                    playbackFocusID = nil
                    selectedKind = selection
                    focusSelectedKind()
                } else if case .historyKind(let kind) = focus,
                          !availableTabs.contains(kind) || availableTabs.count == 1 {
                    focusSelectedKind()
                }
            }
            .onAppear {
                isVisible = true
                if selectedKind == .vod { loadVodHistory() }
            }
            .task(id: request) { await refreshHistory(request) }
            .onChange(of: appViewModel.pluginAvailability.catalogRevision) { _, _ in
                pendingHistoryRemoval = nil
            }
            .onChange(of: progressStore.historyRevision) { _, _ in refreshLiveRooms() }
            .task(id: TVHistoryRefreshIdentity(kind: selectedKind, roomIDs: liveRooms.map(\.id))) {
                liveViewModel.setHistoryRooms(selectedKind == .live ? streamTitles.applying(to: liveRooms) : [])
            }
            .onChange(of: streamTitles) { _, titles in
                guard selectedKind == .live else { return }
                titleRevision &+= 1
                liveViewModel.roomList = titles.applying(to: liveViewModel.roomList)
            }
            .onChange(of: progressStore.historyWarning, initial: true) { _, warning in
                if let warning { feedbackMessage = warning }
            }
            // 菜单动作与回焦的先后次序因系统而异。登记请求时若已回焦，
            // 下一次视图更新也会消费它，无须等待用户再次移走焦点。
            .onChange(of: pendingHistoryRemoval == nil ? nil : focus) { _, next in
                if let next { finishPendingHistoryRemoval(on: next) }
            }
            .onChange(of: acceptsHistoryActions) { _, active in
                if !active { pendingHistoryRemoval = nil }
            }
            .onDisappear(perform: leaveHistory)
            .interactiveDismissDisabled(onClose != nil)
            .tvBackCommand(enabled: onClose != nil && acceptsHistoryActions) {
                leaveHistory()
                onClose?()
            }
            .alert("清空\(selectedKind.rawValue)历史记录", isPresented: $showClearAlert) {
                Button("取消", role: .cancel) { }
                    .accessibilityIdentifier("history.clear.cancel")
                Button("清空", role: .destructive, action: clearSelectedHistory)
                    .accessibilityIdentifier("history.clear.confirm")
            } message: {
                Text(selectedKind.clearMessage)
            }
            .alert("提示", isPresented: Binding(
                get: { feedbackMessage != nil },
                set: { if !$0 { feedbackMessage = nil } }
            )) {
                Button("好", role: .cancel) { feedbackMessage = nil }
            } message: {
                Text(feedbackMessage ?? "")
            }
            .fullScreenCover(item: $playingDrama, onDismiss: restorePlaybackFocus) { room in
                TVShortDramaPlayerView(room: room) { playingDrama = nil }
                    .id(room.id)
            }
            .fullScreenCover(item: $playingVod, onDismiss: restorePlaybackFocus) { room in
                TVVodContainerView(room: room, settings: appViewModel.generalSettingsViewModel,
                                   resumeFromHistory: true) { playingVod = nil }
                    .id(room.id)
            }
    }

    private var historyPage: some View {
        GeometryReader { geometry in
            let available = geometry.size.width - 2 * TVLayout.horizontalSafeArea
            let cardWidth = TVLayout.roomCardWidth(in: available)
            let itemWidth = selectedKind == .live ? cardWidth : TVPosterLayout.cardWidth(in: available)
            let count = CGFloat(TVLayout.gridColumns)
            let gridWidth = cardWidth * count + TVLayout.gridCardSpacing * (count - 1)
            VStack(alignment: .leading, spacing: 0) {
                header
                if availableTabs.count > 1 { typeSwitcher.padding(.top, 28) }
                Group {
                    if recordCount == 0 {
                        emptyState
                            .padding(.bottom, TVLayout.verticalSafeArea)
                    } else {
                        historyGrid(cardWidth: itemWidth)
                    }
                }
                .id(selectedKind)
                .transition(.tvDetailCrossfadeTransition(reduceMotion: reduceMotion))
            }
            .frame(width: gridWidth)
            .padding(.top, TVLayout.verticalSafeArea)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .ignoresSafeArea(.container)
    }

    private var header: some View {
        HStack {
            Text("历史记录")
                .font(TVTypography.pageTitle)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if selectedKind == .vod, vodProgressStore.historyWarning != nil, recordCount > 0 {
                Button("部分记录无法读取，重试", action: retryVodHistory)
                    .font(TVTypography.cardMeta)
            }
            if recordCount > 0 {
                Button { showClearAlert = true } label: {
                    Label("清空\(selectedKind.rawValue)", systemImage: "trash")
                        .font(TVTypography.cardTitle)
                }
                .focused($focus, equals: .historyClear)
                .accessibilityIdentifier("history.clear")
            }
        }
        .frame(minHeight: TVLayout.defaultControlHeight)
        .focusSection()
    }

    private var typeSwitcher: some View {
        HStack(spacing: 30) {
            ForEach(availableTabs) { kind in
                Button {
                    pendingHistoryRemoval = nil
                    vodLoadTask?.cancel()
                    if kind == .vod { loadVodHistory() }
                    withAnimation(TVMotion.detailCrossfade(reduceMotion: reduceMotion)) {
                        selectedKind = kind
                    }
                    liveViewModel.currentRoom = nil
                    focus = .historyKind(kind)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: kind.icon)
                            .frame(width: 28)
                            .accessibilityHidden(true)
                        Text(kind.rawValue)
                            .fontWeight(selectedKind == kind ? .semibold : .regular)
                    }
                    .font(TVTypography.cardTitle)
                }
                .focused($focus, equals: .historyKind(kind))
                .accessibilityIdentifier("history.kind.\(kind.identifier)")
                .accessibilityLabel(kind.rawValue + "历史记录")
                .accessibilityAddTraits(selectedKind == kind ? .isSelected : [])
                .onMoveCommand { direction in
                    guard direction == .down, let firstID = historyFocusIDs.first else { return }
                    focus = .historyContent(firstID)
                }
            }
            Spacer(minLength: 0)
        }
        .focusSection()
    }

    @ViewBuilder
    private var emptyState: some View {
        if selectedKind == .vod, let warning = vodProgressStore.historyWarning {
            AppEmptyStateView(icon: .triangleAlert, tone: .neutral, surface: .page,
                                 title: "点播记录读取失败", message: warning) {
                Button("重新读取", action: retryVodHistory)
            }
            .accessibilityIdentifier("history.error.vod")
        } else {
            AppEmptyStateView(
                icon: .clock, tone: .neutral, surface: .page, title: "暂无\(selectedKind.rawValue)观看记录",
                message: selectedKind == .vod ? "播放电影或剧集后，可在这里继续观看。" : "开始观看后，最近打开的内容会保留在这里",
                triggerKey: selectedKind
            )
            .accessibilityIdentifier("history.empty.\(selectedKind.identifier)")
        }
    }

    private func historyGrid(cardWidth: CGFloat) -> some View {
        let live = selectedKind == .live
        let spacing = live ? TVLayout.gridCardSpacing : TVPosterLayout.posterRowSpacing
        let columns = live
            ? Array(repeating: GridItem(.fixed(cardWidth), spacing: spacing), count: TVLayout.gridColumns)
            : TVPosterLayout.columns(width: cardWidth)
        return ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: spacing) {
                switch selectedKind {
                case .live:
                    let titles = streamTitles
                    ForEach(Array(liveRooms.enumerated()), id: \.element.id) { index, savedRoom in
                        let room = liveViewModel.roomList.first { $0.id == savedRoom.id } ?? savedRoom
                        historyCard(.live(savedRoom.id), at: index, width: cardWidth, room: titles.applying(to: room))
                    }
                case .shortDrama:
                    ForEach(Array(progressStore.historyEntries.enumerated()), id: \.element.id) { index, entry in
                        let item = PosterHistoryItem.drama(entry)
                        historyCard(.shortDrama(entry.key), at: index, width: cardWidth,
                                    room: item.displayRoom, poster: item) {
                            openDrama(entry)
                        }
                    }
                case .vod:
                    ForEach(Array(vodProgressStore.historyEntries.enumerated()), id: \.element.id) { index, entry in
                        let item = PosterHistoryItem.vod(entry)
                        historyCard(.vod(entry.key), at: index, width: cardWidth,
                                    room: item.displayRoom, poster: item) {
                            openVod(entry)
                        }
                    }
                }
            }
            .padding(.vertical, TVLayout.verticalSafeArea)
            .focusSection()
        }
        .tvSettingsScrollFade()
    }

    private func historyCard(
        _ record: TVHistoryRecord, at index: Int, width: CGFloat, room: LiveModel,
        poster: PosterHistoryItem? = nil, onSelect: (() -> Void)? = nil
    ) -> some View {
        LiveCardView(
            index: index,
            externalFocusState: $focus,
            onMoveCommand: { moveFromCard($0, id: record.focusID) },
            currentLiveModel: room,
            contentRevision: titleRevision,
            cardWidth: width,
            coverHeight: poster == nil ? TVLayout.roomCoverHeight(for: width) : width / OnDemandListProfile.posterAspectRatio,
            usesPoster: poster != nil,
            posterProgress: poster?.progress,
            onCoverPresentationChange: { isPresentingCardCover = $0 },
            historySelection: onSelect,
            historyDeletion: { requestHistoryRemoval(record) },
            historyFocusID: record.focusID,
            historyOriginalRoom: poster?.playbackRoom
        )
    }

    private func openDrama(_ entry: ShortDramaHistoryEntry) {
        guard acceptsHistoryActions, selectedKind == .shortDrama else { return }
        guard let room = PosterHistoryItem.drama(entry).playbackRoom else {
            feedbackMessage = "此短剧的插件当前不可用。重新安装对应插件后可继续观看，播放进度会保留。"
            return
        }
        playbackFocusID = TVHistoryRecord.shortDrama(entry.key).focusID
        playingDrama = room
    }

    private func retryVodHistory() {
        vodLoadTask?.cancel()
        loadVodHistory(restoreFocus: true)
    }

    private func loadVodHistory(restoreFocus: Bool = false) {
        vodLoadTask = Task {
            await vodProgressStore.loadHistoryAsync()
            guard !Task.isCancelled else { return }
            vodLoadTask = nil
            if restoreFocus, selectedKind == .vod, acceptsHistoryActions, vodProgressStore.historyWarning == nil {
                focusSelectedKind()
            }
        }
    }

    private func openVod(_ entry: VodHistoryEntry) {
        guard acceptsHistoryActions, selectedKind == .vod else { return }
        guard let room = PosterHistoryItem.vod(entry).playbackRoom else {
            feedbackMessage = "此点播作品的插件当前不可用。请安装或更新对应插件后继续观看，播放进度会保留。"
            return
        }
        playbackFocusID = TVHistoryRecord.vod(entry.key).focusID
        playingVod = room
    }

    private func restorePlaybackFocus() {
        if let playbackFocusID, historyFocusIDs.contains(playbackFocusID) {
            focus = .historyContent(playbackFocusID)
        } else {
            focusSelectedKind()
        }
        playbackFocusID = nil
    }

    private func moveFromCard(_ direction: MoveCommandDirection, id: String) {
        guard let index = historyFocusIDs.firstIndex(of: id) else { return }
        let columns = selectedKind == .live ? TVLayout.gridColumns : TVPosterLayout.posterGridColumns
        if direction == .up, index < columns {
            focus = availableTabs.count > 1 ? .historyKind(selectedKind) : .historyClear
        }
    }

    private func focusSelectedKind() {
        focus = initialFocus
    }

    private func leaveHistory() {
        isVisible = false
        vodLoadTask?.cancel()
        vodLoadTask = nil
        pendingHistoryRemoval = nil
    }

    private func requestHistoryRemoval(_ record: TVHistoryRecord) {
        // tvOS 关闭长按菜单时仍需源卡承接焦点。取消菜单不会执行此动作。
        guard acceptsHistoryActions, historyFocusIDs.contains(record.focusID) else { return }
        pendingHistoryRemoval = record
    }

    private func finishPendingHistoryRemoval(on next: FocusableField) {
        guard let record = pendingHistoryRemoval else { return }
        // 只消费菜单关闭后的第一次有效回焦。焦点转到别处即撤销请求，
        // 不能等用户以后再次路过源卡时才删除。
        pendingHistoryRemoval = nil
        guard acceptsHistoryActions, next == .historyContent(record.focusID),
              let index = historyFocusIDs.firstIndex(of: record.focusID) else { return }
        do {
            switch record {
            case .live(let id):
                appViewModel.historyViewModel.removeHistories(ids: [id])
                // Focus the surviving neighbor immediately, including during a catalog reclassification.
                liveRooms.removeAll { $0.id == id }
            case .shortDrama(let key):
                try progressStore.removeHistory(for: key)
            case .vod(let key):
                try vodProgressStore.removeHistory(for: key)
            }
            let remaining = historyFocusIDs
            if remaining.isEmpty {
                focusSelectedKind()
            } else {
                focus = .historyContent(remaining[min(index, remaining.count - 1)])
            }
        } catch {
            feedbackMessage = "删除观看记录失败，请重试。"
        }
    }

    private func clearSelectedHistory() {
        pendingHistoryRemoval = nil
        do {
            switch selectedKind {
            case .live:
                appViewModel.historyViewModel.removeHistories(ids: Set(liveRooms.map(\.id)))
                liveRooms.removeAll()
            case .shortDrama:
                try progressStore.clearHistory()
            case .vod:
                // 每部作品独立持久化。失败项保留在列表中，已隐藏的作品仍保留逐集进度。
                let keys = vodProgressStore.historyEntries.map(\.key)
                var failed = 0
                for key in keys {
                    do { try vodProgressStore.removeHistory(for: key) }
                    catch { failed += 1 }
                }
                if failed > 0 { feedbackMessage = "有 \(failed) 条点播记录未能清除，请重试。" }
            }
            focusSelectedKind()
        } catch {
            feedbackMessage = "部分观看记录未能清除，请重试。"
        }
    }
}
