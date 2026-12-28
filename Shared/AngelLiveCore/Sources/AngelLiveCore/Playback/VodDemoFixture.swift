#if DEBUG
import CoreGraphics
import Foundation

public enum VodDemoWork: String, Identifiable, CaseIterable, Sendable {
    case series, movie, longVideo, incompatible

    public static let isEnabled = VodDemoSandbox.isEnabled
    public static let sources: [VodPlaybackSource] = [
        VodPlaybackSource(id: "source-a", title: "线路一"),
        VodPlaybackSource(id: "source-b", title: "线路二")
    ]

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .series: "雾港回声"
        case .movie: "远山来信"
        case .longVideo: "海岬列车"
        case .incompatible: "协议不兼容示例"
        }
    }

    public var categoryTitle: String {
        switch self {
        case .series: "剧集"
        case .movie: "电影"
        case .longVideo: "剧集"
        case .incompatible: "协议诊断"
        }
    }

    public var synopsis: String {
        switch self {
        case .series: "一场海雾，把多年未归的人重新带回港口。"
        case .movie: "一封寄自山间的信，让两位旧友踏上重逢的旅程。"
        case .longVideo: "分集点播演示"
        case .incompatible: "查看插件未提供受支持的点播能力时的提示。"
        }
    }

    public var featuredImage: CGImage? {
        switch self {
        case .series, .longVideo: DemoArtwork.seriesImage
        case .movie: DemoArtwork.movieImage
        case .incompatible: nil
        }
    }

    public var pluginID: String {
        switch self {
        case .series, .movie: VodDemoSandbox.pluginID
        case .longVideo: VodDemoSandbox.longVideoPluginID
        case .incompatible: VodDemoSandbox.unsupportedPluginID
        }
    }

    private var liveType: LiveType { LiveType(stringLiteral: pluginID) }

    public var room: LiveModel {
        LiveModel(userName: "", roomTitle: title, roomCover: "", userHeadImg: "", liveType: liveType,
                  liveState: nil, userId: "", roomId: id, liveWatchedCount: nil)
    }

    public static func matching(_ room: LiveModel) -> Self? {
        guard isEnabled, let work = Self(rawValue: room.roomId), room.liveType.rawValue == work.pluginID else { return nil }
        return work
    }

    public static var launchWork: Self {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-AngelLiveVodDemoWork"),
              let name = args.dropFirst(index + 1).first else { return .series }
        return Self(rawValue: name) ?? .series
    }

    @MainActor
    public func makeModel(progressStore: VodProgressStore) -> VodPlaybackModel {
        makeModel(progressStore: progressStore) { try await VodDemoMedia.shared.prepare() }
    }

    @MainActor
    func makeModel(
        progressStore: VodProgressStore,
        roomOverride: LiveModel? = nil,
        prepareMedia: @escaping @Sendable () async throws -> VodDemoMedia.Files
    ) -> VodPlaybackModel {
        if self == .longVideo,
           let sandbox = try? VodDemoSandbox.current.get(),
           let manifest = try? sandbox.pluginManager.resolveManifest(pluginId: pluginID).manifest,
           VodPluginPolicy.isLongVideoSupported(manifest) {
            let source = VodLongVideoSource(room: room, manifest: manifest, pluginManager: sandbox.pluginManager) {
                let media = try await prepareMedia()
                return ["sampleURL": media.directory.appendingPathComponent("sample.mp4").absoluteString]
            }
            return VodPlaybackModel(dependencies: source.dependencies, progressStore: progressStore)
        }
        return VodPlaybackModel(dependencies: .init(
            loadDetail: {
                guard self == .series || self == .movie else { throw VodCatalogError.unsupportedPlugin }
                let media = try await prepareMedia()
                return detail(media: media, roomOverride: roomOverride)
            },
            resolvePlayback: { detail, episode, sourceID in
                guard self == .series || self == .movie else { throw VodCatalogError.unsupportedPlugin }
                let media = try await prepareMedia()
                let url = media.directory.appendingPathComponent("sample.mp4")
                let subtitles = VodSubtitleFormat.allCases.map {
                    VodExternalSubtitle(subtitleID: $0.rawValue, name: "演示字幕 \($0.rawValue.uppercased())",
                                        language: "zh", format: $0,
                                        url: media.directory.appendingPathComponent("sample.\($0.rawValue)"))
                }
                let json = """
                {"isLive":false,"url":"\(url.absoluteString)"}
                """
                let parsed = try VodCatalog.playback(from: Data(json.utf8), workID: detail.workID, episode: episode,
                                                     liveType: roomOverride?.liveType ?? liveType)
                return VodResolvedPlayback(
                    workID: detail.workID, episodeID: episode.id, rawEpisodeID: episode.episodeID,
                    sourceID: sourceID ?? Self.sources.first?.id, sources: Self.sources,
                    url: url, quality: parsed.quality, subtitles: subtitles,
                    introMarker: self == .series ? .init(kind: .intro, start: 0, end: 8) : nil,
                    creditsMarker: self == .series ? .init(kind: .credits, start: 50, end: 60) : nil
                )
            },
            loadSources: { _, _ in Self.sources }
        ), progressStore: progressStore)
    }

    private static let firstSeason: [(title: String, synopsis: String)] = [
        ("末班渡船", "阿岑赶上停航前的最后一班船，父亲留下的提灯却已有人点亮。"),
        ("空船归港", "一艘无人认领的渔船随潮进港，船舱里还晾着她小时候的雨衣。"),
        ("灯下海图", "修灯人揭开旧海图的一角，背面记着一串与航道无关的日期。"),
        ("逆流的纸船", "卖鱼女孩把纸船放进排水沟，带阿岑找到了被石阶封住的旧水门。"),
        ("崖上的车灯", "天亮前两束车灯停在海崖边，司机交给她一卷受潮的录音带。"),
        ("少一束光", "阿岑整夜数着塔灯，终于听清录音里那句藏在第三次停顿中的呼喊。"),
        ("寄存处", "渡口清退无人领取的行李，一只藤箱的钥匙恰好挂在父亲的灯柄上。"),
        ("船底的名字", "老船匠刮去藤箱木板上的黑漆，认出那是从一艘旧救生艇上拆下的。"),
        ("迟到的潮汐表", "寄往灯塔的信晚了十九年，信里的潮汐表比港务所的记录早了一小时。"),
        ("退潮时分", "海水从石阶退尽，阿岑第一次走到了童年照片中那扇蓝门前。"),
        ("借宿的人", "蓝门里住着一位失明的报务员，他凭脚步声把阿岑错认成了母亲。"),
        ("静默频道", "修好的短波机收到三声敲击，报务员坚持要等到次日同一刻再回话。"),
        ("雨棚下的座位", "避雨的旧船员围坐一桌，直到女孩多摆了一副碗筷才有人肯讲那一夜。"),
        ("雾线以外", "阿岑随船驶过禁航浮标，在另一侧岛岸看见一排仍有人修补的渔网。"),
        ("两本值班簿", "岛上塔楼留着另一本值班簿，同一处涂改下竟是两个不同的签名。"),
        ("水门重开", "暴雨淹没低街，阿岑必须在保住旧信和打开水门之间作出选择。"),
        ("回程票", "山口司机翻出夹在遮阳板后的渡船票，承认自己当年接走过一个孩子。"),
        ("灯罩的裂纹", "换下的灯罩在墙上投出双影，让所有人记错的第二座灯塔有了解释。"),
        ("潮音室", "阿岑在废弃广播室接通旧话筒，邀请当年的乘客留下各自听见的最后一句话。"),
        ("最后一网", "老船匠将封存多年的渔网抛进雾湾，这次等在船尾的是整条街的人。"),
        ("未寄出的回信", "阿岑拼好从网中捞起的铁盒，读到了母亲写给每一户人家的回信。"),
        ("港口晨钟", "复航那天，阿岑把父亲的灯交到新船长手里，自己留在岸上敲响晨钟。")
    ]

    private static let secondSeason: [(title: String, synopsis: String)] = [
        ("冬日里程碑", "入冬后的第一辆邮车带来一张山路照片，照片背面约她去见当年的孩子。"),
        ("对岸有灯", "海峡两端的灯同时亮起，阿岑终于把那盒回信交给了最后一位收信人。")
    ]

    private func detail(media: VodDemoMedia.Files, roomOverride: LiveModel?) -> VodWorkDetail {
        let source = roomOverride?.liveType.rawValue ?? pluginID
        let workID = roomOverride?.roomId ?? id
        let first = VodSeason(id: "season-a", number: 1, title: "第一季")
        let second = VodSeason(id: "season-b", number: 2, title: "第二季")
        let seasons = self == .series ? [first, second] : [
            VodSeason(id: VodCatalog.movieSeasonID, number: 1, title: "电影")
        ]
        let stories = self == .series ? [Self.firstSeason, Self.secondSeason]
            : [[(title: title, synopsis: "末班车开走后，两个循信而来的人在山间小站认出了彼此的笔迹。")]]
        let episodes = zip(seasons, stories).flatMap { season, stories in
            stories.enumerated().map { index, story in
                let number = index + 1
                let still = self == .movie ? 2 : (index + (season == second ? Self.firstSeason.count : 0)) % 6 + 1
                return VodEpisode(
                    pluginID: source, workID: workID, episodeID: "\(season.id)-episode-\(number)",
                    seasonID: season.id, number: number, title: story.title, durationHint: 60,
                    stillURL: media.directory.appendingPathComponent("still-\(still).jpg").absoluteString,
                    synopsis: story.synopsis
                )
            }
        }
        return VodWorkDetail(
            pluginID: source, workID: workID, title: roomOverride?.roomTitle ?? title, kind: self == .series ? .series : .movie,
            synopsis: synopsis,
            posterURL: media.directory.appendingPathComponent("\(id).jpg").absoluteString,
            backdropURL: media.directory.appendingPathComponent("\(id)-hero.jpg").absoluteString,
            year: 2026, seasons: seasons, hasExplicitSeasons: self == .series, episodes: episodes
        )
    }
}

