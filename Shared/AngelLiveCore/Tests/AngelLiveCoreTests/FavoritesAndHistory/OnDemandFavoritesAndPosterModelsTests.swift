import CloudKit
import Foundation
import Testing

@testable import AngelLiveCore

@Suite("On-demand content classification & poster models")
struct OnDemandContentClassificationTests {
    @Test("Manifest hostBehavior maps to expected presentation kind and favorite category")
    func manifestPresentationKindMapping() {
        #expect(PlatformHostBehavior.presentationKind(for: nil as ManifestHostBehavior?) == .live)
        #expect(PlatformHostBehavior.presentationKind(for: ManifestHostBehavior()) == .live)

        let shortDrama = ManifestHostBehavior(contentKind: "shortDrama", episodeSelection: "qualityList")
        #expect(PlatformHostBehavior.presentationKind(for: shortDrama) == .shortDrama)
        #expect(PlatformHostBehavior.presentationKind(for: shortDrama).isOnDemand)
        #expect(PlatformHostBehavior.presentationKind(for: shortDrama).favoriteCategory == .shortDrama)

        // shortDrama without qualityList is not routed as shortDrama.
        let incompleteShortDrama = ManifestHostBehavior(contentKind: "shortDrama", episodeSelection: nil)
        #expect(PlatformHostBehavior.presentationKind(for: incompleteShortDrama) == .live)

        let longVideoMovie = ManifestHostBehavior(contentKind: "longVideo", episodeSelection: nil)
        let longVideoSeries = ManifestHostBehavior(contentKind: "longVideo", episodeSelection: "qualityList")
        let longVideoFuture = ManifestHostBehavior(contentKind: "longVideo", episodeSelection: "futureSource")
        #expect(PlatformHostBehavior.presentationKind(for: longVideoMovie) == .longVideo)
        #expect(PlatformHostBehavior.presentationKind(for: longVideoSeries) == .longVideo)
        #expect(PlatformHostBehavior.presentationKind(for: longVideoSeries).favoriteCategory == .longVideo)
        #expect(PlatformHostBehavior.presentationKind(for: longVideoFuture) == .live)

        let vod = ManifestHostBehavior(contentKind: "vod")
        #expect(PlatformHostBehavior.presentationKind(for: vod) == .vod)
        #expect(PlatformHostBehavior.presentationKind(for: vod).isOnDemand)
        #expect(PlatformHostBehavior.presentationKind(for: vod).favoriteCategory == .longVideo)
    }

    @Test("Two-tier resolvedContentCategory prefers installed manifest, falls back to persisted category, then live")
    func twoTierCategoryResolution() {
        let shortDramaType = LiveType(rawValue: "fixture-drama")!
        let longVideoType = LiveType(rawValue: "fixture-vod")!
        let liveType = LiveType(rawValue: "fixture-live")!
        let uninstalledType = LiveType(rawValue: "fixture-uninstalled")!

        let installedBehaviors: [LiveType: ManifestHostBehavior?] = [
            shortDramaType: ManifestHostBehavior(contentKind: "shortDrama", episodeSelection: "qualityList"),
            longVideoType: ManifestHostBehavior(contentKind: "longVideo", episodeSelection: "qualityList"),
            liveType: nil,
        ]
        let lookup: (LiveType) -> ManifestHostBehavior?? = { type in
            guard let entry = installedBehaviors[type] else { return nil }
            return .some(entry)
        }

        // Installed plugin manifest wins even when legacy favorite has nil or mismatched persisted category.
        let legacyDrama = makeRoom(liveType: shortDramaType, roomId: "d-1", contentCategory: nil)
        let staleDrama = makeRoom(liveType: shortDramaType, roomId: "d-2", contentCategory: .live)
        let legacyVod = makeRoom(liveType: longVideoType, roomId: "v-1", contentCategory: nil)
        let installedLive = makeRoom(liveType: liveType, roomId: "l-1", contentCategory: .shortDrama)
        #expect(PlatformHostBehavior.resolvedContentCategory(for: legacyDrama, installedBehaviorForLiveType: lookup) == .shortDrama)
        #expect(PlatformHostBehavior.resolvedContentCategory(for: staleDrama, installedBehaviorForLiveType: lookup) == .shortDrama)
        #expect(PlatformHostBehavior.resolvedContentCategory(for: legacyVod, installedBehaviorForLiveType: lookup) == .longVideo)
        #expect(PlatformHostBehavior.resolvedContentCategory(for: installedLive, installedBehaviorForLiveType: lookup) == .live)

        // Uninstalled plugin falls back to persisted contentCategory; nil defaults to live.
        let uninstalledDrama = makeRoom(liveType: uninstalledType, roomId: "u-1", contentCategory: .shortDrama)
        let uninstalledVod = makeRoom(liveType: uninstalledType, roomId: "u-2", contentCategory: .longVideo)
        let uninstalledUnknown = makeRoom(liveType: uninstalledType, roomId: "u-3", contentCategory: nil)
        #expect(PlatformHostBehavior.resolvedContentCategory(for: uninstalledDrama, installedBehaviorForLiveType: lookup) == .shortDrama)
        #expect(PlatformHostBehavior.resolvedContentCategory(for: uninstalledVod, installedBehaviorForLiveType: lookup) == .longVideo)
        #expect(PlatformHostBehavior.resolvedContentCategory(for: uninstalledUnknown, installedBehaviorForLiveType: lookup) == .live)

        // Native direct stream and playlist always resolve to live.
        let directRoom = makeRoom(liveType: DirectStreamPlatformIdentity.liveType, roomId: "s-1", contentCategory: .longVideo)
        let playlistType = LiveType(rawValue: "\(PlaylistPlatformIdentity.prefix)\(UUID().uuidString)")!
        let playlistRoom = makeRoom(liveType: playlistType, roomId: "p-1", contentCategory: .shortDrama)
        #expect(PlatformHostBehavior.resolvedContentCategory(for: directRoom, installedBehaviorForLiveType: lookup) == .live)
        #expect(PlatformHostBehavior.resolvedContentCategory(for: playlistRoom, installedBehaviorForLiveType: lookup) == .live)
    }

