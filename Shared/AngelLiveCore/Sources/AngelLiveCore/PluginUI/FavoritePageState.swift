import Observation
import SwiftUI

/// 每个收藏页独立持有筛选状态。成员与直播刷新仍由 AppFavoriteModel 管理。
@MainActor @Observable
public final class FavoritePageState {
    public var segment: FavoriteContentSegment = .live {
        didSet {
            if oldValue != segment { cancelManualRefresh() }
        }
    }
    public var filter: OnDemandFavoriteFilter = .all
    public var sortOrder: OnDemandFavoriteSortOrder = .recentlyWatched
    public private(set) var progressByRoomID: [String: OnDemandFavoriteProgressSummary] = [:]
    @ObservationIgnored private var requestID = 0
    private let lookup: OnDemandProgressLookup
    fileprivate var progressRevision: UInt { lookup.presentationRevision }

    private let installedSourcesOnly: Bool

    public init(lookup: OnDemandProgressLookup = .shared, installedSourcesOnly: Bool = false) {
        self.lookup = lookup
        self.installedSourcesOnly = installedSourcesOnly
    }

    /// iOS 分段随当前可用来源变化。其他宿主仍允许从此入口管理已卸载来源的本地收藏。
    public func categoryTitle(in favorites: AppFavoriteModel) -> String? {
        installedSourcesOnly ? favorites.installedOnDemandCapabilities.title : favorites.onDemandFavoriteTitle
    }

    public func normalize(using favorites: AppFavoriteModel) {
        if categoryTitle(in: favorites) == nil { segment = .live }
        if !favorites.availableOnDemandFilters.contains(filter) { filter = .all }
    }

    public func posters(in favorites: AppFavoriteModel, searchText: String = "", prioritizePinned: Bool = false) -> [LiveModel] {
        let rooms = favorites.onDemandFavorites(filter: filter, searchText: searchText,
                                                 sortOrder: sortOrder, progressByRoomID: progressByRoomID)
        guard prioritizePinned else { return rooms }
        // 稳定排序保留未置顶作品的最近观看或收藏顺序。
        return rooms.sorted { ($0.pinnedAt ?? .distantPast) > ($1.pinnedAt ?? .distantPast) }
    }

    public func reloadProgress(_ favorites: AppFavoriteModel) async {
        guard segment == .onDemand else { return }
        requestID &+= 1
        let requested = requestID
        let summaries = await lookup.lookup(for: favorites.onDemandRoomList)
        guard !Task.isCancelled, requestID == requested, segment == .onDemand else { return }
        if progressByRoomID != summaries { progressByRoomID = summaries }
    }

    public func refresh(_ favorites: AppFavoriteModel) async {
        if segment == .live {
            await favorites.pullToRefresh()
        } else {
            await favorites.syncOnDemandFavorites()
            await reloadProgress(favorites)
        }
    }

    /// 仅代表本页用户发起的刷新。共享模型的自动同步和前台预算外的回包不驱动工具栏。
    public struct ManualRefresh: Equatable, Sendable {
        private let id = UUID()
        let startedAt = Date()

        public func angle(at date: Date) -> Double {
            max(0, date.timeIntervalSince(startedAt)).truncatingRemainder(dividingBy: 1) * 360
        }
    }

    public private(set) var manualRefresh: ManualRefresh?

    /// 手点后又下拉时，模型合并请求，提示由下拉控件接管到收起为止。
    public func beginManualRefresh() -> ManualRefresh {
        let request = ManualRefresh()
        manualRefresh = request
        return request
    }

    public func endManualRefresh(_ request: ManualRefresh) {
        if manualRefresh == request { manualRefresh = nil }
    }

    public func cancelManualRefresh() {
        manualRefresh = nil
    }

    public func refreshFromButton(_ favorites: AppFavoriteModel) async {
        guard manualRefresh == nil, !Task.isCancelled else { return }
        let request = beginManualRefresh()
        defer { endManualRefresh(request) }
        await withTaskCancellationHandler {
            await refresh(favorites)
        } onCancel: {
            // 共享任务可以继续供其他页面使用。本页不等待共享任务的 value 才结束反馈。
            Task { @MainActor [weak self] in self?.endManualRefresh(request) }
        }
    }
}

