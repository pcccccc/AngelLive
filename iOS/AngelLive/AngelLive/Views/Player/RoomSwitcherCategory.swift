import AngelLiveCore
import Foundation

@MainActor
protocol RoomSwitcherCategoryPaging: AnyObject {
    var rooms: [LiveModel] { get }
    var hasMore: Bool { get }
    var isLoading: Bool { get }
    var paginationError: String? { get }
    func loadMore() async
}

extension CategoryRoomListModel: RoomSwitcherCategoryPaging {
    var paginationError: String? { error?.localizedDescription }
}

extension PluginHomeCategoryModel: RoomSwitcherCategoryPaging {
    var paginationError: String? { errorMessage }
}

/// The route keeps the originating list across player layout and room changes.
@MainActor
final class RoomSwitcherCategory {
    private let snapshot: [LiveModel]
    let pages: (any RoomSwitcherCategoryPaging)?
    private var pendingPage: Task<Void, Never>?

    init(rooms: [LiveModel] = [], pages: (any RoomSwitcherCategoryPaging)? = nil) {
        snapshot = rooms
        self.pages = pages
    }

    var rooms: [LiveModel] { pages?.rooms ?? snapshot }
    var isAvailable: Bool { !rooms.isEmpty || pages?.hasMore == true || pages?.isLoading == true }

    var availableSources: [RoomSwitchSource] {
        isAvailable ? RoomSwitchSource.allCases : [.favorite, .history]
    }

    func resolve(_ source: RoomSwitchSource) -> RoomSwitchSource {
        source == .category && !isAvailable ? .favorite : source
    }

    @discardableResult
    func loadMore() async -> [LiveModel] {
        guard !Task.isCancelled else { return rooms }
        if let pendingPage {
            await pendingPage.value
            return rooms
        }
        guard let pages, pages.hasMore, !pages.isLoading else { return rooms }
        // The originating grid still uses this page if the player or its drawer closes.
        let task = Task { await pages.loadMore() }
        pendingPage = task
        defer { pendingPage = nil }
        await task.value
        return rooms
    }
}
