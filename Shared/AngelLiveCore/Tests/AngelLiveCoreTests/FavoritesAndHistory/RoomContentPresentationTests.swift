import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Search sections and poster history")
struct RoomContentPresentationTests {
    private func room(_ source: LiveType, _ id: String, _ category: FavoriteContentCategory? = nil,
                      title: String? = nil) -> LiveModel {
        LiveModel(userName: "", roomTitle: title ?? id, roomCover: "", userHeadImg: "",
                  liveType: source, liveState: nil, userId: "", roomId: id,
                  liveWatchedCount: nil, contentCategory: category)
    }

    @Test("直播卡片只清理完整的主播名尾缀，保留已有分区和原始标题")
    func liveCardTitle() {
        func text(_ title: String, subtitle: String = "小满", live: Bool = true,
                  source: String? = "城市") -> LiveRoomCardText {
            LiveRoomCardText(title: title, host: "小满", subtitle: subtitle, isLive: live, sourceName: source)
        }
        for raw in [" 小满 正在直播\n", "小满正在直播"] {
            #expect(text(raw).title == "小满")
            #expect(text(raw).subtitle == "城市")
            #expect(text(raw, subtitle: "旅行").subtitle == "旅行")
            #expect(text(raw, source: nil).subtitle == "")
            #expect(text(raw, source: "小满").subtitle == "")
            #expect(text(raw, live: false).title == raw)
        }
        #expect(text("小满").subtitle == "城市")
        #expect(text("小满 正在直播 旅行").title == "小满 正在直播 旅行")
        #expect(text("小满  正在直播").title == "小满  正在直播")
        #expect(text("旅途").subtitle == "小满")
    }

    @Test("收藏分段与分组切换保留成员标识，平台重名或重复收藏不会冲突")
    func favoriteListSections() {
        var a = room("source-a", "same")
        a.liveState = LiveState.live.rawValue
        var b = room("source-b", "same")
        b.liveState = LiveState.close.rawValue
        func content(_ rooms: [LiveModel], segment: FavoriteContentSegment = .live,
                     byPlatform: Bool = false) -> FavoriteListContent {
            var groups = rooms.groupedByLiveState()
            if byPlatform {
                for index in groups.indices { groups[index].title = "同名来源" }
            }
            return FavoriteListContent(groups: groups, segment: segment, byPlatform: byPlatform, key: \.id)
        }
        let byStatus = content([a, b])
        let bySource = content([a, b], byPlatform: true)
        #expect(bySource.sections == [.platform("source-a"), .platform("source-b")])
        #expect(Set(byStatus.rooms.keys) == Set(bySource.rooms.keys))
        b.liveState = LiveState.live.rawValue
        let active = content([b, a])
        #expect(active.sections == [.status(LiveState.live.rawValue)])
        #expect(Set(byStatus.rooms.keys) == Set(active.rooms.keys))
        #expect(content([a, a]).rooms.count == 2)
        #expect(content([a], segment: .onDemand).sections == [.posters])
        #expect(content([], segment: .onDemand).items[.placeholder] == [.placeholder])
    }

    @Test("37 个收藏分批回包只原位改字段，前台结束合并重排，增删和切换不等待")
    func favoriteRoomBatches() {
        func content(_ rooms: [LiveModel]) -> FavoriteListContent {
            FavoriteListContent(groups: rooms.groupedByLiveState(), segment: .live, byPlatform: false, key: \.id)
        }
        var rooms = (0..<37).map { index in
            var item = room("source-a", "room-\(index)")
            item.liveState = LiveState.live.rawValue
            return item
        }
        let initial = content(rooms)
        rooms[20] = room("source-a", "room-20", title: "新标题")
        rooms[20].liveState = LiveState.live.rawValue
        let updated = content(rooms)
        #expect(updated.update(from: initial, refreshing: true) == .inPlace)
        for index in [0, 3, 16, 36] {
            rooms[index].liveState = LiveState.close.rawValue
            #expect(content(rooms).update(from: updated, refreshing: true) == .deferRegroup)
        }
        let final = content(rooms)
        #expect(final.update(from: updated, refreshing: false) == .regroup)
        #expect(final.update(from: final, refreshing: false) == .inPlace)
        rooms.removeFirst()
        #expect(content(rooms).update(from: updated, refreshing: true) == .replace)
        let posters = FavoriteListContent(groups: rooms.groupedByLiveState(), segment: .onDemand,
                                          byPlatform: false, key: \.id)
        #expect(posters.update(from: content(rooms), refreshing: true) == .replace)
    }