    @Test("hasInstalledOnDemandPlugin detects on-demand plugins and respects selected manifest override")
    func hasInstalledOnDemandPluginDetection() {
        let livePlugin = SandboxPluginMetadata(
            pluginId: "source-live",
            version: "1.0.0",
            displayName: "Live",
            liveTypes: ["source-live"],
            hostBehavior: nil
        )
        let dramaPlugin = SandboxPluginMetadata(
            pluginId: "source-drama",
            version: "1.0.0",
            displayName: "Drama",
            liveTypes: ["source-drama"],
            hostBehavior: ManifestHostBehavior(contentKind: "shortDrama", episodeSelection: "qualityList")
        )

        #expect(PlatformHostBehavior.installedOnDemandCapabilities(in: [:]).isEmpty)
        #expect(PlatformHostBehavior.installedOnDemandCapabilities(in: ["source-live": livePlugin]).isEmpty)
        #expect(PlatformHostBehavior.installedOnDemandCapabilities(in: [
            "source-live": livePlugin,
            "source-drama": dramaPlugin,
        ]) == [.shortDrama])

        // Selected manifest override can promote a plugin to vod even if metadata lacks hostBehavior.
        let promoted = PlatformHostBehavior.installedOnDemandCapabilities(
            in: ["source-live": livePlugin],
            selectedKind: { _ in .vod }
        )
        #expect(promoted == [.longVideo])
        let pinnedLive = PlatformHostBehavior.installedOnDemandCapabilities(
            in: ["source-drama": dramaPlugin],
            selectedKind: { _ in PlatformHostBehavior.presentationKind(for: nil as ManifestHostBehavior?) }
        )
        #expect(pinnedLive.isEmpty)
    }

    @Test("History and favorites follow the installed manifest matrix and preserve only valid selections")
    @MainActor
    func installedTabMatrix() throws {
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }
        let model = fixture.makeModel()
        func plugin(_ id: String, _ kind: String?, types: [String]? = nil) -> SandboxPluginMetadata {
            SandboxPluginMetadata(pluginId: id, version: "1.0.0", displayName: nil, liveTypes: types ?? [id],
                                  hostBehavior: kind.map { ManifestHostBehavior(contentKind: $0, episodeSelection: "qualityList") })
        }
        let live = plugin("fixture.live-only", nil)
        let long = plugin("fixture.feature", "longVideo")
        let drama = plugin("fixture.series", "shortDrama")
        let vod = plugin("fixture.movie", "vod")
        let native = plugin("fixture.native", "shortDrama", types: [
            DirectStreamPlatformIdentity.rawValue, PlaylistPlatformIdentity.prefix + UUID().uuidString
        ])
        let matrix: [([SandboxPluginMetadata], [HistoryContentKind], String?)] = [
            ([], [.live], nil), ([live], [.live], nil), ([native], [.live], nil),
            ([long], [.live, .vod], "影视"), ([vod], [.live, .vod], "影视"),
            ([drama], [.live, .shortDrama], "短剧"), ([drama, vod], [.live, .shortDrama, .vod], "影视与短剧")
        ]
        for (plugins, tabs, title) in matrix {
            model.updateFavoriteRefreshCatalog(Dictionary(uniqueKeysWithValues: plugins.map { ($0.pluginId, $0) }))
            let capabilities = model.installedOnDemandCapabilities
            #expect(capabilities.historyTabs == tabs)
            #expect((capabilities.historyTabs.count > 1) == (title != nil))
            for kind in HistoryContentKind.allCases {
                let selected = capabilities.historySelection(kind)
                #expect(selected == (tabs.contains(kind) ? kind : .live))
                #expect(capabilities.historyTabs.firstIndex(of: selected) == (tabs.firstIndex(of: kind) ?? 0))
            }
            #expect(model.onDemandFavoriteTitle == title)
            #expect(model.shouldShowFavoriteCategorySwitch == (title != nil))
            #expect(model.availableOnDemandFilters == [.all])
            let page = FavoritePageState()
            page.segment = .onDemand
            page.filter = .shortDrama
            page.normalize(using: model)
            #expect(page.segment == (title == nil ? .live : .onDemand))
            #expect(page.filter == .all)
        }
    }

    @Test("OnDemandListProfile exposes 2:3 ratio, line limits, and truthful badge/subtitle extraction")
    func onDemandListProfileHelpers() {
        #expect(abs(OnDemandListProfile.posterAspectRatio - (2.0 / 3.0)) < 0.0001)
        #expect(OnDemandListProfile.posterTitleLineLimit == 2)
        #expect(OnDemandListProfile.posterSubtitleLineLimit == 1)

        let dramaProfile = OnDemandListProfile.profile(for: .shortDrama)
        let vodProfile = OnDemandListProfile.profile(for: .longVideo)

        #expect(dramaProfile.emptyTitle == "暂无短剧")
        #expect(vodProfile.emptyTitle == "暂无影片")

        let dramaRoom = makeRoom(
            liveType: LiveType(rawValue: "source-drama")!,
            userName: "都市 · 反转",
            roomTitle: "测试剧目",
            roomId: "d-1",
            liveWatchedCount: "98万",
            episodeSummary: "全80集"
        )
        #expect(dramaProfile.badgeText(for: dramaRoom) == "全80集")
        #expect(dramaProfile.subtitleText(for: dramaRoom) == "全80集 · 都市 · 反转")
        #expect(dramaProfile.subtitleText(for: dramaRoom, platformDisplayName: "都市 · 反转") == "全80集")
        #expect(dramaProfile.subtitleText(for: dramaRoom, displayedBadge: "全80集") == "都市 · 反转")

        let vodRoom = makeRoom(
            liveType: LiveType(rawValue: "source-vod")!,
            userName: "测试影片", // duplicates title -> omitted
            roomTitle: "测试影片",
            roomId: "v-1",
            rating: "9.1",
            year: "2026"
        )
        #expect(vodProfile.badgeText(for: vodRoom) == "9.1")
        #expect(vodProfile.subtitleText(for: vodRoom, platformDisplayName: "示例源", includesPlatformName: true) == "2026 · 示例源")

        let progress = OnDemandFavoriteProgressSummary(
            position: 134,
            duration: 600,
            fractionWatched: 134.0 / 600.0,
            isCompleted: false,
            episodeNumber: 8,
            displayText: "看到第 8 集 · 02:14"
        )
        #expect(vodProfile.subtitleText(for: vodRoom, progressSummary: progress, platformDisplayName: "示例源", includesPlatformName: true) == "看到第 8 集 · 02:14 · 示例源")
        #expect(vodProfile.subtitleText(for: vodRoom, progressSummary: progress, platformDisplayName: "示例源",
                                        includesPlatformName: true, compact: true) == "看到第 8 集 · 02:14")
        #expect(vodProfile.subtitleText(for: vodRoom, platformDisplayName: "示例源",
                                        includesPlatformName: true, compact: true) == "示例源")
        #expect(vodProfile.subtitleText(for: vodRoom, platformDisplayName: "示例源", compact: true) == "2026")
        #expect(dramaProfile.subtitleText(for: dramaRoom, platformDisplayName: "示例源", includesPlatformName: true,
                                          displayedBadge: "全80集", compact: true) == "示例源")
    }
}

