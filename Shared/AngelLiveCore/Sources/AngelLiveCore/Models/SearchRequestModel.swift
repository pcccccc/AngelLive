import Foundation
import Observation

public enum RoomSearchKind: String, Codable, Sendable, Hashable {
    case keyword
    case share

    public static func platformOptions(for liveType: LiveType) -> [Self] {
        var options: [Self] = []
        if PlatformCapability.supports(.shareResolve, for: liveType) {
            options.append(.share)
        }
        if PlatformCapability.supports(.search, for: liveType) {
            options.append(.keyword)
        }
        return options
    }
}

public struct RoomSearchRequest: Sendable, Equatable {
    public let input: String
    public let kind: RoomSearchKind
    public let page: Int
    public let pluginID: String?

    public init(input: String, kind: RoomSearchKind, page: Int, pluginID: String? = nil) {
        self.input = input
        self.kind = kind
        self.page = page
        self.pluginID = pluginID
    }
}

@MainActor
@Observable
public final class SearchRequestModel {
    public private(set) var rooms: [LiveModel] = []
    public private(set) var isLoading = false
    public private(set) var isLoadingMore = false
    public private(set) var error: Error?
    public private(set) var hasSearched = false
    public private(set) var hasMore = false
    public private(set) var authenticationRequiredPluginIDs: [String] = []

    private let fetchOutcome: @MainActor (RoomSearchRequest) async throws -> RoomSearchOutcome
    private let onAccepted: (@MainActor (RoomSearchRequest, [LiveModel]) -> Void)?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var currentRequest: RoomSearchRequest?
    private var currentPage = 0
    private var didLoadFirstPage = false
    var pendingTask: Task<Void, Never>? { task }

    public static func makeLiveModel() -> SearchRequestModel {
        makeLiveModel(fetch: { request in
            switch request.kind {
            case .keyword:
                try await LiveService.searchRoomsWithOutcome(
                    keyword: request.input, page: request.page, pluginID: request.pluginID
                )
            case .share:
                try await LiveService.searchRoomWithShareCodeWithOutcome(
                    shareCode: request.input, pluginID: request.pluginID
                )
            }
        }, recordSearch: { context in
            SupportDiagnosticsService.shared.recordAction(.searched, context: context)
        })
    }

    static func makeLiveModel(
        fetch: @escaping @MainActor (RoomSearchRequest) async throws -> RoomSearchOutcome,
        recordSearch: @escaping @MainActor ([String: String]) -> UUID?
    ) -> SearchRequestModel {
        SearchRequestModel(fetchOutcome: { request in
            let context = request.kind == .keyword
                ? SupportDiagnosticActionContext.search(keyword: request.input, page: request.page, additional: ["searchKind": "keyword"])
                : SupportDiagnosticActionContext.shareSearch(page: request.page)
            let operationID = recordSearch(context)
            do {
                return try await SupportDiagnosticContext.$operationID.withValue(operationID) {
                    try await fetch(request)
                }
            } catch let error as LiveParseError where error.detail.contains("返回结果为空") {
                #if os(iOS)
                Logger.info("搜索无结果", category: .network)
                #endif
                return RoomSearchOutcome(rooms: [])
            }
        }, onAccepted: { request, rooms in
            guard request.kind == .share, let room = rooms.first else { return }
            _ = recordSearch(SupportDiagnosticActionContext.room(
                room, additional: ["searchKind": "share", "entryPoint": "searchResult"]
            ))
        })
    }

    public init(
        fetch: @escaping @MainActor (RoomSearchRequest) async throws -> [LiveModel],
        onAccepted: (@MainActor (RoomSearchRequest, [LiveModel]) -> Void)? = nil
    ) {
        self.fetchOutcome = { request in
            RoomSearchOutcome(rooms: try await fetch(request))
        }
        self.onAccepted = onAccepted
    }

    public init(
        fetchOutcome: @escaping @MainActor (RoomSearchRequest) async throws -> RoomSearchOutcome,
        onAccepted: (@MainActor (RoomSearchRequest, [LiveModel]) -> Void)? = nil
    ) {
        self.fetchOutcome = fetchOutcome
        self.onAccepted = onAccepted
    }

