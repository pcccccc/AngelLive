import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Search sections and poster history")
struct RoomContentPresentationTests {
    private func room(_ source: LiveType, _ id: String, _ category: FavoriteContentCategory? = nil) -> LiveModel {
        LiveModel(userName: "", roomTitle: id, roomCover: "", userHeadImg: "",
                  liveType: source, liveState: nil, userId: "", roomId: id,
                  liveWatchedCount: nil, contentCategory: category)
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

    #if DEBUG
    @Test("Demo arguments are explicit and cannot be combined with an existing history run")
    func launchIsolation() throws {
        #expect(try UITestLaunchConfiguration.current(arguments: ["App"]) == nil)
        #expect(PosterDemoPage.allCases.map(\.rawValue) == [
            "list", "dramaList", "detail", "player", "favorite", "home", "singleHome", "search", "vodSearch", "history"
        ])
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