@Suite("LiveModel, PluginRoomDTO, CloudKit & Backup backward compatibility")
struct OnDemandModelCompatibilityTests {
    @Test("LiveModel decodes legacy JSON, handles unknown contentCategory, and keeps Equatable/Hashable invariant")
    func liveModelBackwardCompatibilityAndEquality() throws {
        let legacyJSON = """
        {
          "userName": "Creator",
          "roomTitle": "Show Title",
          "roomCover": "https://example.invalid/poster.jpg",
          "userHeadImg": "",
          "liveType": "source-a",
          "liveState": "1",
          "userId": "u-1",
          "roomId": "r-1",
          "liveWatchedCount": "100"
        }
        """
        let decodedLegacy = try JSONDecoder().decode(LiveModel.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.contentCategory == nil)
        #expect(decodedLegacy.badgeText == nil)
        #expect(decodedLegacy.episodeSummary == nil)
        #expect(decodedLegacy.rating == nil)
        #expect(decodedLegacy.year == nil)
        #expect(decodedLegacy.isCompleted == nil)

        // Future unknown contentCategory value must not break decoding.
        let futureJSON = """
        {
          "userName": "Creator",
          "roomTitle": "Show Title",
          "roomCover": "",
          "userHeadImg": "",
          "liveType": "source-a",
          "userId": "u-1",
          "roomId": "r-1",
          "contentCategory": "futureUnknownKind"
        }
        """
        let decodedFuture = try JSONDecoder().decode(LiveModel.self, from: Data(futureJSON.utf8))
        #expect(decodedFuture.contentCategory == nil)

        // Storage alias "vod" normalizes to .longVideo.
        let vodAliasJSON = """
        {
          "userName": "Creator",
          "roomTitle": "Movie",
          "roomCover": "",
          "userHeadImg": "",
          "liveType": "source-a",
          "userId": "u-1",
          "roomId": "r-1",
          "contentCategory": "vod"
        }
        """
        let decodedVodAlias = try JSONDecoder().decode(LiveModel.self, from: Data(vodAliasJSON.utf8))
        #expect(decodedVodAlias.contentCategory == .longVideo)

        // Equatable, Hashable, id, and favoriteUniqueKey remain identical regardless of new optional fields.
        let decorated = LiveModel(
            userName: "Creator",
            roomTitle: "Show Title",
            roomCover: "https://example.invalid/poster.jpg",
            userHeadImg: "",
            liveType: LiveType(rawValue: "source-a")!,
            liveState: "1",
            userId: "u-1",
            roomId: "r-1",
            liveWatchedCount: "100",
            contentCategory: .shortDrama,
            badgeText: "热播",
            episodeSummary: "全60集",
            rating: "8.9",
            year: "2026",
            isCompleted: true
        )
        #expect(decodedLegacy == decorated)
        #expect(decodedLegacy.hashValue == decorated.hashValue)
        #expect(decodedLegacy.id == decorated.id)
        #expect(AppFavoriteModel.favoriteUniqueKey(for: decodedLegacy) == AppFavoriteModel.favoriteUniqueKey(for: decorated))
    }

