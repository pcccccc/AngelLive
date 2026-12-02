import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

struct RoomSwitcherPanel: View {
    let content: RoomSwitcherListContent
    @Binding var selectedSource: RoomSwitchSource
    var isSheet = false
    let onSelect: (LiveModel) -> Void
    let onDismiss: () -> Void

    var body: some View {
        if isSheet {
            NavigationStack {
                List {
                    Picker("换台来源", selection: $selectedSource) {
                        ForEach(content.category.availableSources, id: \.self) { source in
                            Text(source.title).tag(source)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    Section {
                        RoomSwitcherRows(content: content, coverWidth: 84, isSheet: true, onSelect: onSelect)
                    }
                }
                .id(selectedSource)
                .listStyle(.insetGrouped)
                .playerSheetNavigation(Text("换台"), close: onDismiss)
            }
        } else {
            drawer
        }
    }

    private var drawer: some View {
        VStack(spacing: 0) {
            FullUIPlayerDrawerHeader(title: "换台", closeLabel: "关闭换台", onClose: onDismiss) {
                RoomSwitcherSourceMenu(selection: $selectedSource, sources: content.category.availableSources)
            }

            GeometryReader { geometry in
                ScrollView {
                    RoomSwitcherRows(
                        content: content,
                        coverWidth: RoomSwitcherRows.coverWidth(in: geometry.size.width),
                        onSelect: onSelect
                    )
                    .padding(.horizontal, FullUIPlayerDetailChrome.inset)
                    .padding(.vertical, 8)
                }
                .id(selectedSource)
            }
        }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("快速换台")
        .accessibilityActions {
            Button("关闭换台", action: onDismiss)
        }
    }
}

struct RoomSwitcherListContent {
    let currentRoom: LiveModel
    let favorites: [LiveModel]
    let history: [LiveModel]
    let category: RoomSwitcherCategory
    let source: RoomSwitchSource
    let switchingRoomID: String?
    let failedRoomID: String?
    let failureMessage: String?

    var rooms: [LiveModel] {
        RoomSwitchCandidates.orderedRooms(for: source, favorites: favorites, history: history,
                                          category: category.rooms, includesOnDemand: true)
            .map { $0 == currentRoom ? currentRoom : $0 }
    }

    var emptyDescription: String {
        switch source {
        case .favorite: "收藏中没有其他正在直播的房间"
        case .history: "还没有其他观看记录"
        case .category: "当前分区暂时没有直播间"
        }
    }
}

struct RoomSwitcherRows: View {
    let content: RoomSwitcherListContent
    let coverWidth: CGFloat
    var isSheet = false
    let onSelect: (LiveModel) -> Void

    var body: some View {
        if isSheet {
            rows
        } else {
            LazyVStack(spacing: 8) { rows }
        }
    }

    @ViewBuilder private var rows: some View {
        let rooms = content.rooms
        let pages = content.source == .category ? content.category.pages : nil
        let showsPagination = pages.map { $0.hasMore || $0.isLoading } ?? false
        if rooms.isEmpty && !showsPagination {
            emptyState
        }

        ForEach(rooms) { room in
            let row = RoomSwitcherRow(
                room: room,
                coverWidth: coverWidth,
                isSheet: isSheet,
                isCurrent: room == content.currentRoom,
                isSwitching: room.id == content.switchingRoomID,
                failureMessage: room.id == content.failedRoomID ? content.failureMessage : nil
            )
            if room == content.currentRoom {
                row
            } else {
                Button { onSelect(room) } label: { row }
                    .buttonStyle(.plain)
                    .disabled(room.id == content.switchingRoomID)
            }
        }

        if let pages, showsPagination {
            VStack(spacing: 6) {
                if pages.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("正在加载更多直播间")
                } else {
                    if let error = pages.paginationError {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                    }
                    Button {
                        Task { await content.category.loadMore() }
                    } label: {
                        Text(pages.paginationError == nil ? "加载更多直播间" : "重新加载")
                            .frame(maxWidth: .infinity, minHeight: FullUIPlayerChrome.controlSize)
                            .contentShape(.rect)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: FullUIPlayerChrome.controlSize)
            .task(id: rooms.last?.id) {
                guard !pages.isLoading, pages.paginationError == nil else { return }
                await content.category.loadMore()
            }
        }
    }

    static func coverWidth(in containerWidth: CGFloat) -> CGFloat {
        let rowWidth = containerWidth - 2 * FullUIPlayerDetailChrome.inset
        return min(104, max(0, rowWidth - 16) * 0.28)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: content.source.systemImage)
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("暂无可切换直播间")
                .font(.subheadline.weight(.semibold))
            Text(content.emptyDescription)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 150)
    }
}

private struct RoomSwitcherRow: View {
    @Environment(\.displayScale) private var displayScale
    let room: LiveModel
    let coverWidth: CGFloat
    let isSheet: Bool
    let isCurrent: Bool
    let isSwitching: Bool
    let failureMessage: String?

