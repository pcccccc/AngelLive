import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDependencies

struct RoomSwitcherPanel: View {
    static let drawerRowPadding: CGFloat = 8

    var content: RoomSwitcherListContent
    @Binding var selectedSource: RoomSwitchSource
    var isSheet = false
    var trailingContentInset: CGFloat = 0
    let onSelect: (LiveModel) -> Void
    /// The inline list stays visible when a room is selected.
    let onDismiss: (() -> Void)?

    @Environment(PlayerDrawerInteraction.self) private var drawerInteraction: PlayerDrawerInteraction?
    @State private var coverWidth: CGFloat = 84
    @State private var showProgrammeTime = false
    @State private var bottomSafeInset: CGFloat = 0

    var body: some View {
        panel.onGeometryChange(for: Bool.self) { $0.size.width >= 320 } action: { showProgrammeTime = $0 }
        .onChange(of: content.category.availableSources, initial: true) { _, sources in
            if !sources.contains(selectedSource) { selectedSource = content.category.resolve(selectedSource) }
        }
    }

    @ViewBuilder private var panel: some View {
        if let onDismiss, isSheet {
            NavigationStack {
                panelContent
                    .playerSheetNavigation(Text("换台"), close: onDismiss)
            }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { inset in
                bottomSafeInset = inset
            }
        } else if let onDismiss {
            panelContent
                .environment(\.colorScheme, .dark)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("快速换台")
                .accessibilityActions {
                    Button("关闭换台", action: onDismiss)
                }
        } else {
            panelContent
        }
    }

    private var panelContent: some View {
        let horizontalInset = isSheet ? PlayerChrome.inset : PlayerDetailChrome.inset
        return VStack(spacing: 0) {
            if !isSheet, let onDismiss {
                PlayerDrawerHeader(title: "换台", closeLabel: "关闭换台", centersTitle: true, onClose: onDismiss)
            }
            sourcePicker
                .padding(.horizontal, horizontalInset)
                .padding(.top, isSheet ? 4 : 3)
                .padding(.bottom, 4)
            roomList(horizontalInset: horizontalInset)
        }
    }

