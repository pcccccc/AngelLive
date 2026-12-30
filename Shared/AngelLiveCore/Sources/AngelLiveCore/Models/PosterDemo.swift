#if DEBUG
import Foundation

/// Each launch owns a fresh UI-test sandbox. A page never points at the production plugin catalog.
public enum PosterDemoPage: String, Sendable, CaseIterable {
    case list, dramaList, detail, player, favorite, home, singleHome, search, vodSearch, history
    case favoritePushed = "favorite-pushed"
    case favoriteRootTab = "favorite-root-tab"
    #if os(iOS)
    case portraitLiveChat = "portrait-live-chat"
    #endif
    public static var current: Self? { UITestLaunchConfiguration.process?.posterPage }

    var usesLiveFavorites: Bool { self == .favoritePushed || self == .favoriteRootTab }

    public static func localArtwork(for url: URL) -> URL? {
        guard current != nil, let root = UITestLaunchConfiguration.process?.directory,
              url.host == "posters.example.invalid",
              PosterDemoSource.artwork.contains(url.lastPathComponent)
                || (current?.usesLiveFavorites == true && PosterDemoSource.liveArtwork.contains(url.lastPathComponent))
        else { return nil }
        return root.appendingPathComponent("Artwork").appendingPathComponent(url.lastPathComponent)
    }

    public var platform: Platformdescription {
        let source: PosterDemoSource = self == .dramaList ? .drama : .vod
        return Platformdescription(title: source.title, pluginId: source.rawValue, bigPic: "", smallPic: "",
                                   descripiton: "", liveType: source.type)
    }

    public var room: LiveModel {
        #if os(iOS)
        if self == .portraitLiveChat { return PosterDemoSource.chatRoom }
        #endif
        return (self == .player ? PosterDemoSource.drama : .vod).rooms[0]
    }

    public static func chatPlayback(sample: URL) -> [LiveQualityModel] {
        let room = PosterDemoSource.chatRoom
        let quality = LiveQualityDetail(
            roomId: room.roomId, title: "原画", qn: 1, url: sample.absoluteString,
            liveCodeType: .flv, liveType: room.liveType,
            playbackHints: .init(preferredEngines: [.mePlayer], isLive: true, selectionBehavior: .direct)
        )
        return [LiveQualityModel(cdn: "source-a", qualitys: [quality])]
    }
}

enum PosterDemoSource: String, CaseIterable {
    case live = "fixture.live"
    case drama = "fixture.drama"
    case vod = "fixture.vod"

    static let artwork = ["series.jpg", "movie.jpg"] + (1...6).map { "still-\($0).jpg" }
    static let liveArtwork = (1...37).map { "cover-\($0).jpg" }

    static var chatRoom: LiveModel {
        let sample = live.rooms[0]
        return LiveModel(userName: sample.userName, roomTitle: sample.roomTitle,
                         roomCover: sample.roomCover, userHeadImg: sample.roomCover,
                         liveType: sample.liveType, liveState: sample.liveState, userId: sample.userId,
                         roomId: sample.roomId, liveWatchedCount: "3560", contentCategory: .live)
    }

    static var liveFavorites: [LiveModel] {
        let sample = live.rooms[0]
        let base = URL(string: sample.roomCover)!.deletingLastPathComponent()
        let titles = ["沿海漫步", "晴日车站", "暮色港湾", "山城夜话", "林间日记", "旧城散步"]
        return liveArtwork.enumerated().map { index, file in
            let name = "漫游者 \(index + 1)"
            let title = index == 0 || index == liveArtwork.count - 1
                ? "\(name) 正在直播" : "\(titles[index % titles.count]) · \(index + 1)"
            let cover = base.appendingPathComponent(file).absoluteString
            return LiveModel(userName: name, roomTitle: title, roomCover: cover, userHeadImg: cover,
                             liveType: live.type, liveState: LiveState.live.rawValue, userId: "host-\(index)",
                             roomId: "room-\(index)", liveWatchedCount: nil, contentCategory: .live)
        }
    }

    var type: LiveType { LiveType(stringLiteral: rawValue) }
    var title: String {
        switch self {
        case .live: "城市直播"
        case .drama: "短剧集场"
        case .vod: "电影与剧集"
        }
    }

