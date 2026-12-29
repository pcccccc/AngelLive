//
//  FavoriteView.swift
//  AngelLiveMacOS
//
//  Created by pc on 11/11/25.
//  Supported by AI助手Claude
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies

struct FavoriteView: View {
    let isSelected: Bool
    @Environment(AppFavoriteModel.self) private var viewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = FavoritePageState()
    @State private var searchText = ""
    @State private var isSearching = false
    @State private var contentWidth: CGFloat = 900
    @State private var clockTick = Date()
    @State private var refreshCoordinator = ManualRefreshCoordinator()

    init(isSelected: Bool = true) {
        self.isSelected = isSelected
    }

    private var gridLayout: FavoriteGridLayout {
        let density = PlatformAppearanceStore.shared.liveRoomDensity(for: .mac)
        return FavoriteGridLayout(containerWidth: contentWidth, density: density)
    }

    // 过滤后的房间列表
    private var filteredGroupedRoomList: [FavoriteLiveSectionModel] {
        guard !searchText.isEmpty else {
            return viewModel.liveGroupedRoomList
        }

        let lowercasedSearch = searchText.lowercased()
        return viewModel.liveGroupedRoomList.compactMap { section in
            let filteredRooms = section.roomList.filter { room in
                room.userName.lowercased().contains(lowercasedSearch) ||
                room.roomTitle.lowercased().contains(lowercasedSearch)
            }

            guard !filteredRooms.isEmpty else { return nil }

            var newSection = section
            newSection.roomList = filteredRooms
            return newSection
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            FavoriteCategoryControls(page: page, favorites: viewModel)
            ScrollView {
                content
            }
            .scrollBounceBehavior(.always, axes: .vertical)
            .refreshable {
                await performManualRefresh()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onTapGesture {
                if isSearching {
                    withAnimation(.spring(duration: 0.25)) {
                        isSearching = false
                        searchText = ""
                    }
                }
            }
        }
        .favoritePageUpdates(page, favorites: viewModel, isActive: isSelected)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            // 滚动时可见高度会变化，这里只观察视口宽度，避免滚动触发网格重排。
            guard newWidth > 0, abs(newWidth - contentWidth) >= 1 else { return }
            contentWidth = newWidth
        }
        .navigationTitle("收藏")
        .navigationSubtitle(navigationSubtitleText)
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                MacLiveRoomDensityMenu()
                FavoriteRefreshButton(
                    viewModel: viewModel,
                    page: page,
                    referenceDate: clockTick,
                    isManualRefreshing: refreshCoordinator.isRefreshing,
                    onRefresh: triggerManualRefresh
                )
            }

            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed)
            }

            ToolbarItemGroup(placement: .automatic) {
                // 搜索按钮/搜索框
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .frame(width: isSearching ? nil : 16, height: 16)

                    if isSearching {
                        TextField(page.segment == .onDemand ? "搜索片名或剧名" : "搜索主播名或房间标题", text: $searchText)
                            .textFieldStyle(.plain)
                            .frame(width: 160)

                        if !searchText.isEmpty {
                            Button {
                                searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(width: isSearching ? nil : 36, height: 36)
                .padding(.horizontal, isSearching ? 8 : 0)
                .contentShape(Rectangle())
                .onTapGesture {
                    if !isSearching {
                        withAnimation(.spring(duration: 0.25)) {
                            isSearching = true
                        }
                    }
                }
                .animation(.spring(duration: 0.25), value: isSearching)
            }
        }
        .modifier(
            MacPageRefreshRegistration(
                isSelected: isSelected,
                action: MacPageRefreshAction(id: ObjectIdentifier(viewModel), perform: triggerManualRefresh)
            )
        )
        .task(id: isSelected ? page.segment : nil) {
            guard isSelected, page.segment == .live else { return }
            if viewModel.shouldSync(reason: .pageAppear) {
                await viewModel.syncWithActor(reason: .pageAppear)
            }
            clockTick = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { break }
                clockTick = Date()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.isLoading && viewModel.roomList.isEmpty {
            if page.segment == .onDemand {
                MacPosterGrid {
                    ForEach(0..<24, id: \.self) { _ in MacPosterSkeleton() }
                }
                .shimmering(active: !reduceMotion)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("正在加载")
            } else {
                skeletonView()
            }
        } else if viewModel.shouldShowBlockingCloudError {
            cloudKitErrorView()
        } else if page.segment == .onDemand {
            let rooms = page.posters(in: viewModel, searchText: searchText)
            if rooms.isEmpty {
                emptyStateView()
            } else {
                MacPosterGrid {
                    ForEach(rooms) { room in
                        LiveRoomCardButton(room: room) {
                            MacPosterCard(room: room, showsSource: true, progress: page.progressByRoomID[room.id],
                                          loadsProgress: false)
                        }
                    }
                }
            }
        } else if filteredGroupedRoomList.isEmpty {
            emptyStateView()
        } else {
            favoriteContentView()
        }
    }

    private var navigationSubtitleText: String {
        if page.segment == .onDemand {
            return "共 \(page.posters(in: viewModel, searchText: searchText).count) 部收藏"
        }
        if viewModel.isFavoriteStatusRefreshing {
            return "正在更新直播状态…"
        }
        if let relative = viewModel.relativeLastRefreshText(at: clockTick) {
            return "上次更新：\(relative)"
        }
        return ""
    }

    @ViewBuilder
    private func emptyStateView() -> some View {
        let searching = !searchText.isEmpty
        let title = page.segment == .onDemand ? "未找到相关作品" : "未找到相关主播"
        ErrorView.empty(
            title: searching ? title : "暂无收藏",
            message: searching ? "试试其他关键词，或者清空搜索看看全部收藏内容。" : "在“全部配置”中打开来源，收藏喜欢的内容后，就能在这里找到。",
            symbolName: searching ? "magnifyingglass" : "star",
            tint: .secondary,
            showsBackground: false
        )
        .containerRelativeFrame([.horizontal, .vertical])
    }

    @ViewBuilder
    private func cloudKitErrorView() -> some View {
        ErrorView(
            title: "收藏同步不可用",
            message: viewModel.cloudKitStateString,
            showRetry: true,
            showsBackground: false,
            onRetry: triggerManualRefresh
        )
        .containerRelativeFrame([.horizontal, .vertical])
    }

    private func triggerManualRefresh() {
        refreshCoordinator.trigger {
            await page.refresh(viewModel)
        }
    }

    @MainActor
    private func performManualRefresh() async {
        await refreshCoordinator.refresh {
            await page.refresh(viewModel)
        }
    }
    @ViewBuilder
    private func skeletonView() -> some View {
        LazyVStack(spacing: 20) {
            skeletonLiveSection()
        }
        .padding(.top)
        .padding(.bottom, 80)
        .shimmering()
    }

    @ViewBuilder
    private func skeletonLiveSection() -> some View {
        VStack(alignment: .leading, spacing: 12) {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.gray.opacity(0.3))
                .frame(width: 120, height: 24)
                .padding(.horizontal, 20)

            let layout = gridLayout
            // 收藏按最大宽度确定列数，骨架沿用这一列宽，避免自适应网格额外排入一列。
            LiveRoomSkeletonGrid(
                count: 8,
                minCardWidth: layout.cardWidth.rounded(.down),
                maxCardWidth: layout.maximumCardWidth,
                horizontalSpacing: layout.horizontalSpacing,
                verticalSpacing: layout.verticalSpacing,
                horizontalPadding: layout.horizontalPadding
            )
        }
    }

    @ViewBuilder
    private func favoriteContentView() -> some View {
        let displayList = mergedSections(filteredGroupedRoomList)
        let layout = gridLayout
        let elements = layout.elements(for: displayList)

        // 只使用一个懒加载容器。每行高度由固定卡片宽度和 16:9 封面决定，
        // 避免嵌套 LazyVGrid 在滚动复用时反复估算 section 高度。
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(elements) { element in
                favoriteElementView(element, layout: layout)
            }
        }
        .padding(.bottom, 80)
    }

    /// `FavoriteLiveSectionModel.id` 就是逻辑分组键。同步和状态刷新交叉时如果
    /// 短暂产生了同 ID section，展示层先合并再分行，避免同一个“已下播”标题出现两次。
    /// 房间按 `LiveModel.id` 去重，保留首次出现的顺序。
    private func mergedSections(
        _ sections: [FavoriteLiveSectionModel]
    ) -> [FavoriteLiveSectionModel] {
        var merged: [FavoriteLiveSectionModel] = []
        var sectionIndexByID: [String: Int] = [:]
        var roomIDsBySectionID: [String: Set<String>] = [:]

        for section in sections {
            if let existingIndex = sectionIndexByID[section.id] {
                var seenRoomIDs = roomIDsBySectionID[section.id, default: []]
                let uniqueRooms = section.roomList.filter { room in
                    seenRoomIDs.insert(room.id).inserted
                }
                merged[existingIndex].roomList.append(contentsOf: uniqueRooms)
                roomIDsBySectionID[section.id] = seenRoomIDs
            } else {
                var seenRoomIDs = Set<String>()
                var uniqueSection = section
                uniqueSection.roomList = section.roomList.filter { room in
                    seenRoomIDs.insert(room.id).inserted
                }
                sectionIndexByID[section.id] = merged.count
                roomIDsBySectionID[section.id] = seenRoomIDs
                merged.append(uniqueSection)
            }
        }

        return merged
    }

    private var groupsByPlatform: Bool {
        AngelLiveFavoriteStyle(rawValue: GeneralSettingModel().globalGeneralSettingFavoriteStyle) == .section
    }

    @ViewBuilder
    private func favoriteElementView(
        _ element: FavoriteGridElement,
        layout: FavoriteGridLayout
    ) -> some View {
        switch element {
        case let .header(title, count, isLive, isFirst, liveType):
            let pluginId = SandboxPluginCatalog.platform(for: liveType)?.pluginId ?? liveType.rawValue
            let isRefreshingPlugin = viewModel.refreshingPluginIds.contains(pluginId)
            HStack(alignment: .center, spacing: 8) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(isLive ? Color.green.gradient : Color.gray.gradient)
                    .frame(width: 4, height: 18)

                Text(title)
                    .font(.title2.bold())
                    .foregroundStyle(AppConstants.Colors.primaryText)

                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(.quaternary.opacity(0.5))
                    )

                Spacer()

                if groupsByPlatform {
                    Button {
                        Task { await viewModel.refreshPlugin(pluginId) }
                    } label: {
                        HStack(spacing: 4) {
                            if isRefreshingPlugin {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.trianglehead.2.counterclockwise")
                                    .font(.caption)
                            }
                            Text("刷新本平台")
                                .font(.caption)
                        }
                        .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.borderless)
                    .disabled(isRefreshingPlugin)
                }
            }
            .padding(.horizontal, layout.horizontalPadding)
            .padding(.top, isFirst ? 16 : 32)
            .padding(.bottom, 16)

        case let .roomRow(_, _, rooms, isLastInSection):
            HStack(alignment: .top, spacing: layout.horizontalSpacing) {
                ForEach(rooms) { room in
                    LiveRoomCardButton(room: room) {
                        // 收藏页卡片不再观察整份收藏数组，减少任意房间更新造成的全屏重算。
                        LiveRoomCard(
                            room: room,
                            maximumCardWidth: layout.maximumCardWidth,
                            showsCoverBadge: true,
                            isFavoritedOverride: true
                        )
                        .frame(width: layout.cardWidth, alignment: .leading)
                    }
                    .frame(width: layout.cardWidth)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, layout.horizontalPadding)
            .padding(.bottom, isLastInSection ? 0 : layout.verticalSpacing)
        }
    }
}