    @Test("仅纠正静止重排漂移，原生刷新收起、惯性、越顶和高度变化不回写偏移")
    func favoriteViewportRestoration() {
        func view(_ y: CGFloat, top: CGFloat = 150, moving: Bool = false, height: CGFloat = 900) -> FavoriteListViewport {
            FavoriteListViewport(bounds: CGRect(x: 0, y: y, width: 414, height: height),
                                 topInset: top, bottomInset: 34, moving: moving)
        }
        let reading = view(350)
        #expect(reading.offsetToRestore(after: view(410), contentHeight: 3000) == 350)
        #expect(view(-150).offsetToRestore(after: view(-132), contentHeight: 3000) == -150)
        #expect(reading.offsetToRestore(after: reading, contentHeight: 3000) == nil)
        #expect(reading.offsetToRestore(after: view(410, moving: true), contentHeight: 3000) == nil)
        #expect(view(350, moving: true).offsetToRestore(after: view(410), contentHeight: 3000) == nil)
        #expect(view(-210, top: 210).offsetToRestore(after: view(-150), contentHeight: 3000) == nil)
        #expect(view(-190).offsetToRestore(after: view(-150), contentHeight: 3000) == nil)
        #expect(reading.offsetToRestore(after: view(100, height: 414), contentHeight: 3000) == nil)
        #expect(reading.offsetToRestore(after: view(100), contentHeight: 966) == nil)
    }