private struct FavoriteProgressRequest: Equatable {
    let ids: [String]
    let revision: UInt
}

public extension View {
    /// 作品成员或观看进度变化时批量读取快照，不跟随直播轮询重读磁盘。
    func favoritePageUpdates(_ page: FavoritePageState, favorites: AppFavoriteModel,
                             isActive: Bool = true) -> some View {
        let request = isActive && page.segment == .onDemand
            ? FavoriteProgressRequest(ids: favorites.onDemandRoomList.map(\.id), revision: page.progressRevision)
            : nil
        return self
            .onChange(of: page.categoryTitle(in: favorites), initial: true) { _, _ in
                page.normalize(using: favorites)
            }
            .onChange(of: favorites.availableOnDemandFilters) { _, _ in
                page.normalize(using: favorites)
            }
            .task(id: request) {
                guard request != nil else { return }
                await page.reloadProgress(favorites)
            }
    }
}

#if !os(tvOS)
/// 标签根页把底部留给系统标签栏。推入页虽可继承标签上下文，但已隐藏标签栏。
public enum FavoriteSearchPresentation: Equatable, Sendable {
    case trailingGroupFilter, bottomBarField

    public init(inTabView: Bool, pushed: Bool) {
        self = inTabView && !pushed ? .trailingGroupFilter : .bottomBarField
    }

    public func highlightsFilter(isPresented: Bool, text: String) -> Bool {
        self == .trailingGroupFilter && (isPresented || !text.isEmpty)
    }
}

/// 只有编辑期间才挂载收藏根页的输入框。收起保留筛选词，取消恢复完整列表。
public struct FavoriteSearchInput: Equatable, Sendable {
    public var text = ""
    public private(set) var isEditing = false

    public init() {}

    public mutating func toggleEditing() {
        isEditing.toggle()
    }

    public mutating func endEditing() {
        isEditing = false
    }

    public mutating func cancel() {
        self = .init()
    }
}

public enum FavoritePosterHeaderMetrics {
    // 大标题已自带底距。只收回 JX 标题上方整点留白，保留原始行高和指示线坐标。
    public static let segmentTopTrim = floor((CategoryBarMetrics.height - CategoryBarMetrics.titleSize) / 2)
    public static let filterHeight: CGFloat = 32
    public static let hitHeight: CGFloat = 44
    private static let hitInset = (hitHeight - filterHeight) / 2
    public static let segmentSpacing = CategoryBarMetrics.gridTopInset - hitInset
    public static let gridTopInset: CGFloat = 14 - hitInset
    public static let sortIconSize: CGFloat = 12
    public static let sortSpacing: CGFloat = 4
    public static let sortTitleSize: CGFloat = 14
    public static let liveDotDiameter: CGFloat = 6
    public static let liveSpacing: CGFloat = 6
    public static let liveTitleSize: CGFloat = 15
    public static let liveCountSize: CGFloat = 14
    public static let liveTimeSize: CGFloat = 13
    // 分组头自身包含上下留白，右侧刷新按钮使用整行高度。
    public static let liveHeaderHeight = hitHeight
    public static let liveHeaderTop: CGFloat = 16 - CategoryBarMetrics.indicatorOffset
    public static let liveHeaderBottom: CGFloat = 12

    public enum Layout: Equatable, Sendable {
        case segmentsOnly, inlineSort, filterRow

        @MainActor public init(usesPosters: Bool, favorites: AppFavoriteModel) {
            guard usesPosters, !favorites.onDemandRoomList.isEmpty else {
                self = .segmentsOnly
                return
            }
            // 只按实际可见的筛选选项排版，搜索结果为空时仍能改排序和筛选。
            self = favorites.availableOnDemandFilters.count > 1 ? .filterRow : .inlineSort
        }

        public func height(filterRowHeight: CGFloat = hitHeight) -> CGFloat {
            let firstRow = CategoryBarMetrics.height - segmentTopTrim
            guard self == .filterRow else { return firstRow }
            return firstRow + segmentSpacing + max(hitHeight, ceil(filterRowHeight))
        }