private struct FavoriteGridLayout {
    let horizontalPadding: CGFloat
    let horizontalSpacing: CGFloat
    let verticalSpacing: CGFloat
    let maximumCardWidth: CGFloat
    let cardWidth: CGFloat
    let columnCount: Int

    init(containerWidth: CGFloat, density: PlatformGridDensity) {
        let horizontalPadding: CGFloat = 20
        let horizontalSpacing: CGFloat = 15
        let cardWidths = density.macLiveRoomCardWidths
        let minimumCardWidth = cardWidths.lowerBound
        let maximumCardWidth = cardWidths.upperBound
        let availableWidth = max(containerWidth - horizontalPadding * 2, minimumCardWidth)
        let columnsNeededForMaximumWidth = max(
            1,
            Int(ceil((availableWidth + horizontalSpacing) / (maximumCardWidth + horizontalSpacing)))
        )
        let columnsAllowedByMinimumWidth = max(
            1,
            Int(floor((availableWidth + horizontalSpacing) / (minimumCardWidth + horizontalSpacing)))
        )
        let columnCount = min(columnsNeededForMaximumWidth, columnsAllowedByMinimumWidth)

        self.horizontalPadding = horizontalPadding
        self.horizontalSpacing = horizontalSpacing
        self.maximumCardWidth = maximumCardWidth
        verticalSpacing = 24
        self.columnCount = columnCount
        cardWidth = max(
            minimumCardWidth,
            min(
                maximumCardWidth,
                (availableWidth - horizontalSpacing * CGFloat(columnCount - 1)) / CGFloat(columnCount)
            )
        )
    }