    @Test("Mixed results retain source identities, original focus indices and stable order within each section")
    func mixedSearch() {
        let rooms = [room("source-a", "same", .live), room("source-b", "same", .shortDrama),
                     room("source-c", "same", .shortDrama), room("source-a", "other"),
                     room("source-c", "other"), room("source-b", "other")]
        var lookups: [LiveType: Int] = [:]
        let sections = RoomSearchSection.sections(for: rooms) { type in
            lookups[type, default: 0] += 1
            return type == "source-a" ? .longVideo : (type == "source-b" ? .live : nil)
        }
        #expect(lookups == ["source-a": 1, "source-b": 1, "source-c": 1])
        #expect(sections.map(\.id) == [.live, .onDemand])
        #expect(sections.map(\.displayTitle) == ["直播", "影视与短剧"])
        #expect(sections.map { $0.items.map(\.index) } == [[1, 4, 5], [0, 2, 3]])
        #expect(Set(sections.flatMap { $0.items.map(\.id) }).count == rooms.count)
        for item in sections.flatMap(\.items) { #expect(item.room == rooms[item.index]) }
    }

    @Test("A single shape needs no extra heading, empty results have no sections")
    func singleShape() {
        let rooms = [room("source-a", "a"), room("source-a", "b")]
        #expect(RoomSearchSection.sections(for: [], installedCategory: { _ in nil }).isEmpty)
        for category in [FavoriteContentCategory.live, .shortDrama, .longVideo] {
            let result = RoomSearchSection.sections(for: rooms) { _ in category }
            #expect(result.map(\.usesPosters) == [category.isOnDemand])
            #expect(result.first?.displayTitle == (category == .live ? "直播" : category == .shortDrama ? "短剧" : "影视"))
            #expect(result.first?.items.map(\.room) == rooms)
        }
    }

    @Test("Rail widths stay readable without altering grid widths")
    func posterRailWidth() {
        let widths: [(PlatformGridDensity, CGFloat, CGFloat)] = [
            (.comfortable, 156, 216), (.standard, 132, 184), (.compact, 112, 156)
        ]
        for (density, lower, upper) in widths {
            let narrow = PosterGridMetrics(containerWidth: 320, isPad: false, isLandscape: false,
                                           density: density, isAccessibilityCategory: false)
            let wide = PosterGridMetrics(containerWidth: 1800, isPad: true, isLandscape: true,
                                         density: density, isAccessibilityCategory: false)
            #expect(narrow.railWidth == lower)
            #expect(wide.railWidth == upper)
            #expect(narrow.itemWidth < narrow.railWidth)
            #expect(wide.itemWidth > wide.railWidth)
        }
    }

    @Test("The history switch and live projection exclude legacy video and explicitly marked offline works")
    @MainActor func liveHistory() throws {
        #expect(HistoryContentKind.allCases.map(\.rawValue) == ["直播", "短剧", "点播"])
        #expect(HistoryContentKind.allCases.map(\.identifier) == ["live", "drama", "vod"])
        let rooms = [room("source-a", "same"), room("source-b", "same"), room("source-c", "same", .shortDrama),
                     room("source-d", "same", .longVideo)]
        let plugin = LiveParseJSPlatform(pluginId: "source-a", liveTypes: ["source-a"], platformName: "Fixture")
        for kind in ["vod", "longVideo", "shortDrama"] {
            let classification = ShortDramaHistoryClassification.make(
                for: rooms, platforms: { ["source-a": plugin] }, installedPluginIDs: { ["source-a"] },
                resolveManifest: { id in
                    let json = """
                    {"pluginId":"\(id)","version":"1.0.0","apiVersion":1,"entry":"index.js","liveTypes":["source-a"],
                     "hostBehavior":{"contentKind":"\(kind)","episodeSelection":"qualityList"}}
                    """
                    return try JSONDecoder().decode(LiveParsePluginManifest.self, from: Data(json.utf8))
                })
            let store = ShortDramaProgressStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            #expect(store.liveHistory(from: rooms, classification: classification) == [rooms[1]])
        }
    }

    @Test("Legacy history prefers the currently selected manifest, falling back to saved categories once per source")
    @MainActor func historyCatalogPriority() throws {
        let rooms = [room("source-a", "a", .longVideo), room("source-a", "b", .shortDrama)]
        let source = LiveParseJSPlatform(pluginId: "source-a", liveTypes: ["source-a"], platformName: "Fixture")
        let store = ShortDramaProgressStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        for available in [true, false] {
            var calls = 0
            let snapshot = ShortDramaHistoryClassification.make(
                for: rooms, platforms: { ["source-a": source] }, installedPluginIDs: { ["source-a"] },
                resolveManifest: { _ in
                    calls += 1
                    if !available { throw CocoaError(.fileReadNoSuchFile) }
                    let json = #"{"pluginId":"source-a","version":"1.0.0","apiVersion":1,"entry":"index.js","liveTypes":["source-a"]}"#
                    return try JSONDecoder().decode(LiveParsePluginManifest.self, from: Data(json.utf8))
                })
            #expect(calls == 1)
            #expect(store.liveHistory(from: rooms, classification: snapshot) == (available ? rooms : []))
        }
    }

    @Test("收藏根页的搜索按钮位于右上工具组，推入页即使继承标签上下文也保留底部搜索")
    func favoriteSearchOwnership() {
        #expect(FavoriteSearchPresentation(inTabView: true, pushed: false) == .trailingGroupFilter)
        #expect(FavoriteSearchPresentation(inTabView: true, pushed: true) == .bottomBarField)
        #expect(FavoriteSearchPresentation(inTabView: false, pushed: true) == .bottomBarField)
        #expect(FavoriteSearchPresentation(inTabView: false, pushed: false) == .bottomBarField)
    }

    @Test("收藏根页打开输入或保留筛选词时高亮，清空并收起后恢复")
    func favoriteFilterHighlight() {
        let root = FavoriteSearchPresentation(inTabView: true, pushed: false)
        #expect(!root.highlightsFilter(isPresented: false, text: ""))
        #expect(root.highlightsFilter(isPresented: true, text: ""))
        #expect(root.highlightsFilter(isPresented: true, text: "直播"))
        #expect(root.highlightsFilter(isPresented: false, text: "直播"))
        #expect(!FavoriteSearchPresentation.bottomBarField.highlightsFilter(isPresented: true, text: "直播"))
    }

    @Test("根页默认无输入框，点击“搜索收藏”后进入编辑，清空仍可继续输入，取消还原初始状态")
    func favoriteFilterEditing() {
        var input = FavoriteSearchInput()
        #expect(!input.isEditing)
        #expect(input.text.isEmpty)
        input.toggleEditing()
        #expect(input.isEditing)
        input.text = "海岸"
        input.text = ""
        #expect(input.isEditing)
        input.text = "夜景"
        input.cancel()
        #expect(input == FavoriteSearchInput())
    }

    @Test("收起空筛选释放焦点，提交非空筛选保留结果，再次打开可修改或取消")
    func favoriteFilterDismissal() {
        var input = FavoriteSearchInput()
        input.toggleEditing()
        input.toggleEditing()
        #expect(input == FavoriteSearchInput())
        input.toggleEditing()
        input.text = "旅行"
        input.endEditing()
        #expect(!input.isEditing)
        #expect(input.text == "旅行")
        input.toggleEditing()
        #expect(input.isEditing)
        #expect(input.text == "旅行")
        input.cancel()
        #expect(input.text.isEmpty)
        #expect(!input.isEditing)
    }

    #if DEBUG
    @Test("Demo arguments are explicit and cannot be combined with an existing history run")
    func launchIsolation() throws {
        #expect(try UITestLaunchConfiguration.current(arguments: ["App"]) == nil)
        var pages = [
            "list", "dramaList", "detail", "player", "favorite", "home", "singleHome", "search", "vodSearch", "history",
            "favorite-pushed", "favorite-root-tab"
        ]
        #if os(iOS)
        pages.append("portrait-live-chat")
        #endif
        #expect(PosterDemoPage.allCases.map(\.rawValue) == pages)
        for page in PosterDemoPage.allCases {
            let arguments = ["App", "-AngelLivePosterDemo", page.rawValue]
            let config = try #require(try UITestLaunchConfiguration.current(arguments: arguments))
            #expect(config.posterPage == page)
            #expect(config.resetsState)
            #expect(try UITestLaunchConfiguration.current(arguments: arguments)?.runID == config.runID)
        }
        for extra in [[], ["unknown"], ["player", "--ui-test-reset"], ["player", "-AngelLiveVodDemo"]] {
            #expect(throws: UITestLaunchConfiguration.ConfigurationError.invalidArguments) {
                try UITestLaunchConfiguration.current(arguments: ["App", "-AngelLivePosterDemo"] + extra)
            }
        }
        #expect(PosterDemoPage.localArtwork(for: URL(string: "https://posters.example.invalid/series.jpg")!) == nil)
    }

