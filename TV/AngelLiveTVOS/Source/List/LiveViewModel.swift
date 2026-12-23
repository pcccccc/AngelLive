//
//  LiveViewModel.swift
//  SimpleLiveTVOS
//
//  Created by pangchong on 2023/12/14.
//

import Foundation
import SwiftUI
import Observation
import AngelLiveCore
import AngelLiveDependencies

enum LiveRoomListType {
    case live
    case favorite
    case history
    case search
}


@Observable
@MainActor
class LiveViewModel {

    // MARK: - Sidebar 状态
    var isSidebarExpanded: Bool = false
    var expandedCategoryIndices: Set<Int> = []

    //房间列表分类
    var roomListType: LiveRoomListType
    //直播分类
    var liveType: LiveType
    //分类名
    var livePlatformName: String = ""

    //菜单列表
    private(set) var categories: [LiveMainListModel] = []

    // 分类名称和业务 ID 都可能重复。下标与当前目录、分页缓存及焦点共同使用。
    private(set) var selectedMainListIndex = -1
    private(set) var selectedSubListIndex = -1
    var selectedMainListCategory: LiveMainListModel? {
        guard categories.indices.contains(selectedMainListIndex) else { return nil }
        return categories[selectedMainListIndex]
    }
    var selectedCategory: LiveCategoryModel? {
        guard let parent = selectedMainListCategory,
              parent.subList.indices.contains(selectedSubListIndex) else { return nil }
        return parent.subList[selectedSubListIndex]
    }
    var selectedRoomListIndex: Int = -1
    
    //加载状态
    private var storedIsLoading = false
    var isLoading: Bool {
        get {
            if usesCategoryRoomCache, let key = displayedCategoryKey, let model = displayedCategoryModel {
                // 同一次按键返回前就占用请求，覆盖 Task 开始执行前的短暂空隙。
                return categoryTaskTokens[key] != nil || model.isLoading || storedIsLoading
            }
            return storedIsLoading
        }
        set { storedIsLoading = newValue }
    }
    var hasError = false
    var errorMessage = ""
    var errorDetail: String? = nil
    var showErrorDetail = false
    var currentError: Error? = nil
    /// 平台房间列表才按分类缓存。首页、收藏、历史和搜索继续用整表。
    var usesCategoryRoomCache = false

    //直播列表分页
    var subPageNumber = 0
    var subPageSize = 20
    var hasMoreRooms: Bool {
        displayedCategoryModel?.hasMore ?? false
    }
    private var storedRoomList: [LiveModel] = []
    private var categoryModels: [String: CategoryRoomListModel] = [:]
    @ObservationIgnored private var catalogTask: Task<Void, Never>?
    @ObservationIgnored private var categoryTasks: [String: Task<Void, Never>] = [:]
    private var categoryTaskTokens: [String: UUID] = [:]
    private var displayedCategoryKey: String?
    private var catalogResolved = false
    private(set) var platformRoomContentRevision = 0
    var displayedCategoryModel: CategoryRoomListModel? {
        guard let displayedCategoryKey else { return nil }
        return categoryModels[displayedCategoryKey]
    }
    var roomListPhase: RoomListDisplayPhase {
        guard usesCategoryRoomCache else {
            if hasError && storedRoomList.isEmpty { return .failure }
            if !storedRoomList.isEmpty { return .content }
            return storedIsLoading ? .skeleton : .empty
        }
        if let displayedCategoryModel { return displayedCategoryModel.phase }
        if catalogResolved { return .empty }
        return .skeleton
    }
    var displayedRoomError: Error? {
        guard usesCategoryRoomCache, displayedCategoryModel?.phase == .failure else { return nil }
        return displayedCategoryModel?.error
    }
    var isLoadingMoreRooms: Bool {
        usesCategoryRoomCache && (displayedCategoryModel?.isLoadingMore ?? false)
    }
    var roomList: [LiveModel] {
        get {
            if roomListType == .search { return searchRequest.rooms }
            if usesCategoryRoomCache {
                guard let displayedCategoryKey else { return [] }
                return categoryModels[displayedCategoryKey]?.rooms ?? []
            }
            return storedRoomList
        }
        set {
            guard roomListType != .search else { return }
            if usesCategoryRoomCache {
                if let displayedCategoryKey, let model = categoryModels[displayedCategoryKey] {
                    let changed = !model.rooms.isTriviallyIdentical(to: newValue)
                    model.replaceRooms(newValue)
                    if changed {
                        platformRoomContentRevision &+= 1
                    }
                }
                return
            }
            storedRoomList = newValue
        }
    }
    var favoriteRoomList: [LiveModel] = []
    var currentRoom: LiveModel?
    