    private let shape = RoundedRectangle(cornerRadius: 12)
    private let selectionColor = Color(red: 131 / 255, green: 196 / 255, blue: 1)

    var body: some View {
        if isSheet {
            row.accessibilityElement(children: .combine)
        } else {
            row
                .padding(8)
                .frame(minHeight: 76)
                .background(isCurrent ? selectionColor.opacity(0.09) : Color.primary.opacity(0.04), in: shape)
                .overlay {
                    if isCurrent {
                        shape.strokeBorder(selectionColor.opacity(0.32), lineWidth: 1)
                    }
                }
                .contentShape(shape)
                .accessibilityElement(children: .combine)
        }
    }

    private var row: some View {
        HStack(spacing: 12) {
            cover

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(room.userName.orDash)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)

                    Spacer(minLength: 0)

                    if isCurrent {
                        Label("正在看", systemImage: "checkmark")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(isSheet ? Color.accentColor : FullUIPlayerDetailChrome.accent)
                            .fixedSize()
                    } else if isSwitching {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("正在切换直播间")
                    }
                }
                .frame(minHeight: 20)

                Group {
                    if let failureMessage {
                        Text(failureMessage)
                            .foregroundStyle(.red)
                    } else {
                        TranslatedRoomTitle(room.roomTitle.orDash)
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.footnote)
                .lineLimit(1)
                .frame(minHeight: 16)

                FullUIRoomPopularity(count: room.liveWatchedCount)
            }
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .topLeading)
        }
        .contentShape(Rectangle())
    }

    private var cover: some View {
        let coverHeight = coverWidth * 9 / 16
        let decodeSize = CGSize(width: ceil(coverWidth * 1.25), height: ceil(coverHeight * 1.25))
        return KFImage.fullUIDownsampled(URL(string: room.roomCover), size: decodeSize, displayScale: displayScale)
            .placeholder { Color.primary.opacity(0.05) }
            .resizable()
            .scaledToFill()
            .frame(width: coverWidth, height: coverHeight)
            .background(Color.primary.opacity(0.05))
            .clipShape(.rect(cornerRadius: 7))
            .accessibilityHidden(true)
            .overlay(alignment: .bottomLeading) {
                if isCurrent || room.liveState == LiveState.live.rawValue {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(.green)
                            .frame(width: 5, height: 5)
                            .accessibilityHidden(true)
                        Text("直播中")
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.black.opacity(0.85), in: .rect(cornerRadius: 4))
                    .padding(4)
                }
            }
    }
}

struct RoomActionDock: View {
    let room: LiveModel
    let onOpenSwitcher: () -> Void
    let onClearChat: () -> Void
    var onJumpToLatestChat: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Text("聊天")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            RoomSwitcherOpenButton(action: onOpenSwitcher)
            MoreActionsButton(
                room: room,
                onClearChat: onClearChat,
                usesDetailPill: true,
                onJumpToLatestChat: onJumpToLatestChat
            )
            .padding(.leading, -6)
            .padding(.trailing, -6)
        }
        .frame(minHeight: FullUIPlayerChrome.controlSize)
        .padding(.horizontal, FullUIPlayerDetailChrome.inset)
    }
}

private struct RoomSwitcherOpenButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text("换台")
                    .font(.footnote.weight(.semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
            }
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(minHeight: FullUIPlayerDetailChrome.pillHeight)
            .background(FullUIPlayerDetailChrome.pillFill, in: Capsule())
            .frame(minWidth: FullUIPlayerChrome.controlSize, minHeight: FullUIPlayerChrome.controlSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("换台")
    }
}

private struct RoomSwitcherSourceMenu: View {
    @Binding var selection: RoomSwitchSource
    let sources: [RoomSwitchSource]

    var body: some View {
        Menu {
            Picker("来源", selection: $selection) {
                ForEach(sources, id: \.self) { source in
                    Label(source.title, systemImage: source.systemImage)
                        .tag(source)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text("·")
                    .accessibilityHidden(true)
                Text(selection.inlineTitle)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .tint(FullUIPlayerDetailChrome.accent)
        .menuIndicator(.hidden)
        .accessibilityLabel("换台来源")
        .accessibilityValue(selection.inlineTitle)
    }
}

extension RoomSwitchSource {
    var inlineTitle: String {
        switch self {
        case .favorite: "收藏中正在直播"
        case .history: "最近观看"
        case .category: "当前分区"
        }
    }

    var title: String {
        switch self {
        case .favorite: "收藏"
        case .history: "历史"
        case .category: "分区"
        }
    }

    var systemImage: String {
        switch self {
        case .favorite: "star.fill"
        case .history: "clock.arrow.circlepath"
        case .category: "square.grid.2x2.fill"
        }
    }
}