    @Test("聊天演示在隔离的直播房间使用本地媒体并保留直播交互")
    func chatDemoPlayback() throws {
        let room = PosterDemoSource.chatRoom
        let sample = URL.temporaryDirectory.appendingPathComponent("sample.mp4")
        let lines = PosterDemoPage.chatPlayback(sample: sample)
        let quality = try #require(lines.first?.qualitys.first)
        #expect(quality.liveType == room.liveType && quality.roomId == room.roomId)
        #expect(room.contentCategory == .live && room.liveState == LiveState.live.rawValue)
        #expect(RoomPlaybackResolver.playableURL(for: quality) == sample)
        #expect(RoomPlaybackResolver.resolvePlan(selectedQuality: quality).isLive)
        #expect(!RoomPlaybackResolver.shouldRefreshPlaybackOnSelection(quality, currentPlayURL: nil))
    }

    @Test("推入和标签根页收藏演示共用 37 个独立在播成员和两个占位标题")
    func liveFavoriteFixture() {
        #expect(PosterDemoPage.allCases.filter(\.usesLiveFavorites) == [.favoritePushed, .favoriteRootTab])
        let rooms = PosterDemoSource.liveFavorites
        #expect(rooms.count == 37)
        #expect(Set(rooms.map(\.id)).count == 37)
        #expect(rooms.allSatisfy { $0.liveState == LiveState.live.rawValue })
        #expect(rooms.filter { $0.roomTitle == "\($0.userName) 正在直播" }.count == 2)
        #expect(rooms.allSatisfy { !($0.userHeadImg.isEmpty || $0.roomCover.isEmpty) })
    }

    @Test("The offline fixtures support real plugin calls for category, home, mixed search and drama playback")
    func offlineCatalog() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try LiveParsePluginStorage(baseDirectory: root)
        try PosterDemoSource.install(in: storage)
        let manager = LiveParsePlugins.makeFixtureManager(storage: storage)
        let home = PluginHomeFeedService(manager: manager)
        var rooms: [LiveModel] = []
        var categories: [LiveType: FavoriteContentCategory] = [:]
        for source in PosterDemoSource.allCases {
            let id = source.rawValue
            let platform = LiveParseJSPlatform(pluginId: id, liveTypes: [source.type], platformName: source.title)
            let resolved = try manager.resolveManifest(pluginId: id)
            let kind = PlatformHostBehavior.presentationKind(for: resolved.manifest)
            categories[source.type] = kind.favoriteCategory
            #expect(kind.usesPosterPresentation == (source != .live))
            if source == .vod { #expect(VodPluginPolicy.isSupported(resolved)) }
            let categories: [LiveMainListModel] = try await manager.callDecodable(pluginId: id, function: "getCategories")
            #expect(categories.first?.subList.first?.id == "all")
            let list: [PluginRoomDTO] = try await manager.callDecodable(pluginId: id, function: "getRooms", payload: ["page": 1])
            let end: [PluginRoomDTO] = try await manager.callDecodable(pluginId: id, function: "getRooms", payload: ["page": 2])
            #expect(end.isEmpty)
            let search: [PluginRoomDTO] = try await manager.callDecodable(pluginId: id, function: "search",
                                                                          payload: ["keyword": "演示", "page": 1])
            #expect(search == list)
            rooms += search.map { $0.toLiveModel(liveType: source.type) }
            let feed = try await home.fetch(platform: platform)
            let section = try #require(feed.sections.first)
            #expect(section.seeAllTarget?.id == "all")
            #expect(section.items.map(\.room) == source.rooms)
            #expect(section.items.first?.room.roomCover == source.rooms.first?.roomCover)
            if source == .drama {
                let url = root.appendingPathComponent("sample.mp4").absoluteString
                let args: [LiveQualityModel] = try await manager.callDecodable(
                    pluginId: id, function: "getPlayback", payload: ["roomId": "work-0", "sampleURL": url])
                let episodes = try ShortDramaCatalog.episodes(pluginID: id, roomID: "work-0", playArgs: args)
                #expect(episodes.count == 8)
                #expect(episodes.first?.quality.url == url)
                #expect(episodes.first?.quality.playbackHints?.isLive == false)
            }
        }
        let sections = RoomSearchSection.sections(for: rooms) { categories[$0] }
        #expect(sections.map { $0.items.count } == [4, 26])
    }