    //当前选择房间ViewModel
    var roomInfoViewModel: RoomInfoViewModel?
    var shortDramaRoom: LiveModel?
    var vodRoom: LiveModel?

    var isLeftFocused: Bool = false
    
    var loadingText: String = "正在获取内容"
    
    var appViewModel: AppState
    
    //Toast
    var showToast: Bool = false
    var toastTitle: String = ""
    var toastTypeIsSuccess: Bool = false
    var toastOptions = SimpleToastOptions(
        alignment: .topLeading, hideAfter: 1.5
    )
    private var catalogRequestGeneration = UUID()
    private var historyGeneration = UUID()
    let searchRequest = SearchRequestModel.makeLiveModel()

    private struct SearchSources {
        let pluginRevision: UInt
        let playlists: [PlaylistInstance]
        let bookmarks: [StreamBookmark]
    }
    @ObservationIgnored private var submittedSearch: (request: RoomSearchRequest, sources: SearchSources)?
    
    init(roomListType: LiveRoomListType, liveType: LiveType, appViewModel: AppState, shouldLoadData: Bool = true) {
        self.liveType = liveType
        self.roomListType = roomListType
        self.appViewModel = appViewModel
        guard shouldLoadData else { return }
        switch roomListType {
            case .live:
                refreshDisplayedRooms()
            case .history:
                selectedRoomListIndex = 0
                roomList = appViewModel.historyViewModel.watchList
            default:
                break

        }
    }

    isolated deinit {
        catalogTask?.cancel()
        cancelCategoryLoads(except: nil)
    }

    // MARK: - 平台列表

    /// 初次进入、刷新和重试共用入口。空目录没有可刷新的分类，需要重新取目录。
    func refreshDisplayedRooms() {
        guard roomListType == .live, !isLoading else { return }
        if let key = displayedCategoryKey {
            startCategoryLoad(key: key, refresh: true, force: true)
            return
        }

        let generation = UUID()
        catalogRequestGeneration = generation
        livePlatformName = LiveParseTools.getLivePlatformName(liveType)
        usesCategoryRoomCache = true
        isLoading = true
        catalogTask = Task { @MainActor [weak self, liveType] in
            defer {
                if self?.catalogRequestGeneration == generation {
                    self?.isLoading = false
                    self?.catalogTask = nil
                }
            }
            do {
                let fetchedCategories = try await LiveService.fetchCategoryList(liveType: liveType)
                guard let self, !Task.isCancelled, catalogRequestGeneration == generation else { return }
                categories = fetchedCategories
                catalogResolved = true
                hasError = false
                currentError = nil
                expandedCategoryIndices.removeAll()
                if let parent = categories.firstIndex(where: { !$0.subList.isEmpty }) {
                    selectCategory(parentIndex: parent, subIndex: 0)
                }
            } catch {
                guard let self, !Task.isCancelled, catalogRequestGeneration == generation else { return }
                handleError(error)
            }
        }
    }

    @discardableResult
    func selectCategory(parentIndex: Int, subIndex: Int) -> Bool {
        guard categories.indices.contains(parentIndex) else { return false }
        let parent = categories[parentIndex]
        guard parent.subList.indices.contains(subIndex) else { return false }

        usesCategoryRoomCache = true
        selectedMainListIndex = parentIndex
        selectedSubListIndex = subIndex
        selectedRoomListIndex = 0
        let key = "\(parentIndex)-\(subIndex)"
        if displayedCategoryKey != key {
            cancelCategoryLoads(except: key)
        }
        ensureCategoryModel(key: key, parent: parent, subIndex: subIndex)
        displayedCategoryKey = key
        if let cached = categoryModels[key], cached.isCacheFresh {
            roomList = cached.rooms
            hasError = false
            currentError = nil
            isLoading = false
            return true
        }
        startCategoryLoad(key: key, refresh: true, force: false)
        return true
    }

    func loadMoreDisplayedRooms() {
        guard usesCategoryRoomCache, let key = displayedCategoryKey,
              let model = categoryModels[key], model.hasMore, !isLoading else { return }
        if let task = categoryTasks[key], !task.isCancelled { return }
        startCategoryLoad(key: key, refresh: false)
    }