        public var posterTopInset: CGFloat {
            self == .filterRow ? gridTopInset : CategoryBarMetrics.gridTopInset
        }
    }
}

#if os(macOS)
public struct FavoriteCategoryControls: View {
    @Bindable private var page: FavoritePageState
    private let favorites: AppFavoriteModel

    public init(page: FavoritePageState, favorites: AppFavoriteModel) {
        self.page = page
        self.favorites = favorites
    }

    public var body: some View {
        if let title = favorites.onDemandFavoriteTitle {
            VStack(spacing: 8) {
                Picker("收藏类型", selection: $page.segment) {
                    ForEach(FavoriteContentSegment.allCases) { segment in
                        Text(segment == .live ? segment.displayTitle : title).tag(segment)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                FavoriteOnDemandControls(page: page, favorites: favorites)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
    }
}
#endif

/// 一级切换由各端提供，影视筛选和排序共用同一份页面状态。
public struct FavoriteOnDemandControls: View {
    @Bindable private var page: FavoritePageState
    private let favorites: AppFavoriteModel

    public init(page: FavoritePageState, favorites: AppFavoriteModel) {
        self.page = page
        self.favorites = favorites
    }

    public var body: some View {
        if page.segment == .onDemand, !favorites.onDemandRoomList.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    filters
                    Spacer(minLength: 0)
                    FavoriteSortMenu(page: page)
                }
                VStack(alignment: .leading, spacing: 8) {
                    ScrollView(.horizontal) { filters }.scrollIndicators(.hidden)
                    FavoriteSortMenu(page: page)
                        #if os(iOS)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        #endif
                }
            }
        }
    }

    @ViewBuilder private var filters: some View {
        let options = favorites.availableOnDemandFilters
        if options.count > 1 {
            HStack(spacing: 6) {
                ForEach(options) { option in
                    let selected = page.filter == option
                    #if os(iOS)
                    Button { page.filter = option } label: {
                        let tint = selected ? Color.accentColor : Color.secondary
                        Text(option.displayTitle)
                            .fontWeight(selected ? .semibold : .regular)
                            .foregroundStyle(tint)
                            .padding(.horizontal, 12)
                            .frame(minHeight: FavoritePosterHeaderMetrics.filterHeight)
                            .background(tint.opacity(0.16), in: Capsule())
                            .frame(minWidth: 44, minHeight: FavoritePosterHeaderMetrics.hitHeight)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    #else
                    Button(option.displayTitle) { page.filter = option }
                        .fontWeight(selected ? .semibold : .regular)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .tint(selected ? Color.accentColor : Color.secondary)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    #endif
                }
            }
            .fixedSize()
        }
    }
}

/// 同行排序与双行筛选共用原生菜单和同一份排序状态。
public struct FavoriteSortMenu: View {
    @Bindable private var page: FavoritePageState

    public init(page: FavoritePageState) {
        self.page = page
    }

    public var body: some View {
        Menu {
            Picker("排序", selection: $page.sortOrder) {
                ForEach(OnDemandFavoriteSortOrder.allCases) { order in
                    Text(order.displayTitle).tag(order)
                }
            }
        } label: {
            #if os(iOS)
            HStack(spacing: FavoritePosterHeaderMetrics.sortSpacing) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: FavoritePosterHeaderMetrics.sortIconSize, weight: .semibold))
                    .accessibilityHidden(true)
                Text(page.sortOrder.displayTitle)
                    .font(.system(size: FavoritePosterHeaderMetrics.sortTitleSize, weight: .medium))
            }
            .foregroundStyle(Color.accentColor)
            .frame(minWidth: FavoritePosterHeaderMetrics.hitHeight,
                   minHeight: FavoritePosterHeaderMetrics.hitHeight, alignment: .trailing)
            .contentShape(.rect)
            #else
            Label(page.sortOrder.displayTitle, systemImage: "arrow.up.arrow.down")
                .labelStyle(.titleAndIcon)
            #endif
        }
        #if os(iOS)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        #endif
        .fixedSize()
    }
}
#endif
