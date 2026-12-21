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

enum HistoryFocusField: Hashable {
    case clearButton
    case card(Int)
}

struct HistoryListView: View {
    let appViewModel: AppState
    let onClose: () -> Void

    var body: some View {
        if appViewModel.pluginAvailability.hasAvailablePlugins {
            TVFullUIHistoryListView(appViewModel: appViewModel, onClose: onClose)
        } else {
            LegacyHistoryListView(appViewModel: appViewModel)
                .onExitCommand(perform: onClose)
        }
    }
}

private struct LegacyHistoryListView: View {

    var appViewModel: AppState
    @FocusState var focusState: HistoryFocusField?
    var liveViewModel: LiveViewModel?
    @State private var showClearAlert = false

    init(appViewModel: AppState) {
        self.appViewModel = appViewModel
        self.liveViewModel = LiveViewModel(roomListType: .history, liveType: .placeholder, appViewModel: appViewModel)
    }

    var body: some View {
        VStack {
            HStack {
                Text("历史记录")
                    .font(.title2)

                Spacer()

                if !appViewModel.historyViewModel.watchList.isEmpty {
                    Button(action: { showClearAlert = true }) {
                        Label("清空全部", systemImage: "trash")
                            .font(.caption)
                            .foregroundColor(.primary)
                    }
                    .focused($focusState, equals: .clearButton)
                }
            }
            .padding(.horizontal, 50)
            .focusSection()

            if appViewModel.historyViewModel.watchList.isEmpty {
                Spacer()
                VStack(spacing: 20) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 60))
                        .foregroundStyle(.secondary)
                    Text("暂无历史记录")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Text("观看直播后将自动记录在这里")
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [
                            GridItem(.fixed(380), spacing: 50),
                            GridItem(.fixed(380), spacing: 50),
                            GridItem(.fixed(380), spacing: 50),
                            GridItem(.fixed(380), spacing: 50)
                        ],
                        alignment: .center,
                        spacing: 50
                    ) {
                        ForEach(appViewModel.historyViewModel.watchList.indices, id: \.self) { index in
                            LiveCardView(index: index)
                                .environment(liveViewModel)
                                .environment(appViewModel)
                                .frame(width: 370, height: 280)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .safeAreaPadding(.top, 30)
                    .focusSection()
                }
            }
        }
        .task {
            for index in 0 ..< (liveViewModel?.roomList ?? []).count {
                liveViewModel?.getLastestHistoryRoomInfo(index)
            }
        }
        .onPlayPauseCommand(perform: {
        })
        .alert("清空历史记录", isPresented: $showClearAlert) {
            Button("取消", role: .cancel) { }
            Button("清空", role: .destructive) {
                appViewModel.historyViewModel.clearAll()
            }
        } message: {
            Text("确定要清空所有观看记录吗？此操作不可恢复。")
        }
    }
}


enum TVHistoryKind: String, CaseIterable, Identifiable {
    case live = "直播"
    case shortDrama = "短剧"
    case vod = "点播"

    var id: Self { self }

    var identifier: String {
        switch self {
        case .live: "live"
        case .shortDrama: "drama"
        case .vod: "vod"
        }
    }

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

struct TVFullUIHistoryListView: View {
    let appViewModel: AppState
    let onClose: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var liveViewModel: LiveViewModel
    @State private var progressStore: ShortDramaProgressStore
    private let vodProgressStore = VodProgressStore.shared
    @State private var liveRooms: [LiveModel] = []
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