    /// 编辑、删除和最近播放会改变分页顺序。覆盖旧请求，避免异步结果把已删除的房间放回列表。
    func refreshDirectStreamRooms() {
        guard roomListType == .live, DirectStreamPlatformIdentity.isDirectStream(liveType),
              let key = displayedCategoryKey else { return }
        startCategoryLoad(key: key, refresh: true)
    }

    func submitSearch(input: String, kind: RoomSearchKind, pluginID: String? = nil) {
        submittedSearch = (RoomSearchRequest(input: input, kind: kind, page: 1, pluginID: pluginID), searchSources)
        searchRequest.submit(input: input, kind: kind, pluginID: pluginID)
    }

    func clearSearch() {
        submittedSearch = nil
        searchRequest.clear()
    }

    private var searchSources: SearchSources {
        let global = liveType == .placeholder
        let direct = DirectStreamPlatformIdentity.isDirectStream(liveType)
        let playlist = PlaylistPlatformIdentity.isPlaylist(liveType)
        return SearchSources(
            pluginRevision: direct || playlist ? 0 : appViewModel.pluginAvailability.catalogRevision,
            playlists: global || playlist ? PlaylistInstanceStore.shared.all().filter { global || $0.liveType == liveType } : [],
            bookmarks: global || direct ? appViewModel.bookmarkService.currentBookmarksSnapshot() : []
        )
    }

    func refreshSearchSourcesIfNeeded() {
        guard let (query, previous) = submittedSearch, searchRequest.hasSearched else { return }
        let current = searchSources
        // 不向新安装的插件重发此前的查询。
        guard previous.pluginRevision == current.pluginRevision else {
            clearSearch()
            return
        }
        guard query.kind == .keyword else { return }
        // 仅更新最近播放时间时保留搜索结果与分页，避免替换正在呈现播放器的卡片。
        let sameBookmarks = previous.bookmarks.elementsEqual(current.bookmarks) {
            $0.id == $1.id && $0.title == $1.title && $0.url == $1.url
        }
        guard !sameBookmarks || previous.playlists != current.playlists else { return }
        submitSearch(input: query.input, kind: query.kind, pluginID: query.pluginID)
    }