    @Test("The two list demos show all four combinations of badge and progress", arguments: [PosterDemoPage.list, .dramaList])
    @MainActor func posterOverlays(_ page: PosterDemoPage) async throws {
        let configuration = UITestLaunchConfiguration(runID: UUID(), resetsState: true)
        defer {
            configuration.defaults.removePersistentDomain(forName: configuration.defaultsSuiteName)
            try? FileManager.default.removeItem(at: configuration.directory)
        }
        let vod = VodProgressStore(directory: configuration.directory.appendingPathComponent("vod"))
        let drama = ShortDramaProgressStore(directory: configuration.directory.appendingPathComponent("drama"))
        try PosterDemoSource.seed(page: page, history: HistoryModel(defaults: configuration.defaults), drama: drama, vod: vod)
        let source: PosterDemoSource = page == .list ? .vod : .drama
        let lookup = OnDemandProgressLookup(vodStore: vod, shortDramaStore: drama,
                                            pluginIDResolver: { $0.rawValue }, categoryResolver: { $0.contentCategory ?? .live })
        let rooms = Array(source.rooms.prefix(4))
        let summaries = await lookup.lookup(for: rooms)
        #expect(rooms.map { $0.badgeText != nil } == [true, false, false, true])
        #expect(rooms.map { summaries[$0.id]?.fractionWatched != nil } == [true, false, true, false])
    }

    @Test("Both poster shelves sort by playback, keep missing-source records removable and preserve resume after clear")
    @MainActor func history() async throws {
        let configuration = UITestLaunchConfiguration(runID: UUID(), resetsState: true)
        defer {
            configuration.defaults.removePersistentDomain(forName: configuration.defaultsSuiteName)
            try? FileManager.default.removeItem(at: configuration.directory)
        }
        let context = try UITestHistoryContext.prepare(configuration: configuration)
        let vod = context.vodProgress
        await vod.loadHistoryAsync()
        let entries = vod.historyEntries.map(PosterHistoryItem.vod)
        let first = try #require(entries.first)
        let drama = try #require(context.progress.historyEntries.map(PosterHistoryItem.drama).first)
        #expect(entries.map(\.identifier) == ["vod.fixture.vod.work-a", "vod.fixture.vod.work-b"])
        #expect(first.displayRoom.roomTitle == "测试点播 A")
        #expect(first.displayRoom.contentCategory == .longVideo)
        #expect(first.progress.fractionWatched == 14.0 / 60)
        #expect(first.progress.displayText == "看到第 1 集 · 00:14")
        #expect(entries.last?.progress.displayText == "已看到 00:19")
        #expect(drama.progress.fractionWatched == 0.1)
        #expect(drama.progress.displayText == "看到第 1 集 · 00:30")
        #expect(drama.id != first.id)
        let keys = vod.historyEntries.map(\.key)
        try first.remove(drama: context.progress, vod: vod)
        #expect(vod.historyEntries.map(\.key) == Array(keys.dropFirst()))
        try vod.clearHistory()
        #expect(context.progress.historyEntries.count == 2)
        #expect(context.history.watchList.count == 2)
        let restored = try UITestHistoryContext.prepare(configuration: .init(runID: configuration.runID, resetsState: false))
        await restored.vodProgress.loadHistoryAsync()
        #expect(restored.vodProgress.historyEntries.isEmpty)
        for key in keys { #expect(try restored.vodProgress.load(for: key).episodes.count == 1) }
    }
    #endif
}