    @Test("PluginRoomDTO decodes both legacy payloads and lossy poster metadata extensions")
    func pluginRoomDTOBackwardCompatibility() throws {
        let legacyJSON = """
        {
          "userName": "Host",
          "roomTitle": "Legacy Room",
          "roomCover": "https://example.invalid/1.jpg",
          "userHeadImg": "https://example.invalid/a.jpg",
          "liveState": 1,
          "userId": 1001,
          "roomId": 2002
        }
        """
        let legacyDTO = try JSONDecoder().decode(PluginRoomDTO.self, from: Data(legacyJSON.utf8))
        #expect(legacyDTO.badgeText == nil)
        #expect(legacyDTO.episodeSummary == nil)
        #expect(legacyDTO.rating == nil)
        #expect(legacyDTO.year == nil)
        #expect(legacyDTO.isCompleted == nil)

        let extendedJSON = """
        {
          "userName": "Subtitle",
          "roomTitle": "Poster Work",
          "roomCover": "https://example.invalid/poster.jpg",
          "userHeadImg": "",
          "userId": "u-9",
          "roomId": "w-9",
          "badgeText": "独播",
          "episodeSummary": "更新至16集",
          "rating": 9.2,
          "year": 2026,
          "isCompleted": 1
        }
        """
        let extendedDTO = try JSONDecoder().decode(PluginRoomDTO.self, from: Data(extendedJSON.utf8))
        let model = extendedDTO.toLiveModel(liveType: LiveType(rawValue: "source-vod")!)
        #expect(model.badgeText == "独播")
        #expect(model.episodeSummary == "更新至16集")
        #expect(model.rating == "9.2")
        #expect(model.year == "2026")
        #expect(model.isCompleted == true)
    }

    @Test("CloudKit FavoriteService round-trips content_category and tolerates legacy records without it")
    func cloudKitContentCategoryRoundTrip() throws {
        // Legacy CKRecord missing content_category decodes as nil.
        let legacyRecord = CKRecord(recordType: "favorite_streamers")
        legacyRecord["room_id"] = "r-legacy" as CKRecordValue
        legacyRecord["user_id"] = "u-legacy" as CKRecordValue
        legacyRecord["user_name"] = "Legacy" as CKRecordValue
        legacyRecord["room_title"] = "Legacy Title" as CKRecordValue
        legacyRecord["room_cover"] = "" as CKRecordValue
        legacyRecord["user_head_img"] = "" as CKRecordValue
        legacyRecord["live_type"] = "source-a" as CKRecordValue

        let decodedLegacy = try #require(FavoriteService.liveModel(from: legacyRecord))
        #expect(decodedLegacy.contentCategory == nil)

        // New CKRecord with explicit contentCategory round-trips cleanly.
        for category in [FavoriteContentCategory.live, .shortDrama, .longVideo] {
            let room = makeRoom(
                liveType: LiveType(rawValue: "source-\(category.rawValue)")!,
                roomId: "id-\(category.rawValue)",
                contentCategory: category
            )
            let record = CKRecord(recordType: "favorite_streamers")
            FavoriteService.write(room, to: record)
            #expect(record["content_category"] as? String == category.rawValue)

            let roundTripped = try #require(FavoriteService.liveModel(from: record))
            #expect(roundTripped.contentCategory == category)
            #expect(roundTripped == room)
        }

        // Uninstalled source with nil contentCategory keeps content_category nil instead of mislabeling as live.
        let unknownUninstalled = makeRoom(
            liveType: LiveType(rawValue: "source-not-installed-\(UUID().uuidString)")!,
            roomId: "r-unknown",
            contentCategory: nil
        )
        let unknownRecord = CKRecord(recordType: "favorite_streamers")
        FavoriteService.write(unknownUninstalled, to: unknownRecord)
        #expect(unknownRecord["content_category"] == nil)
    }

    @Test("FavoriteBackupService preserves contentCategory and decodes legacy backups without it")
    func backupPreservesContentCategory() throws {
        let drama = makeRoom(
            liveType: LiveType(rawValue: "fixture-drama")!,
            roomTitle: "Drama One",
            roomId: "d-100",
            contentCategory: .shortDrama
        )
        let data = try FavoriteBackupService.export(
            rooms: [drama],
            format: .angelLive,
            deviceName: "Unit Test"
        )
        let decoded = try FavoriteBackupService.decode(data)
        let item = try #require(decoded.rooms.first)
        #expect(item.contentCategory == .shortDrama)
        #expect(decoded.itemFailures.isEmpty)

        // Legacy AngelLive backup JSON without contentCategory still decodes cleanly.
        let legacyEnvelopeJSON = """
        {
          "app": "AngelLive",
          "version": 1,
          "exportedAt": "2026-01-01T00:00:00Z",
          "deviceName": "Old Device",
          "favorites": [
            {
              "userName": "OldHost",
              "roomTitle": "OldTitle",
              "roomCover": "",
              "userHeadImg": "",
              "liveType": "source-a",
              "userId": "u-1",
              "roomId": "r-1"
            }
          ]
        }
        """
        let decodedLegacy = try FavoriteBackupService.decode(Data(legacyEnvelopeJSON.utf8))
        #expect(decodedLegacy.rooms.count == 1)
        #expect(decodedLegacy.rooms.first?.contentCategory == nil)
    }
}

