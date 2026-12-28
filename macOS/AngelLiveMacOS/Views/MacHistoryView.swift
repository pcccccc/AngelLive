//
//  MacHistoryView.swift
//  AngelLiveMacOS
//
//  Created by pc on 11/11/25.
//  Supported by AI助手Claude
//

import SwiftUI
import AngelLiveCore

struct MacHistoryLoadRequest: Equatable {
    let rooms: [LiveModel]
    let catalogRevision: UInt

    func retainedLiveRooms(from visible: [LiveModel]) -> [LiveModel] {
        guard !visible.isEmpty, !rooms.isEmpty else { return [] }
        let knownLiveRooms = Set(visible)
        return rooms.filter { knownLiveRooms.contains($0) }
    }

    func load(using store: ShortDramaProgressStore) async -> ShortDramaHistoryClassification? {
        // 迁移和展示使用同一轮异步分类，避免在主线程重新读取插件清单。
        let snapshot = await store.historyClassificationAsync(for: rooms)
        guard !Task.isCancelled else { return nil }
        await store.loadHistoryAsync(legacyRooms: rooms, classification: snapshot)
        return Task.isCancelled ? nil : snapshot
    }
}

struct MacHistoryView: View {
    @Environment(HistoryModel.self) private var historyModel
    @Environment(AppFavoriteModel.self) private var favoriteModel
    private let catalogRevision: UInt
    @Environment(ToastManager.self) private var toastManager
    @Environment(FullscreenPlayerManager.self) private var fullscreenPlayerManager
    @Environment(\.openWindow) private var openWindow
    @State private var progressStore: ShortDramaProgressStore
    @State private var showClearAlert = false
    @State private var selectedType: HistoryContentKind = .live
    private let vodStore: VodProgressStore
    @State private var liveRooms: [LiveModel] = []
    @State private var classification: ShortDramaHistoryClassification?

    init(progressStore: ShortDramaProgressStore = .shared, vodStore: VodProgressStore = .shared, catalogRevision: UInt = 0) {
        self.vodStore = vodStore
        _progressStore = State(initialValue: progressStore)
        self.catalogRevision = catalogRevision
    }

    private func refreshLiveRooms() {
        guard let classification else { return }
        liveRooms = progressStore.liveHistory(from: historyModel.watchList, classification: classification)
    }
    private var isEmpty: Bool {
        switch selectedType {
        case .live: liveRooms.isEmpty
        case .shortDrama: progressStore.historyEntries.isEmpty
        case .vod: vodStore.historyEntries.isEmpty
        }
    }