    /// 同步更新历史列表展示数据而不逐条串行轮询所有历史房间；点击房间前由 LiveCardView 实时校验开播状态。
    func setHistoryRooms(_ rooms: [LiveModel]) {
        historyGeneration = UUID()
        let previousByID = Dictionary(roomList.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        roomList = rooms.map { room in
            if let existing = previousByID[room.id], existing.liveState?.isEmpty == false {
                var preserved = room
                preserved.liveState = existing.liveState
                return preserved
            }
            return room
        }
        currentRoom = nil
        selectedRoomListIndex = -1
    }

    func refreshHistoryRooms(_ rooms: [LiveModel]) async {
        let generation = UUID()
        historyGeneration = generation
        roomList = rooms
        currentRoom = nil
        selectedRoomListIndex = -1
        for room in rooms {
            guard !Task.isCancelled, historyGeneration == generation else { return }
            do {
                var updatedRoom = try await ApiManager.fetchLastestLiveInfo(liveModel: room)
                guard !Task.isCancelled, historyGeneration == generation,
                      let index = roomList.firstIndex(where: { $0.id == room.id }) else { return }
                if updatedRoom.liveState?.isEmpty != false { updatedRoom.liveState = "0" }
                // A response for another identity must never replace this record.
                guard updatedRoom.id == room.id else { continue }
                roomList[index] = updatedRoom
            } catch {
                guard !Task.isCancelled, historyGeneration == generation else { return }
                // The saved card remains available; selection retries its live-state query.
            }
        }
    }

    func getLastestHistoryRoomInfo(_ index: Int) {
        isLoading = true
        Task {
            do {
                let fetchedLiveModel = try await ApiManager.fetchLastestLiveInfo(liveModel:roomList[index])
                // 确保在主线程更新UI
                await MainActor.run {
                    var newLiveModel = fetchedLiveModel
                    if newLiveModel.liveState == "" || newLiveModel.liveState == nil {
                        newLiveModel.liveState = "0"
                    }
                    updateList(newLiveModel, index: index)
                }
            } catch {
                await MainActor.run {
                    isLoading = false
                    handleError(error)
                }
            }
        }
    }

    @MainActor func updateList(_ newModel: LiveModel, index: Int) {
        if index < self.roomList.count {
            self.roomList[index] = newModel
        }
    }
    
    @MainActor func createCurrentRoomViewModel(enterFromLive: Bool) {
        guard let currentRoom = self.currentRoom else { return }
        if TVVodRoute.matches(room: currentRoom, appViewModel: appViewModel) {
            roomInfoViewModel = nil
            shortDramaRoom = nil
            vodRoom = currentRoom
            return
        }
        vodRoom = nil
        if TVShortDramaRoute.matches(room: currentRoom, appViewModel: appViewModel) {
            roomInfoViewModel = nil
            shortDramaRoom = currentRoom
            return
        }
        shortDramaRoom = nil
        roomInfoViewModel = RoomInfoViewModel(currentRoom: currentRoom, appViewModel: appViewModel, enterFromLive: enterFromLive, roomType: roomListType)
        roomInfoViewModel?.roomList = roomList
    }
    
    func deleteHistory(index: Int) {
        guard roomList.indices.contains(index) else { return }
        let room = roomList[index]
        appViewModel.historyViewModel.removeHistory(room: room)
        roomList.removeAll { $0 == room }
    }
    
    //MARK: 操作相关
    func showToast(_ success: Bool, title: String, hideAfter: TimeInterval? = 1.5) {
        self.showToast = true
        self.toastTitle = title
        self.toastTypeIsSuccess = success
        self.toastOptions = SimpleToastOptions(
            alignment: .topLeading, hideAfter: hideAfter
        )
    }

    private func ensureCategoryModel(key: String, parent: LiveMainListModel, subIndex: Int) {
        guard categoryModels[key] == nil, parent.subList.indices.contains(subIndex) else { return }
        let subCategory = parent.subList[subIndex]
        let parentBiz = parent.biz
        let liveType = liveType
        categoryModels[key] = CategoryRoomListModel { page in
            do {
                return try await LiveService.fetchRoomList(
                    liveType: liveType,
                    category: subCategory,
                    parentBiz: parentBiz,
                    page: page
                )
            } catch {
                if error is CancellationError { throw error }
                let bridged = error as NSError
                if bridged.domain == NSURLErrorDomain && bridged.code == NSURLErrorCancelled {
                    throw CancellationError()
                }
                if let parseError = error as? LiveParseError, parseError.detail.contains("返回结果为空") {
                    return []
                }
                throw error
            }
        }
    }

    private func startCategoryLoad(key: String, refresh: Bool, force: Bool = true) {
        guard let model = categoryModels[key] else { return }
        if refresh && !force && model.isCacheFresh {
            roomList = model.rooms
            return
        }
        let previous = categoryTasks[key]
        previous?.cancel()
        let generation = catalogRequestGeneration
        let token = UUID()
        categoryTaskTokens[key] = token
        categoryTasks[key] = Task { @MainActor [weak self] in
            defer {
                if self?.categoryTaskTokens[key] == token {
                    self?.categoryTaskTokens[key] = nil
                    self?.categoryTasks[key] = nil
                }
            }
            await previous?.value
            guard !Task.isCancelled,
                  self?.catalogRequestGeneration == generation,
                  self?.categoryTaskTokens[key] == token,
                  self?.displayedCategoryModel === model else { return }
            let previousRooms = model.rooms
            await model.load(refresh: refresh, force: force)
            guard let self, !Task.isCancelled, catalogRequestGeneration == generation,
                  categoryTaskTokens[key] == token, displayedCategoryModel === model else { return }
            if !previousRooms.isTriviallyIdentical(to: model.rooms) {
                platformRoomContentRevision &+= 1
            }
        }
    }

    private func cancelCategoryLoads(except key: String?) {
        for (other, task) in categoryTasks where other != key {
            task.cancel()
        }
    }

    // MARK: - 错误处理

    /// 处理错误并提取详细信息
    func handleError(_ error: Error) {
        self.hasError = true
        self.currentError = error

        if let liveParseError = error as? LiveParseError {
            // 使用用户友好的简短消息
            self.errorMessage = liveParseError.title
            // 存储详细信息供查看
            self.errorDetail = liveParseError.detail
        } else {
            self.errorMessage = error.localizedDescription
            self.errorDetail = nil
        }
    }
}