@Suite("Favorite refresh isolation & projections")
struct FavoriteRefreshIsolationTests {
    @Test("FavoriteRefreshSession strictly skips shortDrama and longVideo across start, single-room, and plugin refresh")
    func refreshSessionSkipsOnDemandFavorites() async {
        let harness = FavoriteRefreshSessionTests.FavoriteSessionOperationHarness(defaultBehavior: .success("1"))
        let liveRoom = makeRoom(liveType: LiveType(rawValue: "source-live")!, userName: "p-live", liveState: "0", roomId: "live-1", contentCategory: .live)
        let dramaRoom = makeRoom(liveType: LiveType(rawValue: "source-drama")!, userName: "p-drama", liveState: nil, roomId: "drama-1", contentCategory: .shortDrama)
        let vodRoom = makeRoom(liveType: LiveType(rawValue: "source-vod")!, userName: "p-vod", liveState: nil, roomId: "vod-1", contentCategory: .longVideo)

        let session = FavoriteRefreshSession(
            operation: FavoriteRefreshOperation { room, pluginId, allowRetry in
                try await harness.run(room: room, pluginId: pluginId, allowNotFoundRetry: allowRetry)
            },
            pathObserver: FavoriteRefreshSessionTests.FixedFavoritePath(status: .satisfied),
            pluginResolver: FavoritePluginIDResolver(batch: { rooms in
                rooms.map { room in
                    FavoriteResolvedPlugin(
                        pluginId: room.userName,
                        contentCategory: room.contentCategory ?? .live
                    )
                }
            }),
            failureCacheInvalidator: .none
        )

        let handle = await session.start(members: [liveRoom, dramaRoom, vodRoom], trigger: .manual)
        var completedSummary: FavoriteRefreshSummary?
        for await event in handle.events {
            if case .completed(_, let summary) = event {
                completedSummary = summary
            }
        }

        #expect(completedSummary?.total == 1)
        #expect(completedSummary?.succeeded == 1)
        #expect(completedSummary?.failed == 0)
        #expect(await harness.callCount("live-1") == 1)
        #expect(await harness.callCount("drama-1") == 0)
        #expect(await harness.callCount("vod-1") == 0)

        // Single-room refresh skips on-demand with zero network calls.
        let singleDrama = await session.fetchSingleRoom(dramaRoom)
        if case .success(let returned) = singleDrama.result {
            #expect(returned == dramaRoom)
        } else {
            Issue.record("Expected on-demand single-room refresh to return cached room without failing")
        }
        #expect(await harness.callCount("drama-1") == 0)

        // Plugin refresh skips on-demand rooms.
        let pluginOutcomes = await session.fetchRoomsForPlugin(members: [dramaRoom, vodRoom], targetPluginId: "p-drama")
        #expect(pluginOutcomes.isEmpty)
        #expect(await harness.callCount("drama-1") == 0)
        #expect(await harness.callCount("vod-1") == 0)

        // On-demand-only batch finishes immediately with zero calls.
        let emptyHandle = await session.start(members: [dramaRoom, vodRoom], trigger: .manual)
        var emptySummary: FavoriteRefreshSummary?
        for await event in emptyHandle.events {
            if case .completed(_, let summary) = event {
                emptySummary = summary
            }
        }
        #expect(emptySummary?.total == 0)
        #expect(await harness.totalCalls == 1)
    }

    @Test("AppFavoriteModel splits live/onDemand projections, isolates polling, and computes category switch visibility")
    @MainActor
    func appFavoriteModelProjectionsAndIsolation() async throws {
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }

        let harness = FavoriteRefreshSessionTests.FavoriteSessionOperationHarness(defaultBehavior: .success("1"))
        let session = FavoriteRefreshSession(
            operation: FavoriteRefreshOperation { room, pluginId, allowRetry in
                try await harness.run(room: room, pluginId: pluginId, allowNotFoundRetry: allowRetry)
            },
            pathObserver: FavoriteRefreshSessionTests.FixedFavoritePath(status: .satisfied),
            pluginResolver: FavoritePluginIDResolver(batch: { rooms in
                rooms.map { room in
                    FavoriteResolvedPlugin(
                        pluginId: room.liveType.rawValue,
                        contentCategory: room.contentCategory ?? .live
                    )
                }
            }),
            failureCacheInvalidator: .none
        )

        let liveType = LiveType(rawValue: "source-live")!
        let dramaType = LiveType(rawValue: "source-drama")!
        let vodType = LiveType(rawValue: "source-vod")!

        let categoryForType: @Sendable (LiveType) -> FavoriteContentCategory? = { type in
            switch type.rawValue {
            case "source-drama": .shortDrama
            case "source-vod": .longVideo
            case "source-live": .live
            default: nil
            }
        }

        let model = fixture.makeModel(
            refreshSession: session,
            refreshStrategyProvider: { .balanced },
            contentCategoryResolver: { room in
                categoryForType(room.liveType) ?? room.contentCategory ?? .live
            },
            installedContentCategoryResolver: categoryForType
        )

