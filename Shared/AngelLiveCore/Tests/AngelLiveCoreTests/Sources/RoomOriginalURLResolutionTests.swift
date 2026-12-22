import Foundation
import Testing
@testable import AngelLiveCore

private actor OriginalURLFetcher: PlaylistFetching {
    private(set) var count = 0
    func fetch(url: URL, userAgent: String?, headers: [String: String], limit: Int, allowTruncation: Bool, timeout: TimeInterval) async throws -> PlaylistFetchResult {
        count += 1
        return PlaylistFetchResult(data: Data(RoomOriginalURLResolutionTests.playlist.utf8), finalURL: url, truncated: false)
    }
}

@Suite("Original room URL resolution")
struct RoomOriginalURLResolutionTests {
    static let playlist = """
    #EXTM3U
    #EXTINF:-1 group-title="source-a",Channel
    https://stream.example.invalid/first
    #EXTINF:-1 group-title="source-a",Channel
    https://stream.example.invalid/second
    """

    @Test func templateReplacementAndFallback() {
        let resolve = PlatformHostBehavior.externalRoomURL(template:roomId:userId:)
        #expect(resolve("  https://live.example.invalid/{roomId}/{userId}  ", " room ", " user\n")?.absoluteString == "https://live.example.invalid/room/user")
        for template: String? in [nil, "", "  "] {
            #expect(resolve(template, " https://live.example.invalid/room ", "")?.absoluteString == "https://live.example.invalid/room")
        }
        #expect(resolve("https://live.example.invalid/{roomId}", "https://live.example.invalid/room", "")?.absoluteString != "https://live.example.invalid/room")
    }

    @Test func rejectsInvalidInputs() {
        let resolve = PlatformHostBehavior.externalRoomURL(template:roomId:userId:)
        for empty in ["", " \n"] {
            #expect(resolve("https://live.example.invalid/{roomId}", empty, "user") == nil)
            #expect(resolve("https://live.example.invalid/{userId}", "room", empty) == nil)
        }
        for template in ["https://live.example.invalid/{unknown}", "https://live.example.invalid/{", "https://live.example.invalid/}", "javascript:alert(1)", "file:///tmp/a", "custom://room/1", "https:///room"] {
            #expect(resolve(template, "room", "user") == nil)
        }
    }

    @Test func playlistResolution() async throws {
        let store = PlaylistInstanceStore(persistence: PlaylistInstanceMemoryPersistence())
        let fetcher = OriginalURLFetcher()
        let service = PlaylistPlatformService(store: store, fetcher: fetcher, cacheDirectory: nil)
        let instance = try store.add(name: "source-a", iconURL: nil, sourceURL: "https://live.example.invalid/list")
        let channel = try #require(M3UPlaylistParser.parse(text: Self.playlist).channels.first)
        let roomID = PlaylistPlatformService.roomId(for: channel)
        #expect(await service.originalStreamURL(instanceID: instance.id, roomId: roomID)?.absoluteString == "https://stream.example.invalid/first")
        #expect(await fetcher.count == 1)
        #expect(await service.originalStreamURL(instanceID: instance.id, roomId: roomID)?.absoluteString == "https://stream.example.invalid/first")
        #expect(await fetcher.count == 1)
        #expect(await service.originalStreamURL(instanceID: instance.id, roomId: "missing") == nil)
        try store.remove(id: instance.id)
        #expect(await service.originalStreamURL(instanceID: instance.id, roomId: roomID) == nil)
    }

    @Test func seededPlaylistDoesNotFetchAgain() async throws {
        let store = PlaylistInstanceStore(persistence: PlaylistInstanceMemoryPersistence())
        let fetcher = OriginalURLFetcher()
        let service = PlaylistPlatformService(store: store, fetcher: fetcher, cacheDirectory: nil)
        let instance = try store.add(name: "source-a", iconURL: nil, sourceURL: "https://live.example.invalid/list")
        let preview = try await service.preview(sourceURL: instance.sourceURL)
        await service.seed(preview, for: instance)
        let channel = try #require(M3UPlaylistParser.parse(text: Self.playlist).channels.first)
        let roomID = PlaylistPlatformService.roomId(for: channel)
        #expect(await service.originalStreamURL(instanceID: instance.id, roomId: roomID)?.absoluteString == "https://stream.example.invalid/first")
        #expect(await fetcher.count == 1)
    }

    @Test func menuAvailabilityWithoutRegisteredPlugin() {
        func room(_ type: LiveType, _ id: String) -> LiveModel {
            LiveModel(userName: "", roomTitle: "", roomCover: "", userHeadImg: "", liveType: type, liveState: nil, userId: "", roomId: id, liveWatchedCount: nil)
        }
        #expect(!PlatformHostBehavior.canResolveOriginalRoomURL(for: room(.placeholder, "https://live.example.invalid/room")))
        #expect(!PlatformHostBehavior.canResolveOriginalRoomURL(for: room("fixture.plugin", "room")))
        #expect(PlatformHostBehavior.canResolveOriginalRoomURL(for: room("fixture.plugin", "https://live.example.invalid/room")))
        #expect(!PlatformHostBehavior.canResolveOriginalRoomURL(for: room(PlaylistPlatformIdentity.liveType(for: UUID()), "room")))
    }
}
