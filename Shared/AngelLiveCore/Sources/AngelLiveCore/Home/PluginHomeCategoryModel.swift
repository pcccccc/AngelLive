import Foundation
import Observation

public struct PluginHomeCategoryRoute: Hashable, Sendable {
    public let pluginId: String
    public let liveType: LiveType
    public let categoryID: String
    public let parentID: String
    public let title: String
    public let icon: String
    public let biz: String?

    public init(pluginId: String, liveType: LiveType, category: LiveCategoryModel, fallbackTitle: String) {
        self.pluginId = pluginId
        self.liveType = liveType
        categoryID = category.id
        parentID = category.parentId
        title = category.title.isEmpty ? fallbackTitle : category.title
        icon = category.icon
        biz = category.biz
    }
}

@MainActor
@Observable
public final class PluginHomeCategoryModel {
    public private(set) var rooms: [LiveModel] = []
    public private(set) var isLoading = false
    public private(set) var hasMore = true
    public private(set) var errorMessage: String?
    public let route: PluginHomeCategoryRoute

    @ObservationIgnored private var page = 1
    @ObservationIgnored private var activeRefreshTask: Task<Void, Never>?
    @ObservationIgnored private let fetchRooms: @MainActor (PluginHomeCategoryRoute, Int) async throws -> [LiveModel]

    public convenience init(route: PluginHomeCategoryRoute) {
        self.init(route: route) { route, page in
            guard let platform = LiveParseJSPlatformManager.platform(forPluginId: route.pluginId) else {
                throw PluginHomeCategoryUnavailableError()
            }
            let context: [String: Any] = [
                "category": [
                    "id": route.categoryID,
                    "parentId": route.parentID,
                    "title": route.title,
                    "icon": route.icon,
                    "biz": route.biz ?? ""
                ]
            ]
            return try await LiveParseJSPlatformManager.getRoomList(
                platform: platform,
                id: route.categoryID,
                parentId: route.parentID,
                page: page,
                context: context
            )
        }
    }

    init(
        route: PluginHomeCategoryRoute,
        fetchRooms: @escaping @MainActor (PluginHomeCategoryRoute, Int) async throws -> [LiveModel]
    ) {
        self.route = route
        self.fetchRooms = fetchRooms
    }

    isolated deinit {
        activeRefreshTask?.cancel()
    }

    public func load(refresh: Bool) async {
        if refresh {
            if let activeRefreshTask {
                await activeRefreshTask.value
                return
            }
            guard !isLoading else { return }
            let task = Task { @MainActor [weak self] in
                defer { self?.activeRefreshTask = nil }
                await self?.performLoad(refresh: true)
            }
            activeRefreshTask = task
            await task.value
            return
        }
        guard !isLoading, activeRefreshTask == nil else { return }
        await performLoad(refresh: false)
    }

    private func performLoad(refresh: Bool) async {
        guard !isLoading else { return }
        if refresh {
            page = 1
            hasMore = true
            errorMessage = nil
        } else if !hasMore {
            return
        }

        isLoading = true
        defer { isLoading = false }

        do {
            let fetched = try await fetchRooms(route, page)
            try Task.checkCancellation()
            hasMore = !fetched.isEmpty
            if refresh {
                rooms = fetched.removingDuplicates()
            } else {
                rooms = rooms.appendingUnique(contentsOf: fetched)
            }
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch is PluginHomeCategoryUnavailableError {
            errorMessage = "对应内容源已不可用。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func loadMore() async {
        guard !isLoading, hasMore else { return }
        page += 1
        await load(refresh: false)
        if errorMessage != nil {
            page = max(1, page - 1)
        }
    }
}

private struct PluginHomeCategoryUnavailableError: Error {}