        // Pure live / zero-plugin user hides category switch.
        model.updateFavoriteRefreshCatalog([:])
        #expect(!model.shouldShowFavoriteCategorySwitch)

        let liveRoom = makeRoom(liveType: liveType, userName: "LiveHost", roomTitle: "Live Show", liveState: "0", roomId: "l-1")
        try await model.addFavorite(room: liveRoom)
        #expect(model.roomList.first?.contentCategory == .live)
        #expect(!model.shouldShowFavoriteCategorySwitch)

        // Installing an on-demand plugin shows switch even before adding on-demand favorites.
        let dramaMeta = SandboxPluginMetadata(
            pluginId: "source-drama",
            version: "1.0.0",
            displayName: "Drama",
            liveTypes: ["source-drama"],
            hostBehavior: ManifestHostBehavior(contentKind: "shortDrama", episodeSelection: "qualityList")
        )
        _ = model.updateFavoriteRefreshCatalog(["source-drama": dramaMeta])
        #expect(model.shouldShowFavoriteCategorySwitch)
        #expect(model.onDemandFavoriteTitle == "短剧")
        typealias HeaderLayout = FavoritePosterHeaderMetrics.Layout
        #expect(HeaderLayout(usesPosters: true, favorites: model) == .segmentsOnly)

        // Add shortDrama and longVideo without pre-populated contentCategory -> auto-stamped on add.
        let dramaRoom = makeRoom(liveType: dramaType, userName: "悬疑", roomTitle: "短剧甲", liveState: nil, roomId: "d-1")
        let vodRoom = makeRoom(liveType: vodType, userName: "科幻", roomTitle: "长片乙", liveState: nil, roomId: "v-1")
        try await model.addFavorite(room: dramaRoom)
        #expect(HeaderLayout(usesPosters: true, favorites: model) == .inlineSort)
        #expect(HeaderLayout(usesPosters: false, favorites: model) == .segmentsOnly)
        try await model.addFavorite(room: vodRoom)
        #expect(HeaderLayout(usesPosters: true, favorites: model) == .filterRow)

        #expect(model.roomList.count == 3)
        #expect(model.liveRoomList.map(\.roomId) == ["l-1"])
        #expect(Set(model.onDemandRoomList.map(\.roomId)) == ["d-1", "v-1"])
        #expect(model.groupedRoomList.flatMap(\.roomList).map(\.roomId) == ["l-1"])
        #expect(model.liveGroupedRoomList.flatMap(\.roomList).map(\.roomId) == ["l-1"])
        #expect(model.availableOnDemandFilters == [.all, .longVideo, .shortDrama])
        #expect(model.availableOnDemandFilters.map(\.displayTitle) == ["全部", "影视", "短剧"])
        let page = FavoritePageState()
        page.segment = .onDemand
        page.filter = .longVideo
        await page.refresh(model)
        #expect(await harness.callCount("l-1") == 0)
        #expect(page.posters(in: model).map(\.roomId) == ["v-1"])

        let installedPage = FavoritePageState(installedSourcesOnly: true)
        #expect(installedPage.categoryTitle(in: model) == "短剧")
        installedPage.segment = .onDemand
        installedPage.normalize(using: model)
        #expect(installedPage.segment == .onDemand)
        // Even after uninstalling plugins, existing on-demand favorites keep the switch visible.
        _ = model.updateFavoriteRefreshCatalog([:])
        #expect(model.shouldShowFavoriteCategorySwitch)
        #expect(model.onDemandFavoriteTitle == "影视与短剧")
        #expect(model.installedOnDemandCapabilities.historyTabs == [.live])

        installedPage.normalize(using: model)
        #expect(installedPage.categoryTitle(in: model) == nil)
        #expect(installedPage.segment == .live)
        #expect(installedPage.posters(in: model).count == 2)

        // Full manual refresh only polls live room; on-demand rooms have 0 calls and stay preserved.
        await model.pullToRefresh()
        #expect(await harness.callCount("l-1") == 1)
        #expect(await harness.callCount("d-1") == 0)
        #expect(await harness.callCount("v-1") == 0)
        #expect(model.onDemandRoomList.count == 2)

        // Balanced pageAppear does not loop because on-demand rooms lack live refresh timestamps.
        #expect(!model.shouldSync(reason: .pageAppear))

        // Playback-exit refresh skips on-demand rooms, but refreshes live rooms.
        let dramaExit = await model.refreshRoomAfterPlaybackExit(dramaRoom)
        let vodExit = await model.refreshRoomAfterPlaybackExit(vodRoom)
        #expect(dramaExit == nil)
        #expect(vodExit == nil)
        #expect(await harness.callCount("d-1") == 0)
        #expect(await harness.callCount("v-1") == 0)

        let liveExit = await model.refreshRoomAfterPlaybackExit(liveRoom)
        #expect(liveExit?.succeeded == true)
        #expect(await harness.callCount("l-1") == 2)

        // Removing live room leaves only on-demand favorites; pullToRefresh must not wipe them.
        try await model.removeFavoriteRoom(room: liveRoom)
        #expect(model.liveRoomList.isEmpty)
        #expect(model.groupedRoomList.isEmpty)
        await model.pullToRefresh()
        #expect(model.onDemandRoomList.count == 2)
        #expect(await harness.callCount("d-1") == 0)
        #expect(await harness.callCount("v-1") == 0)