    var rooms: [LiveModel] {
        let titles: [String]
        switch self {
        case .live: titles = ["沿海漫步", "晴日车站", "暮色港湾", "山城夜话"]
        case .drama: titles = ["春天的第九封信", "山海小馆", "凌晨六点的月台", "西风巷", "街角相遇", "印章里的夏天",
                               "启程", "白昼流星", "纸灯", "午后小事", "与旧唱片重逢的那一个雨夜", "蓝色手记", "南岸"]
        case .vod: titles = [VodDemoWork.series.title, VodDemoWork.movie.title, "潮汐之间", "回声列车", "灯塔以北", "北风停驻的地方",
                             "春日散步", "旧照片", "从河流的尽头到群山深处", "向晚", "候鸟", "舷窗外的月亮", "夏至未央"]
        }
        return titles.enumerated().map { index, title in
            let id = "work-\(index)"
            let image = Self.artwork[self == .live ? index + 2 : index % Self.artwork.count]
            let category: FavoriteContentCategory = self == .live ? .live : (self == .drama ? .shortDrama : .longVideo)
            return LiveModel(userName: self == .live ? "漫游者 \(index + 1)" : (self == .drama ? "都市 · 短剧" : "剧情 · 2026"),
                             roomTitle: title, roomCover: "https://posters.example.invalid/\(image)", userHeadImg: "",
                             liveType: type, liveState: self == .live ? LiveState.live.rawValue : nil,
                             userId: "author-\(index)", roomId: id, liveWatchedCount: nil, contentCategory: category,
                             badgeText: category.isOnDemand && index.isMultiple(of: 3) ? (self == .drama ? "全 8 集" : "剧集") : nil)
        }
    }

    /// Ship no plugin bundle. These local fixtures exercise the real list, search and home protocol decoders.
    static func install(in storage: LiveParsePluginStorage, sources: [Self] = allCases) throws {
        for source in sources {
            let directory = storage.pluginVersionDirectory(pluginId: source.rawValue, version: "1.0.0")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var capabilities = ["categories": "available", "rooms": "available", "search": "available", "homeFeed": "available"]
            var manifest: [String: Any] = [
                "pluginId": source.rawValue, "displayName": source.title, "version": "1.0.0",
                "apiVersion": 1, "entry": "index.js", "liveTypes": [source.rawValue]
            ]
            switch source {
            case .live:
                #if os(iOS)
                if PosterDemoPage.current == .portraitLiveChat {
                    capabilities["danmaku"] = "available"
                }
                #else
                break
                #endif
            case .vod:
                capabilities["vod"] = "available"
                manifest["hostBehavior"] = ["contentKind": "vod", "vodSchema": VodProtocol.currentSchema] as [String: Any]
            case .drama:
                capabilities["playback"] = "available"
                manifest["hostBehavior"] = ["contentKind": "shortDrama", "episodeSelection": "qualityList", "orientation": "portrait"]
            }
            manifest["capabilities"] = capabilities
            try JSONSerialization.data(withJSONObject: manifest).write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
            let rooms = String(decoding: try JSONEncoder().encode(source.rooms), as: UTF8.self)
            let script = """
            const rooms = \(rooms);
            const category = {id:"all", parentId:"root", title:"全部", icon:""};
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              getCategories() { return [{id:"root", title:"\(source.title)", icon:"", subList:[category]}]; },
              getRooms({page}) { return page > 1 ? [] : rooms; },
              search({page, keyword}) {
                return page > 1 ? [] : rooms.filter(r => keyword === "演示" || r.roomTitle.includes(keyword));
              },
              getHomeFeed() {
                return {schemaVersion:1, banners:[], sections:[{
                  id:"collection", kind:"rooms", title:"\(source.title)",
                  items:rooms.map(room => ({id:room.roomId, room})), seeAllTarget:{type:"category", category}
                }]};
              },
              getPlayback({roomId, sampleURL}) {
                return [{cdn:"source-a", qualitys:Array.from({length:8}, (_, i) => ({
                  roomId, title:"第 " + (i + 1) + " 集", qn:i + 1, url:sampleURL,
                  liveCodeType:"flv", liveType:"\(source.rawValue)",
                  playbackHints:{isLive:false, preferredEngines:["mePlayer"], selectionBehavior:"direct"}
                }))}];
              }
            };
            """
            try Data(script.utf8).write(to: directory.appendingPathComponent("index.js"), options: .atomic)
        }
    }