    func elements(for sections: [FavoriteLiveSectionModel]) -> [FavoriteGridElement] {
        var result: [FavoriteGridElement] = []

        for (sectionIndex, section) in sections.enumerated() {
            result.append(
                .header(
                    title: section.title,
                    count: section.roomList.count,
                    isLive: section.title == "正在直播",
                    isFirst: sectionIndex == sections.startIndex,
                    liveType: section.type
                )
            )

            let rowCount = Int(ceil(Double(section.roomList.count) / Double(columnCount)))
            for rowIndex in 0..<rowCount {
                let startIndex = rowIndex * columnCount
                let endIndex = min(startIndex + columnCount, section.roomList.count)
                result.append(
                    .roomRow(
                        sectionID: section.id,
                        rowIndex: rowIndex,
                        rooms: Array(section.roomList[startIndex..<endIndex]),
                        isLastInSection: rowIndex == rowCount - 1
                    )
                )
            }
        }

        return result
    }
}

private enum FavoriteGridElement: Identifiable {
    case header(title: String, count: Int, isLive: Bool, isFirst: Bool, liveType: LiveType)
    case roomRow(
        sectionID: String,
        rowIndex: Int,
        rooms: [LiveModel],
        isLastInSection: Bool
    )

    var id: String {
        switch self {
        case let .header(title, _, _, _, _):
            return "header::\(title)"
        case let .roomRow(sectionID, rowIndex, _, _):
            return "row::\(sectionID)::\(rowIndex)"
        }
    }
}