        try await model.removeFavoriteRoom(room: vodRoom)
        #expect(model.onDemandFavoriteTitle == "短剧")
        let video = SandboxPluginMetadata(pluginId: "source-vod", version: "1.0.0", displayName: nil,
                                          liveTypes: ["source-vod"], hostBehavior: ManifestHostBehavior(contentKind: "vod"))
        model.updateFavoriteRefreshCatalog(["source-vod": video])
        #expect(model.installedOnDemandCapabilities.historyTabs == [.live, .vod])
        #expect(installedPage.categoryTitle(in: model) == "影视")
        #expect(model.onDemandFavoriteTitle == "影视与短剧")
        model.updateFavoriteRefreshCatalog(["source-vod": video, "source-drama": dramaMeta])
        #expect(installedPage.categoryTitle(in: model) == "影视与短剧")
        #expect(model.availableOnDemandFilters == [.all])
        #expect(HeaderLayout(usesPosters: true, favorites: model) == .inlineSort)
        model.updateFavoriteRefreshCatalog([:])
        page.normalize(using: model)
        #expect(page.segment == .onDemand)
        #expect(page.filter == .all)
        #expect(page.posters(in: model).map(\.roomId) == ["d-1"])
        try await model.removeFavoriteRoom(room: dramaRoom)
        #expect(model.onDemandFavoriteTitle == nil)
        page.normalize(using: model)
        #expect(page.segment == .live)
    }
}