    @MainActor static func seed(page: PosterDemoPage, history: HistoryModel,
                                drama: ShortDramaProgressStore, vod: VodProgressStore) throws {
        // On the two list pages, the first four covers exercise both overlays, neither, progress only and badge only.
        func watched(_ index: Int) -> Bool {
            (page != .list && page != .dramaList) || index.isMultiple(of: 2)
        }
        for room in Self.live.rooms { history.addHistory(room: room) }
        for (index, room) in Self.drama.rooms.enumerated() where watched(index) {
            let key = ShortDramaProgressKey(pluginID: room.liveType.rawValue, roomID: room.roomId)
            let number = index % 8 + 1
            let episodeID = ShortDramaCatalog.episodeID(pluginID: key.pluginID, roomID: key.roomID, number: number)
            let date = Date(timeIntervalSince1970: 1_700_000_200 - Double(index * 2))
            let metadata = ShortDramaHistoryMetadata(room: room, episodeID: episodeID, episodeTitle: "第 \(number) 集",
                                                     episodeNumber: number, lastWatchedAt: date)
            try drama.updateEpisode(.init(position: Double(index * 7 % 45 + 9), duration: 60, completed: false, updatedAt: date),
                                    episodeID: episodeID, for: key, historyMetadata: metadata)
            try drama.flush(for: key)
        }
        for (index, room) in Self.vod.rooms.enumerated() where watched(index) {
            try seedVod(room: room, index: index, store: vod)
        }
    }

    @MainActor static func seedVod(room: LiveModel, index: Int, store: VodProgressStore) throws {
        let date = Date(timeIntervalSince1970: 1_700_000_201 - Double(index * 2))
        let key = VodProgressKey(pluginID: room.liveType.rawValue, workID: room.roomId)
        let movie = index == 1
        let season = movie ? VodCatalog.movieSeasonID : "season-a"
        let number = movie ? 1 : index % 6 + 1
        let episode = VodEpisode(pluginID: key.pluginID, workID: key.workID, episodeID: "\(season)-episode-\(number)",
                                 seasonID: season, number: number, title: "第 \(number) 集")
        let metadata = VodHistoryMetadata(title: room.roomTitle, posterURL: room.roomCover,
                                          kind: movie ? .movie : .series, episodeID: episode.id,
                                          episodeNumber: movie ? nil : number, lastWatchedAt: date)
        try store.updateEpisode(.init(position: Double(index * 5 % 40 + 14), duration: 60, completed: false, updatedAt: date),
                                episodeID: episode.id, for: key, historyMetadata: metadata, playbackStarted: true)
        try store.flush(for: key)
    }
}

public extension UITestHistoryContext {
    func preparePosters() async throws {
        guard let page = PosterDemoPage.current else { return }
        _ = try await VodDemoMedia.prepareCatalogArtwork(in: directory.appendingPathComponent("Artwork"))
        await pluginAvailability.checkAvailability()
        favorite.updateFavoriteRefreshCatalog(SandboxPluginCatalog.installedPluginMap())
        try await prepareFavoritePosters(for: page)
        await progress.loadHistoryAsync()
        await vodProgress.loadHistoryAsync()
    }

    private func prepareFavoritePosters(for page: PosterDemoPage) async throws {
        #if os(iOS)
        if page == .portraitLiveChat {
            _ = try await favorite.insertFavorites([PosterDemoSource.chatRoom])
            return
        }
        #endif
        if page.usesLiveFavorites {
            _ = try await favorite.insertFavorites(PosterDemoSource.liveFavorites + PosterDemoSource.drama.rooms.prefix(7))
        } else if page != .singleHome && page != .detail && page != .player {
            let samples = PosterDemoSource.live.rooms.prefix(2) + PosterDemoSource.drama.rooms.prefix(7) + PosterDemoSource.vod.rooms.prefix(7)
            _ = try await favorite.insertFavorites(Array(samples))
        }
    }
}
#endif