    private func roomList(horizontalInset: CGFloat) -> some View {
        let rooms = content.rooms(for: selectedSource)
        let pages = selectedSource == .category ? content.category.pages : nil
        let showsPagination = pages.map { $0.hasMore || $0.isLoading } ?? false
        let isEmpty = rooms.isEmpty && !showsPagination
        let bottomMargin = (isEmpty ? 0 : 16) + (isSheet ? bottomSafeInset : 0)
        let list = ScrollView {
            if isEmpty {
                emptyState
                    .padding(.trailing, isSheet ? 0 : trailingContentInset)
                    .containerRelativeFrame(.vertical)
            } else {
                LazyVStack(spacing: 4) {
                    RoomSwitcherRows(
                        rooms: rooms, currentRoom: content.player.currentRoom,
                        switchingRoomID: content.switchingRoom?.id, failedRoomID: content.failedRoomID,
                        failureMessage: content.failureMessage, category: content.category,
                        showsPagination: showsPagination, coverWidth: coverWidth, showProgrammeTime: showProgrammeTime,
                        trailingContentInset: trailingContentInset, onSelect: onSelect, onDismiss: onDismiss
                    )
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    let rowContentWidth = max(0, width - 2 * Self.drawerRowPadding)
                    coverWidth = min(104, rowContentWidth * 0.28)
                }
                .padding(.horizontal, horizontalInset)
            }
        }
        .id(selectedSource)
        .contentMargins(.top, isEmpty ? 0 : 12, for: .scrollContent)
        .contentMargins(.bottom, bottomMargin, for: .scrollContent)

        return Group {
            if isEmpty {
                list
            } else {
                list.mask {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                            .frame(height: 12)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: 20)
                    }
                }
            }
        }
        .ignoresSafeArea(.container, edges: isSheet ? .bottom : [])
    }

    private var sourcePicker: some View {
        Picker("换台来源", selection: $selectedSource) {
            ForEach(content.category.availableSources, id: \.self) { source in
                Text(source.title).tag(source)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            drawerInteraction?.excludedWindowRect = frame
        }
    }

    private var emptyState: some View {
        AppEmptyStateView(
            icon: selectedSource.emptyStateIcon, tone: .neutral,
            surface: .overlay, title: String(localized: "暂无可切换直播间"),
            message: content.emptyDescription(for: selectedSource), triggerKey: selectedSource
        ) {
            if selectedSource != .category, content.category.availableSources.contains(.category) {
                Button {
                    selectedSource = .category
                } label: {
                    Text("查看当前分区")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 16)
                        .frame(height: 34)
                        .background(isSheet ? Color.primary.opacity(0.10) : Color.white.opacity(0.12), in: Capsule())
                        .frame(minWidth: 88, minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// The sheet host retains its destination. Install the player's bindings in the
// panel and read the observable models when the panel evaluates its body.
struct RoomSwitcherListContent: DynamicProperty {
    let player: RoomInfoViewModel
    let favorites: AppFavoriteModel
    let history: HistoryModel
    let category: RoomSwitcherCategory
    @Binding var historySnapshot: [LiveModel]?
    @Binding var switchingRoom: LiveModel?
    @Binding var failedRoomID: String?
    @Binding var failureMessage: String?

    func rooms(for source: RoomSwitchSource) -> [LiveModel] {
        let currentRoom = player.currentRoom
        return RoomSwitchCandidates.orderedRooms(
            for: source, favorites: source == .favorite ? favorites.liveRoomList : [],
            history: source == .history ? Self.historyRooms(history.watchList, preserving: historySnapshot) : [],
            category: source == .category ? category.rooms : [], includesOnDemand: true
        )
            .map { $0 == currentRoom ? currentRoom : $0 }
            .refreshingDirectStreamTitles()
    }

    // Switching rooms promotes an existing record in watchList. Keep the
    // browsing order while reflecting additions, removals and updated titles.
    static func historyRooms(_ liveRooms: [LiveModel], preserving snapshot: [LiveModel]?) -> [LiveModel] {
        guard let snapshot else { return liveRooms }
        let existing = Set(snapshot.map(\.id))
        let added = liveRooms.filter { !existing.contains($0.id) }
        let latest = Dictionary(liveRooms.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return added + snapshot.compactMap { latest[$0.id] }
    }

    func emptyDescription(for source: RoomSwitchSource) -> String {
        switch source {
        case .favorite: "收藏中没有可切换的房间"
        case .history: "还没有观看记录"
        case .category: "当前分区暂时没有直播间"
        }
    }
}

private struct RoomSwitcherRows: View {
    @Environment(PlayerDrawerInteraction.self) private var drawerInteraction: PlayerDrawerInteraction?
    let rooms: [LiveModel]
    let currentRoom: LiveModel
    let switchingRoomID: String?
    let failedRoomID: String?
    let failureMessage: String?
    let category: RoomSwitcherCategory
    let showsPagination: Bool
    let coverWidth: CGFloat
    let showProgrammeTime: Bool
    let trailingContentInset: CGFloat
    let onSelect: (LiveModel) -> Void
    let onDismiss: (() -> Void)?

    var body: some View {
        ForEach(rooms) { room in
            let isCurrent = room == currentRoom
            let isSwitching = room.id == switchingRoomID
            Button {
                guard drawerInteraction?.blocksButtonActivation != true else { return }
                if isCurrent {
                    onDismiss?()
                } else {
                    onSelect(room)
                }
            } label: {
                RoomSwitcherRow(room: room, coverWidth: coverWidth, showProgrammeTime: showProgrammeTime,
                                trailingContentInset: trailingContentInset,
                                isCurrent: isCurrent, isSwitching: isSwitching,
                                failureMessage: room.id == failedRoomID ? failureMessage : nil)
            }
            .buttonStyle(RoomSwitcherDrawerRowStyle(isCurrent: isCurrent, isPlaylist: room.playlistChannel != nil))
            .foregroundStyle(.primary)
            .disabled(isCurrent ? onDismiss == nil : isSwitching)
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
            .accessibilityValue(isCurrent ? "正在看" : "")
        }

        if showsPagination, let pages = category.pages {
            HStack {
                if let error = pages.paginationError, !pages.isLoading {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Button("重试") {
                        Task { await category.loadMore() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.secondary)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("正在加载更多直播间")
                }
            }
            .frame(maxWidth: .infinity, minHeight: PlayerChrome.controlSize)
            .task(id: rooms.last?.id) {
                guard !pages.isLoading, pages.paginationError == nil else { return }
                await category.loadMore()
            }
        }
    }
}

private struct RoomSwitcherDrawerRowStyle: ButtonStyle {
    @Environment(PlayerDrawerInteraction.self) private var interaction: PlayerDrawerInteraction?
    let isCurrent: Bool
    let isPlaylist: Bool

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        let isPressed = configuration.isPressed && interaction?.blocksButtonActivation != true
        let fill = isCurrent
            ? Color.white.opacity(isPressed ? 0.16 : 0.1)
            : Color.white.opacity(isPressed ? 0.08 : 0)
        if isPlaylist {
            configuration.label
        } else {
            configuration.label
                .padding(RoomSwitcherPanel.drawerRowPadding)
                .background(fill, in: shape)
                .contentShape(shape)
                .animation(.easeOut(duration: 0.1), value: isPressed)
        }
    }
}

private struct RoomSwitcherRow: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let room: LiveModel
    let coverWidth: CGFloat
    let showProgrammeTime: Bool
    let trailingContentInset: CGFloat
    let isCurrent: Bool
    let isSwitching: Bool
    let failureMessage: String?

    var body: some View {
        Group {
            if let channel = room.playlistChannel {
                PlaylistChannelContent(channel: channel, logo: room.roomCover, width: 104) { guide, artwork in
                    PlaylistSwitcherRow(name: room.roomTitle, group: room.userName, guide: guide, artwork: artwork,
                                        showTime: showProgrammeTime, current: isCurrent, switching: isSwitching,
                                        failure: failureMessage)
                }
                .id(channel)
            } else if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    cover
                    detailsAndAccessory
                }
            } else {
                HStack(spacing: 12) {
                    cover
                    detailsAndAccessory
                }
            }
        }
        .padding(.trailing, trailingContentInset)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: trailingContentInset)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var detailsAndAccessory: some View {
        HStack(spacing: trailingContentInset > 0 ? 6 : 12) {
            roomDetails
            accessory
        }
    }

    private var roomDetails: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(room.userName.orDash)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)

            Group {
                if let failureMessage {
                    Text(failureMessage).foregroundStyle(.red)
                } else if room.isDirectStreamRoom {
                    Text(DirectStreamPlatformIdentity.displayName).foregroundStyle(.secondary)
                } else {
                    TranslatedRoomTitle(room.roomTitle.orDash).foregroundStyle(.secondary)
                }
            }
            .font(.footnote)
            .lineLimit(1)

            ZStack(alignment: .leading) {
                // Keep the third text line's intrinsic height when a count is unavailable.
                Text(verbatim: " ").font(.caption).hidden()
                RoomPopularity(count: room.liveWatchedCount, tintsIcon: false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var accessory: some View {
        if isCurrent {
            Image(systemName: "checkmark")
                .font(.footnote.weight(.bold))
                .imageScale(.small)
                .foregroundStyle(PlayerDetailChrome.accent)
                .accessibilityHidden(true)
        } else if isSwitching {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("正在切换直播间")
        }
    }

    private var badge: LocalizedStringKey? {
        switch room.liveState {
        case LiveState.video.rawValue: "回放"
        case LiveState.close.rawValue: "未开播"
        default: nil
        }
    }

    private var cover: some View {
        let coverHeight = coverWidth * 9 / 16
        let decodeSize = CGSize(width: ceil(coverWidth * 1.25), height: ceil(coverHeight * 1.25))
        let url = room.roomCover.isEmpty ? nil : URL(string: room.roomCover)
        return KFImage.downsampled(
            url,
            size: decodeSize,
            displayScale: displayScale,
            liveType: room.liveType
        )
            .placeholder {
                if room.isDirectStreamRoom {
                    Image(systemName: PlatformIconProvider.directStreamSymbol)
                        .foregroundStyle(.secondary)
                } else {
                    Color.primary.opacity(0.05)
                }
            }
            .resizable()
            .scaledToFill()
            .frame(width: coverWidth, height: coverHeight)
            .background(Color.primary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(alignment: .bottomLeading) {
                if let badge {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.52), in: Capsule())
                        .overlay { Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 1 / displayScale) }
                        .padding(4)
                }
            }
            .accessibilityHidden(true)
    }
}

struct RoomActionDock: View {
    let room: LiveModel
    let onOpenSwitcher: (() -> Void)?
    let onClearChat: (() -> Void)?
    var onJumpToLatestChat: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Text(onOpenSwitcher == nil ? "换台" : "聊天")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let onOpenSwitcher { RoomSwitcherOpenButton(action: onOpenSwitcher) }
            MoreActionsButton(
                room: room,
                onClearChat: onClearChat,
                usesDetailPill: true,
                onJumpToLatestChat: onJumpToLatestChat
            )
            .tint(.primary)
            .padding(.leading, -6)
            .padding(.trailing, -6)
        }
        .frame(minHeight: PlayerChrome.controlSize)
        .padding(.horizontal, PlayerDetailChrome.inset)
    }
}

private struct RoomSwitcherOpenButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                KubaiLineIcon(.layers, progress: 0, size: 15, strokeWidth: 2.1, color: .primary)
                    .accessibilityHidden(true)
                Text("换台")
            }
            .font(.footnote.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(minHeight: PlayerDetailChrome.pillHeight)
            .background(PlayerDetailChrome.pillFill, in: Capsule())
            .frame(minWidth: PlayerChrome.controlSize, minHeight: PlayerChrome.controlSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("换台")
    }
}

extension RoomSwitchSource {
    var title: String {
        switch self {
        case .favorite: "收藏"
        case .history: "历史"
        case .category: "分区"
        }
    }

    fileprivate var emptyStateIcon: KubaiIconName {
        switch self {
        case .favorite: .star
        case .history: .history
        case .category: .grid
        }
    }
}