@Suite("On-demand local progress lookup & sorting")
struct OnDemandProgressLookupTests {
    @Test("OnDemandProgressLookup reads VOD and ShortDrama progress locally and sorts recentlyWatched first")
    @MainActor
    func progressLookupAndRecentlyWatchedSorting() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("OnDemandProgressLookupTests.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let vodStore = VodProgressStore(directory: tempRoot.appendingPathComponent("vod", isDirectory: true))
        let dramaStore = ShortDramaProgressStore(directory: tempRoot.appendingPathComponent("drama", isDirectory: true))

        let vodType = LiveType(rawValue: "source-vod")!
        let dramaType = LiveType(rawValue: "source-drama")!

        let vodSeries = makeRoom(liveType: vodType, userName: "科幻剧", roomTitle: "星海剧集", roomId: "work-series", contentCategory: .longVideo)
        let vodMovie = makeRoom(liveType: vodType, userName: "动作片", roomTitle: "极速电影", roomId: "work-movie", contentCategory: .longVideo)
        let dramaInProgress = makeRoom(liveType: dramaType, userName: "都市", roomTitle: "热播短剧", roomId: "drama-1", contentCategory: .shortDrama)
        let dramaUnwatched = makeRoom(liveType: dramaType, userName: "悬疑", roomTitle: "未看短剧", roomId: "drama-2", contentCategory: .shortDrama)

        let t1 = Date(timeIntervalSince1970: 1_750_000_100)
        let t2 = Date(timeIntervalSince1970: 1_750_000_200)
        let t3 = Date(timeIntervalSince1970: 1_750_000_300)

        // Seed VOD series progress (ep 8 @ 02:14 / 45:00)
        let seriesKey = VodProgressKey(pluginID: "plugin.vod", workID: "work-series")
        try vodStore.updateEpisode(
            VodEpisodeProgress(position: 134, duration: 2700, completed: false, updatedAt: t2),
            episodeID: "ep-8",
            for: seriesKey,
            historyMetadata: VodHistoryMetadata(
                title: "星海剧集",
                kind: .series,
                episodeID: "ep-8",
                episodeTitle: "第8集",
                episodeNumber: 8,
                lastWatchedAt: t2
            ),
            playbackStarted: true
        )

        // Seed VOD movie completed progress
        let movieKey = VodProgressKey(pluginID: "plugin.vod", workID: "work-movie")
        try vodStore.updateEpisode(
            VodEpisodeProgress(position: 7200, duration: 7200, completed: true, updatedAt: t1),
            episodeID: "main",
            for: movieKey,
            historyMetadata: VodHistoryMetadata(
                title: "极速电影",
                kind: .movie,
                episodeID: "main",
                lastWatchedAt: t1
            ),
            playbackStarted: true
        )

        // Seed ShortDrama progress (ep 12 @ 00:45 / 02:00, newest)
        let dramaKey = ShortDramaProgressKey(pluginID: "plugin.drama", roomID: "drama-1")
        let ep12ID = "\(dramaKey.pluginID.utf8.count):\(dramaKey.pluginID)\(dramaKey.roomID.utf8.count):\(dramaKey.roomID)12"
        try dramaStore.updateEpisode(
            ShortDramaEpisodeProgress(position: 45, duration: 120, completed: false, updatedAt: t3),
            episodeID: ep12ID,
            for: dramaKey,
            historyMetadata: ShortDramaHistoryMetadata(
                room: dramaInProgress,
                episodeID: ep12ID,
                episodeTitle: "第 12 集",
                episodeNumber: 12,
                lastWatchedAt: t3
            )
        )

        try await vodStore.flushPendingWrites()
        try await dramaStore.flushPendingWrites()

        let lookup = OnDemandProgressLookup(
            vodStore: vodStore,
            shortDramaStore: dramaStore,
            pluginIDResolver: { type in
                switch type.rawValue {
                case "source-vod": "plugin.vod"
                case "source-drama": "plugin.drama"
                default: nil
                }
            },
            categoryResolver: { $0.contentCategory ?? .live }
        )

        let rooms = [vodMovie, dramaUnwatched, vodSeries, dramaInProgress]
        let revision = lookup.presentationRevision
        try vodStore.flushIfNeeded(for: seriesKey)
        try dramaStore.flushIfNeeded(for: dramaKey)
        #expect(lookup.presentationRevision == revision)
        try vodStore.flush(for: seriesKey)
        #expect(lookup.presentationRevision == revision + 1)
        try dramaStore.flush(for: dramaKey)
        #expect(lookup.presentationRevision == revision + 2)
        try await vodStore.flushPendingWrites()
        try await dramaStore.flushPendingWrites()
        let summaries = await lookup.lookup(for: rooms)

        let seriesSummary = try #require(summaries[vodSeries.id])
        #expect(seriesSummary.episodeNumber == 8)
        #expect(!seriesSummary.isCompleted)
        #expect(seriesSummary.displayText == "看到第 8 集 · 02:14")
        #expect(abs((seriesSummary.fractionWatched ?? 0) - (134.0 / 2700.0)) < 0.0001)
        #expect(seriesSummary.lastWatchedAt == t2)

        let movieSummary = try #require(summaries[vodMovie.id])
        #expect(movieSummary.isCompleted)
        #expect(movieSummary.fractionWatched == 1.0)
        #expect(movieSummary.displayText == "已看完")
        #expect(movieSummary.lastWatchedAt == t1)

        let dramaSummary = try #require(summaries[dramaInProgress.id])
        #expect(dramaSummary.episodeNumber == 12)
        #expect(!dramaSummary.isCompleted)
        #expect(dramaSummary.displayText == "看到第 12 集 · 00:45")
        #expect(abs((dramaSummary.fractionWatched ?? 0) - (45.0 / 120.0)) < 0.0001)
        #expect(dramaSummary.lastWatchedAt == t3)

        #expect(summaries[dramaUnwatched.id] == nil)

        // Cached lookup matches async lookup once history entries are populated.
        let cached = lookup.cachedLookup(for: rooms)
        #expect(cached[vodSeries.id]?.displayText == "看到第 8 集 · 02:14")
        #expect(cached[dramaInProgress.id]?.displayText == "看到第 12 集 · 00:45")
        #expect(cached[dramaUnwatched.id] == nil)

        // Verify AppFavoriteModel filtering, search, and recentlyWatched vs favoriteOrder sorting.
        let fixture = try FavoriteModelFixture()
        defer { fixture.cleanUp() }
        let model = fixture.makeModel(
            contentCategoryResolver: { $0.contentCategory ?? .live }
        )
        model.roomList = rooms

        let byRecent = model.onDemandFavorites(
            filter: .all,
            sortOrder: .recentlyWatched,
            progressByRoomID: summaries
        )
        #expect(byRecent.map(\.roomId) == ["drama-1", "work-series", "work-movie", "drama-2"])

        let byFavoriteOrder = model.onDemandFavorites(
            filter: .all,
            sortOrder: .favoriteOrder,
            progressByRoomID: summaries
        )
        #expect(byFavoriteOrder.map(\.roomId) == rooms.map(\.roomId))

        let onlyShortDrama = model.onDemandFavorites(
            filter: .shortDrama,
            sortOrder: .recentlyWatched,
            progressByRoomID: summaries
        )
        #expect(onlyShortDrama.map(\.roomId) == ["drama-1", "drama-2"])

        let searched = model.onDemandFavorites(
            filter: .longVideo,
            searchText: "星海",
            sortOrder: .recentlyWatched,
            progressByRoomID: summaries
        )
        #expect(searched.map(\.roomId) == ["work-series"])

        let page = FavoritePageState(lookup: lookup)
        page.segment = .onDemand
        await page.reloadProgress(model)
        #expect(page.posters(in: model).map(\.id) == byRecent.map(\.id))
        #expect(page.posters(in: model, searchText: "星海").map(\.roomId) == ["work-series"])
        var pinned = dramaUnwatched
        pinned.pinnedAt = t3
        model.roomList = rooms.map { $0.id == pinned.id ? pinned : $0 }
        #expect(page.posters(in: model, prioritizePinned: true).map(\.roomId) ==
                ["drama-2", "drama-1", "work-series", "work-movie"])
        page.sortOrder = .favoriteOrder
        #expect(page.posters(in: model).map(\.id) == rooms.map(\.id))
    }
}

private func makeRoom(
    liveType: LiveType,
    userName: String = "Creator",
    roomTitle: String = "Title",
    roomCover: String = "https://example.invalid/poster.jpg",
    userHeadImg: String = "",
    liveState: String? = "0",
    userId: String = "u-1",
    roomId: String,
    liveWatchedCount: String? = nil,
    contentCategory: FavoriteContentCategory? = nil,
    badgeText: String? = nil,
    episodeSummary: String? = nil,
    rating: String? = nil,
    year: String? = nil,
    isCompleted: Bool? = nil
) -> LiveModel {
    LiveModel(
        userName: userName,
        roomTitle: roomTitle,
        roomCover: roomCover,
        userHeadImg: userHeadImg,
        liveType: liveType,
        liveState: liveState,
        userId: userId,
        roomId: roomId,
        liveWatchedCount: liveWatchedCount,
        contentCategory: contentCategory,
        badgeText: badgeText,
        episodeSummary: episodeSummary,
        rating: rating,
        year: year,
        isCompleted: isCompleted
    )
}