    isolated deinit { task?.cancel() }

    public func submit(input: String, kind: RoomSearchKind, pluginID: String? = nil) {
        let normalized = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            clear()
            return
        }

        invalidateTask()
        rooms = []
        error = nil
        hasSearched = true
        hasMore = false
        authenticationRequiredPluginIDs = []
        currentPage = 0
        didLoadFirstPage = false
        start(RoomSearchRequest(input: normalized, kind: kind, page: 1, pluginID: pluginID), appending: false)
    }

    public func loadMore() {
        guard !isLoading, hasMore, didLoadFirstPage,
              let currentRequest, currentRequest.kind == .keyword else { return }
        start(
            RoomSearchRequest(
                input: currentRequest.input,
                kind: .keyword,
                page: currentPage + 1,
                pluginID: currentRequest.pluginID
            ),
            appending: true
        )
    }

    /// Refreshes the active search query from page 1 without clearing currently visible results.
    /// Concurrent refreshes coalesce onto the in-flight page-1 task and survive transient
    /// SwiftUI `.refreshable` task cancellation.
    public func refresh() async {
        guard let currentRequest else { return }
        if isLoading, currentRequest.page == 1, let existingTask = task {
            await existingTask.value
            return
        }
        invalidateTask()
        error = nil
        hasSearched = true
        start(
            RoomSearchRequest(
                input: currentRequest.input,
                kind: currentRequest.kind,
                page: 1,
                pluginID: currentRequest.pluginID
            ),
            appending: false
        )
        if let activeTask = task {
            await activeTask.value
        }
    }

    public func clear() {
        invalidateTask()
        rooms = []
        error = nil
        hasSearched = false
        hasMore = false
        authenticationRequiredPluginIDs = []
        currentRequest = nil
        currentPage = 0
        didLoadFirstPage = false
    }

    public func cancel() {
        invalidateTask()
        isLoading = false
        isLoadingMore = false
    }

    public func dismissError() {
        error = nil
    }

    public func updateRoomLiveState(id: String, state: String) {
        guard let index = rooms.firstIndex(where: { $0.id == id }) else { return }
        rooms[index].liveState = state
    }

    private func start(_ request: RoomSearchRequest, appending: Bool) {
        let requestGeneration = generation
        currentRequest = request
        isLoading = true
        isLoadingMore = appending
        error = nil
        let fetchOutcome = self.fetchOutcome
        task = Task { [weak self] in
            defer {
                if let self, self.generation == requestGeneration {
                    self.isLoading = false
                    self.isLoadingMore = false
                    self.task = nil
                }
            }
            do {
                let outcome = try await fetchOutcome(request)
                try Task.checkCancellation()
                guard let self, self.generation == requestGeneration else { return }
                let fetched = outcome.rooms
                self.authenticationRequiredPluginIDs = outcome.authenticationRequiredPluginIDs
                if fetched.isEmpty, !outcome.authenticationRequiredPluginIDs.isEmpty {
                    self.hasMore = false
                    if self.rooms.isEmpty {
                        self.error = PluginAuthenticationRequiredError(
                            pluginIDs: outcome.authenticationRequiredPluginIDs
                        )
                    }
                    return
                }
                if appending {
                    self.rooms = self.rooms.appendingUnique(contentsOf: fetched)
                } else {
                    self.rooms = fetched.removingDuplicates()
                }
                self.currentPage = request.page
                self.didLoadFirstPage = self.didLoadFirstPage || request.page == 1
                self.hasMore = request.kind == .keyword && !fetched.isEmpty
                self.onAccepted?(request, fetched)
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled, self.generation == requestGeneration else { return }
                let nsError = error as NSError
                guard !(nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) else { return }
                self.error = error
            }
        }
    }

    private func invalidateTask() {
        generation = UUID()
        task?.cancel()
        task = nil
        isLoading = false
        isLoadingMore = false
    }
}