    init(appViewModel: AppState, progressStore: ShortDramaProgressStore = .shared, onClose: (() -> Void)? = nil) {
        self.appViewModel = appViewModel
        self.onClose = onClose
        _progressStore = State(initialValue: progressStore)
        _liveViewModel = State(initialValue: LiveViewModel(
            roomListType: .history, liveType: .placeholder,
            appViewModel: appViewModel, shouldLoadData: false
        ))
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

    var body: some View {
        let request = historyRequest
        historyPage
            .tvRoomCardFeedback(liveViewModel)
            .environment(liveViewModel)
            .environment(appViewModel)
            .defaultFocus($focus, .historyKind(selectedKind))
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
                await liveViewModel.refreshFullUIHistoryRooms(selectedKind == .live ? liveRooms : [])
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
            .tvFullUIBackCommand(enabled: onClose != nil && acceptsHistoryActions) {
                leaveHistory()
                onClose?()
            }
            .alert("清空\(selectedKind.rawValue)历史记录", isPresented: $showClearAlert) {
                Button("取消", role: .cancel) { }
                    .accessibilityIdentifier("history.clear.cancel")
                Button("清空", role: .destructive, action: clearSelectedHistory)
                    .accessibilityIdentifier("history.clear.confirm")
            } message: {
                Text(selectedKind == .live
                     ? "确定要清空直播观看记录吗？短剧和点播记录会保留。"
                     : "确定要清空\(selectedKind.rawValue)观看记录吗？已保存的逐集播放进度会保留。")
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
            let available = geometry.size.width - 2 * TVFullUILayout.horizontalSafeArea
            let cardWidth = TVFullUILayout.roomCardWidth(in: available)
            let count = CGFloat(TVFullUILayout.gridColumns)
            let gridWidth = cardWidth * count + TVFullUILayout.gridCardSpacing * (count - 1)
            VStack(alignment: .leading, spacing: 0) {
                header
                typeSwitcher.padding(.top, 28)
                Group {
                    if recordCount == 0 {
                        emptyState
                            .padding(.bottom, TVFullUILayout.verticalSafeArea)
                    } else {
                        historyGrid(cardWidth: cardWidth)
                    }
                }
                .id(selectedKind)
                .transition(.tvDetailCrossfadeTransition(reduceMotion: reduceMotion))
            }
            .frame(width: gridWidth)
            .padding(.top, TVFullUILayout.verticalSafeArea)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .ignoresSafeArea(.container)
    }

    private var header: some View {
        HStack {
            Text("历史记录")
                .font(TVFullUIType.pageTitle)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if selectedKind == .vod, vodProgressStore.historyWarning != nil, recordCount > 0 {
                Button("部分记录无法读取，重试", action: retryVodHistory)
                    .font(TVFullUIType.cardMeta)
            }
            if recordCount > 0 {
                Button { showClearAlert = true } label: {
                    Label("清空\(selectedKind.rawValue)", systemImage: "trash")
                        .font(TVFullUIType.cardTitle)
                }
                .focused($focus, equals: .historyClear)
                .accessibilityIdentifier("history.clear")
            }
        }
        .frame(minHeight: TVFullUILayout.defaultControlHeight)
        .focusSection()
    }

    private var typeSwitcher: some View {
        HStack(spacing: 30) {
            ForEach(TVHistoryKind.allCases) { kind in
                Button {
                    pendingHistoryRemoval = nil
                    vodLoadTask?.cancel()
                    if kind == .vod { loadVodHistory() }
                    withAnimation(TVFullUIMotion.detailCrossfade(reduceMotion: reduceMotion)) {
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
                    .font(TVFullUIType.cardTitle)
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
            FullUIEmptyStateView(icon: .triangleAlert, tone: .neutral, surface: .page,
                                 title: "点播记录读取失败", message: warning) {
                Button("重新读取", action: retryVodHistory)
            }
            .accessibilityIdentifier("history.error.vod")
        } else {
            FullUIEmptyStateView(
                icon: .clock, tone: .neutral, surface: .page, title: "暂无\(selectedKind.rawValue)观看记录",
                message: selectedKind == .vod ? "播放电影或剧集后，可在这里继续观看。" : "开始观看后，最近打开的内容会保留在这里",
                triggerKey: selectedKind
            )
            .accessibilityIdentifier("history.empty.\(selectedKind.identifier)")
        }
    }

    private func historyGrid(cardWidth: CGFloat) -> some View {
        let spacing = TVFullUILayout.gridCardSpacing
        let columns = Array(repeating: GridItem(.fixed(cardWidth), spacing: spacing), count: TVFullUILayout.gridColumns)
        return ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: spacing) {
                switch selectedKind {
                case .live:
                    ForEach(Array(liveRooms.enumerated()), id: \.element.id) { index, savedRoom in
                        let room = liveViewModel.roomList.first { $0.id == savedRoom.id } ?? savedRoom
                        historyCard(.live(savedRoom.id), at: index, width: cardWidth, room: room)
                    }
                case .shortDrama:
                    ForEach(Array(progressStore.historyEntries.enumerated()), id: \.element.id) { index, entry in
                        let original = entry.room
                        historyCard(.shortDrama(entry.key), at: index, width: cardWidth,
                                    room: dramaCardRoom(entry, originalRoom: original), original: original) {
                            openDrama(entry)
                        }
                    }
                case .vod:
                    ForEach(Array(vodProgressStore.historyEntries.enumerated()), id: \.element.id) { index, entry in
                        let original = vodRoom(for: entry)
                        historyCard(.vod(entry.key), at: index, width: cardWidth,
                                    room: vodCardRoom(entry, originalRoom: original), original: original) {
                            openVod(entry)
                        }
                    }
                }
            }
            .padding(.vertical, TVFullUILayout.verticalSafeArea)
            .focusSection()
        }
        .tvSettingsScrollFade()
    }

    private func historyCard(
        _ record: TVHistoryRecord, at index: Int, width: CGFloat, room: LiveModel,
        original: LiveModel? = nil, onSelect: (() -> Void)? = nil
    ) -> some View {
        LiveCardView(
            index: index,
            externalFocusState: $focus,
            onMoveCommand: { moveFromCard($0, id: record.focusID) },
            currentLiveModel: room,
            cardWidth: width,
            coverHeight: TVFullUILayout.roomCoverHeight(for: width),
            onCoverPresentationChange: { isPresentingCardCover = $0 },
            historySelection: onSelect,
            historyDeletion: { requestHistoryRemoval(record) },
            historyFocusID: record.focusID,
            historyOriginalRoom: original
        )
    }

    private func dramaCardRoom(_ entry: ShortDramaHistoryEntry, originalRoom: LiveModel?) -> LiveModel {
        let episode = entry.episodeNumber.map { "第\($0)集" } ?? entry.episodeTitle ?? "继续观看"
        let progress = entry.completed ? "已看完" : tvPlayerTimeLabel(entry.position)
        let subtitle = originalRoom == nil ? "插件不可用" : "\(episode) · \(progress)"
        return LiveModel(
            userName: entry.title, roomTitle: subtitle, roomCover: entry.coverURL ?? "",
            userHeadImg: originalRoom?.userHeadImg ?? "", liveType: originalRoom?.liveType ?? .placeholder,
            liveState: nil, userId: originalRoom?.userId ?? "", roomId: entry.key.roomID,
            liveWatchedCount: nil
        )
    }

    private func vodRoom(for entry: VodHistoryEntry) -> LiveModel? {
        let pluginID = entry.key.pluginID
        guard SandboxPluginCatalog.isInstalled(pluginId: pluginID),
              let platform = LiveParseJSPlatformManager.platform(forPluginId: pluginID),
              LiveParseJSPlatformManager.platform(for: platform.liveType)?.pluginId == pluginID else { return nil }
        return LiveModel(
            userName: platform.displayName, roomTitle: entry.title, roomCover: entry.coverURL ?? "",
            userHeadImg: "", liveType: platform.liveType, liveState: nil, userId: "",
            roomId: entry.key.workID, liveWatchedCount: nil
        )
    }

    private func vodCardRoom(_ entry: VodHistoryEntry, originalRoom: LiveModel?) -> LiveModel {
        let episode = entry.metadata.kind == .movie ? "电影" :
            entry.episodeNumber.map { "第\($0)集" } ?? entry.episodeTitle ?? "剧集"
        let progress = entry.completed ? "已看完" : tvPlayerTimeLabel(entry.position)
        let subtitle = originalRoom == nil ? "插件不可用" : "\(episode) · \(progress)"
        return LiveModel(
            userName: entry.title, roomTitle: subtitle, roomCover: entry.coverURL ?? "",
            userHeadImg: "", liveType: originalRoom?.liveType ?? .placeholder, liveState: nil, userId: "",
            roomId: entry.key.workID, liveWatchedCount: nil
        )
    }

    private func openDrama(_ entry: ShortDramaHistoryEntry) {
        guard acceptsHistoryActions, selectedKind == .shortDrama else { return }
        guard let room = entry.room else {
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
        guard let room = vodRoom(for: entry), VodHostRouting.isVod(room) else {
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
        if direction == .up, index < TVFullUILayout.gridColumns { focusSelectedKind() }
    }

    private func focusSelectedKind() {
        focus = .historyKind(selectedKind)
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