    var body: some View {
        let capabilities = favoriteModel.installedOnDemandCapabilities
        let request = MacHistoryLoadRequest(rooms: historyModel.watchList, catalogRevision: catalogRevision)
        VStack(spacing: 0) {
            if capabilities.historyTabs.count > 1 {
                historyTypeNavigator(capabilities.historyTabs)
            }
            GeometryReader { _ in
                if isEmpty {
                    ErrorView.empty(
                        title: "暂无历史记录",
                        message: selectedType.emptyMessage,
                        symbolName: "clock.arrow.circlepath",
                        tint: .secondary,
                        layout: .compact(minHeight: 0)
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("history.empty.\(selectedType.identifier)")
                } else {
                    ScrollView { historyGridView }.id(selectedType)
                }
            }
        }
        .navigationTitle("历史记录")
        .onChange(of: capabilities, initial: true) { _, next in
            showClearAlert = false
            selectedType = next.historySelection(selectedType)
        }
        .toolbar {
            ToolbarItem {
                MacLiveRoomDensityMenu()
            }
            if !isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("清空") { showClearAlert = true }
                        .accessibilityIdentifier("history.clear")
                }
            }
        }
        .alert("清空\(selectedType.rawValue)历史", isPresented: $showClearAlert) {
            Button("取消", role: .cancel) {}
                .accessibilityIdentifier("history.clear.cancel")
            Button("清空", role: .destructive, action: clearCurrentHistory)
                .accessibilityIdentifier("history.clear.confirm")
        } message: {
            Text(selectedType.clearMessage)
        }
        .task(id: selectedType) {
            if selectedType == .vod { await vodStore.loadHistoryAsync() }
        }
        .onChange(of: vodStore.historyWarning) { _, warning in
            if let warning { toastManager.show(icon: "exclamationmark.triangle", message: warning) }
        }
        .task(id: request) {
            guard !Task.isCancelled else { return }
            let showWarning = classification == nil
            classification = nil
            liveRooms = request.retainedLiveRooms(from: liveRooms)
            guard let snapshot = await request.load(using: progressStore),
                  historyModel.watchList == request.rooms else { return }
            classification = snapshot
            refreshLiveRooms()
            if showWarning, let warning = progressStore.historyWarning {
                toastManager.show(icon: "exclamationmark.triangle", message: warning)
            }
        }
        .onDisappear { classification = nil }
        .onChange(of: progressStore.historyRevision) { _, _ in refreshLiveRooms() }
    }

    private func historyTypeNavigator(_ availableTabs: [HistoryContentKind]) -> some View {
        HStack(spacing: 16) {
            ForEach(availableTabs) { kind in
                let isSelected = selectedType == kind
                Button { selectedType = kind } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(kind.rawValue)
                            .font(.body)
                            .fontWeight(isSelected ? .semibold : .regular)
                            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                            .fixedSize()

                        Capsule()
                            .fill(Color.primary)
                            .frame(width: 20, height: 2)
                            .opacity(isSelected ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("history.type.\(kind.identifier)")
                .accessibilityLabel("\(kind.rawValue)历史记录")
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
    }

    private func clearCurrentHistory() {
        do {
            switch selectedType {
            case .live: historyModel.removeHistories(ids: Set(liveRooms.map(\.id)))
            case .shortDrama: try progressStore.clearHistory()
            case .vod: try vodStore.clearHistory()
            }
        } catch {
            toastManager.show(icon: "xmark.circle", message: "清空\(selectedType.rawValue)历史失败，请重试")
        }
    }

    private func poster(_ item: PosterHistoryItem) -> some View {
        let displayRoom = item.displayRoom
        return Button {
            guard let room = item.playbackRoom else {
                toastManager.show(icon: "exclamationmark.triangle", message: "此作品的来源暂不可用，观看进度仍会保留。")
                return
            }
            fullscreenPlayerManager.openRoom(room, openWindow: openWindow)
        } label: {
            MacPosterCard(room: displayRoom, showsSource: true, progress: item.progress,
                          allowsFavoriteActions: displayRoom.liveType != .placeholder) {
                do { try item.remove(drama: progressStore, vod: vodStore) }
                catch { toastManager.show(icon: "xmark.circle", message: "删除记录失败，请重试") }
            }
        }
        .accessibilityIdentifier("history.\(item.identifier)")
        .buttonStyle(MacRoomCardButtonStyle())
        .macRoomCardHoverEffect()
    }

    @ViewBuilder
    private var historyGridView: some View {
        let density = PlatformAppearanceStore.shared.liveRoomDensity(for: .mac)
        let cardWidths = density.macLiveRoomCardWidths
        let column = GridItem(.adaptive(minimum: cardWidths.lowerBound, maximum: cardWidths.upperBound), spacing: 15)
        if selectedType == .live {
            LazyVGrid(columns: [column], spacing: 24) {
                ForEach(liveRooms, id: \.id) { room in
                    HistoryRoomCardButton(room: room) {
                        LiveRoomCard(
                            room: room,
                            maximumCardWidth: cardWidths.upperBound,
                            showsCoverBadge: true,
                            onRemoveFromHistory: { historyModel.removeHistories(ids: [room.id]) }
                        )
                    }
                    .accessibilityIdentifier("history.live.\(room.liveType.rawValue).\(room.roomId)")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        } else {
            MacPosterGrid {
                if selectedType == .shortDrama {
                    ForEach(progressStore.historyEntries) { poster(.drama($0)) }
                } else {
                    ForEach(vodStore.historyEntries) { poster(.vod($0)) }
                }
            }
        }
    }
}

/// 直链历史可以在书签为空时只读回放。只有普通直播需要先检查开播状态。
private struct HistoryRoomCardButton<Content: View>: View {
    let room: LiveModel
    let content: Content
    @Environment(\.openWindow) private var openWindow
    @Environment(FullscreenPlayerManager.self) private var fullscreenPlayerManager
    @Environment(ToastManager.self) private var toastManager
    @State private var isChecking = false
    @State private var liveCheckTask: Task<Void, Never>?
    @State private var liveCheckToken = UUID()

    init(room: LiveModel, @ViewBuilder content: () -> Content) {
        self.room = room
        self.content = content()
    }

    var body: some View {
        Button {
            guard !isChecking else { return }
            if DirectStreamPlatformIdentity.isDirectStream(room.liveType) || MacRoomPlaybackRouting.isOnDemand(room) {
                fullscreenPlayerManager.openRoom(room, openWindow: openWindow)
                return
            }
            isChecking = true
            let token = UUID()
            liveCheckToken = token
            liveCheckTask = Task {
                defer { if liveCheckToken == token { isChecking = false } }
                do {
                    let state = try await ApiManager.getCurrentRoomLiveState(
                        roomId: room.roomId,
                        userId: room.userId,
                        liveType: room.liveType
                    )
                    guard !Task.isCancelled, liveCheckToken == token else { return }
                    if state == .live {
                        fullscreenPlayerManager.openRoom(room, openWindow: openWindow)
                    } else {
                        toastManager.show(icon: "tv.slash", message: "主播已下播")
                    }
                } catch {
                    guard !Task.isCancelled, liveCheckToken == token else { return }
                    // 查询失败时仍然放行，让播放页自行处理错误
                    fullscreenPlayerManager.openRoom(room, openWindow: openWindow)
                }
            }
        } label: {
            content
                .overlay {
                    if isChecking {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(.black.opacity(0.3))
                            ProgressView()
                                .tint(.white)
                        }
                    }
                }
        }
        .buttonStyle(MacRoomCardButtonStyle())
        .macRoomCardHoverEffect()
        .onDisappear(perform: cancelLiveCheck)
    }

    private func cancelLiveCheck() {
        liveCheckToken = UUID()
        liveCheckTask?.cancel()
        liveCheckTask = nil
        isChecking = false
    }
}