nonisolated enum DemoArtwork {
    // The declaration order is the shot order in the video and the episode rotation.
    private enum Scene: CaseIterable {
        case ferry, mountainTrain, chart, paperBoat, cliffRoad, lighthouse

        var palette: [UInt32] {
            switch self {
            case .ferry: [0x273853, 0xF5A383, 0x1F4860]
            case .mountainTrain: [0x80628F, 0xFFD69B, 0xEB9372]
            case .chart: [0x715038, 0x39252B, 0x170F21]
            case .paperBoat: [0x81DFDB, 0x188799, 0x113757]
            case .cliffRoad: [0x191C4A, 0x9C75A4, 0xEC9273]
            case .lighthouse: [0x133855, 0x9CCFC7, 0x09475C]
            }
        }
    }

    static let seriesImage = render(.lighthouse, width: 1280, height: 720)
    static let movieImage = render(.mountainTrain, width: 1280, height: 720)
    static var seriesPoster: CGImage? { render(.lighthouse, width: 720, height: 1080) }
    static var moviePoster: CGImage? { render(.mountainTrain, width: 720, height: 1080) }

    static func stills(width: Int, height: Int) -> [CGImage?] {
        Scene.allCases.map { render($0, width: width, height: height) }
    }

    private static func render(_ scene: Scene, width: Int, height: Int) -> CGImage? {
        func color(_ rgb: UInt32, _ alpha: CGFloat = 1) -> CGColor {
            CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: alpha)
        }
        let space = CGColorSpaceCreateDeviceRGB()
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let sky = CGGradient(colorsSpace: space, colors: scene.palette.map { color($0) } as CFArray,
                                   locations: [0, 0.55, 1]) else { return nil }

        // Frame the tower and train in portrait without stretching the landscape.
        let scale = CGFloat(height) / 270
        let center: CGFloat = width < height ? 300 : 240
        canvas.translateBy(x: CGFloat(width) / 2 - center * scale, y: CGFloat(height))
        canvas.scaleBy(x: scale, y: -scale)
        canvas.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: 270), options: [])

        func rect(_ rgb: UInt32, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, alpha: CGFloat = 1) {
            canvas.setFillColor(color(rgb, alpha))
            canvas.fill(CGRect(x: x, y: y, width: w, height: h))
        }
        func disc(_ rgb: UInt32, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat, alpha: CGFloat = 1) {
            canvas.setFillColor(color(rgb, alpha))
            canvas.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        }
        func polygon(_ rgb: UInt32, _ points: (CGFloat, CGFloat)..., alpha: CGFloat = 1) {
            canvas.setFillColor(color(rgb, alpha))
            canvas.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
            canvas.fillPath()
        }
        func ripples(from y: CGFloat) {
            for i in 0..<48 {
                rect(0xDAFFFF, CGFloat(i * 97 % 480), y + CGFloat(i * 19 % 100),
                     CGFloat(8 + i * 7 % 37), 1.3, alpha: 0.28)
            }
        }

        switch scene {
        case .ferry:
            disc(0xFFF0BC, 145, 114, 38)
            polygon(0x6D7280, (0, 95), (59, 112), (135, 149), (210, 138), (302, 158), (0, 158))
            polygon(0x41516B, (291, 158), (409, 112), (480, 124), (480, 158))
            rect(0x1F4860, 0, 158, 480, 112, alpha: 0.48)
            ripples(from: 163)
            for i in 0..<10 {
                rect(0xFAD99B, 124 + CGFloat(i % 3) * 6, 161 + CGFloat(i * 7), 42 - CGFloat(i * 3), 2, alpha: 0.6)
            }
            rect(0x182A41, 230, 119, 11, 28)
            rect(0x182A41, 281, 107, 2, 32)
            disc(0xFFE49C, 282, 106, 3)
            rect(0x243853, 264, 129, 43, 13)
            rect(0x182A41, 210, 142, 109, 23)
            for i in 0..<8 { rect(0xFFE49C, 218 + CGFloat(i * 12), 147, 7, 7) }
            polygon(0x102134, (185, 161), (349, 156), (330, 182), (201, 182))
        case .mountainTrain:
            disc(0xFFF3CD, 310, 74, 37)
            polygon(0xA87588, (0, 125), (98, 49), (180, 112), (235, 69), (360, 161), (0, 206))
            polygon(0xFFF1E0, (194, 101), (235, 69), (269, 94), (239, 87), (231, 98), (220, 90))
            polygon(0x675674, (0, 127), (157, 182), (316, 136), (410, 67), (480, 115), (480, 270), (0, 270))
            polygon(0x363951, (0, 115), (97, 147), (328, 228), (480, 138), (480, 270), (0, 270))
            for i in 0..<7 { rect(0x24273F, 60 + CGFloat(i * 62), 162, 9, 110) }
            rect(0x24273F, 0, 157, 480, 8)
            for x: CGFloat in [198, 251, 304] {
                rect(0xA64236, x, 137, 51, 20)
                rect(0xFBCA84, x, 150, 51, 3)
                for i in 0..<4 { rect(0xFFF4C8, x + 4 + CGFloat(i * 12), 141, 7, 6) }
            }
            polygon(0x191D33, (0, 157), (154, 209), (300, 252), (480, 183), (480, 270), (0, 270))
        case .chart:
            polygon(0xE7CA8B, (28, 64), (369, 4), (430, 216), (71, 269))
            polygon(0xBB9D6C, (153, 42), (259, 23), (310, 234), (194, 251), alpha: 0.55)
            polygon(0x5B8277, (75, 95), (154, 69), (211, 106), (157, 134), (129, 183), (100, 160))
            polygon(0x5B8277, (180, 198), (235, 155), (282, 169), (258, 212))
            for i in 0..<12 {
                disc(0x993F2A, 118 + CGFloat(i * 13), 187 - CGFloat(i * 9), 2)
            }
            disc(0x382638, 338, 148, 75, alpha: 0.25)
            disc(0xC48F48, 333, 141, 74)
            disc(0x183B46, 333, 141, 66)
            disc(0xF5E3BD, 333, 141, 55)
            polygon(0xBA463D, (305, 93), (349, 132), (317, 150))
            polygon(0x2F5660, (361, 189), (317, 150), (349, 132))
            disc(0xD19D55, 333, 141, 7)
        case .paperBoat:
            ripples(from: 66)
            ripples(from: 169)
            polygon(0x0A3A5B, (128, 181), (338, 181), (381, 202), (206, 216), alpha: 0.45)
            polygon(0xCEE0D9, (90, 117), (235, 156), (373, 109), (306, 183), (155, 183))
            polygon(0xFFF6D7, (168, 149), (249, 60), (294, 153))
            polygon(0xE2BE9C, (249, 60), (294, 153), (265, 159))
            polygon(0xF8CD9A, (90, 117), (306, 183), (155, 183))
            polygon(0xFFF9DF, (373, 109), (306, 183), (155, 183))
        case .cliffRoad:
            disc(0xFFE6B0, 119, 81, 25)
            polygon(0x534878, (0, 137), (151, 168), (330, 84), (480, 99), (480, 270), (0, 270))
            polygon(0x18223F, (0, 190), (156, 151), (324, 131), (480, 56), (480, 270), (0, 270))
            polygon(0x4A4565, (0, 270), (285, 141), (324, 141), (270, 270))
            polygon(0x131431, (267, 142), (276, 119), (315, 119), (325, 142))
            rect(0x131431, 263, 132, 66, 18)
            for x: CGFloat in [274, 318] {
                polygon(0xFFD08A, (x, 137), (x - 260, 270), (x - 66, 270), alpha: 0.4)
                disc(0xFFF5C4, x, 139, 6)
            }
        case .lighthouse:
            polygon(0x658991, (0, 125), (77, 103), (203, 154), (277, 165), (0, 165))
            rect(0x1B5469, 0, 165, 480, 105, alpha: 0.5)
            ripples(from: 168)
            polygon(0xFFF8CB, (308, 75), (0, 128), (0, 24), alpha: 0.42)
            disc(0xFFEB9A, 308, 75, 29, alpha: 0.22)
            polygon(0xFAE8C8, (295, 87), (321, 87), (333, 189), (283, 189))
            polygon(0xC55745, (292, 113), (324, 113), (327, 135), (289, 135))
            polygon(0x23485B, (308, 87), (321, 87), (333, 189), (308, 189), alpha: 0.35)
            rect(0x142C42, 289, 83, 38, 7)
            rect(0xFFF2A4, 298, 66, 20, 17)
            polygon(0x142C42, (290, 66), (308, 49), (326, 66))
            polygon(0x163747, (86, 270), (228, 203), (285, 177), (402, 186), (480, 136), (480, 270))
            polygon(0x0C2532, (189, 270), (330, 211), (417, 222), (480, 191), (480, 270))
        }
        return canvas.makeImage()
    }
}
#endif