private struct FavoriteRefreshButton: View {
    let viewModel: AppFavoriteModel
    let page: FavoritePageState
    let referenceDate: Date
    let isManualRefreshing: Bool
    let onRefresh: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isActiveRefreshing: Bool {
        isManualRefreshing || (page.segment == .live ? viewModel.isFavoriteStatusRefreshing : viewModel.isCloudSyncing)
    }

    private var showsStaleDot: Bool {
        page.segment == .live && !isActiveRefreshing && viewModel.shouldShowStaleRefreshIndicator(at: referenceDate)
    }

    private var tooltipText: String {
        if isActiveRefreshing {
            return "正在刷新收藏…"
        }
        if page.segment == .onDemand {
            return "同步收藏并刷新观看进度 (⌘R)"
        }
        if showsStaleDot, let relative = viewModel.relativeLastRefreshText(at: referenceDate) {
            return "上次更新：\(relative)，点击或按 ⌘R 刷新收藏"
        }
        return "刷新收藏 (⌘R)"
    }

    var body: some View {
        Button(action: onRefresh) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "arrow.trianglehead.2.counterclockwise")
                    .font(.body)
                    .frame(width: 16, height: 16)
                    .rotationEffect(.degrees(isManualRefreshing && !reduceMotion ? 360 : 0))
                    .animation(
                        isManualRefreshing && !reduceMotion
                            ? .linear(duration: 1).repeatForever(autoreverses: false)
                            : .default,
                        value: isManualRefreshing
                    )

                if showsStaleDot {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                        .offset(x: 3, y: -3)
                        .accessibilityHidden(true)
                }
            }
        }
        .disabled(isActiveRefreshing || viewModel.isLoading)
        .buttonStyle(.plain)
        .frame(width: 36, height: 36)
        .help(tooltipText)
        .accessibilityLabel("刷新收藏")
    }
}

#Preview {
    FavoriteView()
        .environment(AppFavoriteModel())
}
