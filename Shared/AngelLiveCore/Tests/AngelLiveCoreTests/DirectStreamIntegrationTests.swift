import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Native direct stream integration")
struct DirectStreamIntegrationTests {
    private let identity = DirectStreamPlatformIdentity.liveType

    @Test("Only saved streams enter the catalog and native capabilities change with the same snapshot")
    @MainActor
    func catalogMembership() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bookmarks = StreamBookmarkService(defaults: defaults, cloud: OfflineBookmarkCloud())
        let service = DirectStreamPlatformService(bookmarks: bookmarks, fetcher: PlaylistFakeFetcher())
        func catalog() -> LiveParseJSPlatformManager.PlatformRegistry {
            LiveParseJSPlatformManager.registry(bookmarks: bookmarks)
        }
        let platform = DirectStreamPlatformIdentity.platform
        #expect(!catalog().platforms.contains(platform))
        #expect(PlatformCapability.nativeFeatures(for: identity, bookmarks: bookmarks) == [])
        let first = await bookmarks.addOrUpdate(title: "A", url: "rtsp://stream.example.invalid/live")
        let second = await bookmarks.addOrUpdate(title: "B", url: "https://stream.example.invalid/video.mp4")
        #expect(catalog().platforms.last == platform)
        #expect(catalog().platforms.filter { $0 == platform }.count == 1)
        #expect(catalog().byLiveType[identity] == platform)
        #expect(catalog().byPluginId[platform.pluginId] == platform)
        let features = try #require(PlatformCapability.nativeFeatures(for: identity, bookmarks: bookmarks))
        #expect(features == [.categories, .rooms, .playback, .search, .roomDetail, .liveState])
        for feature in [PlatformFeature.danmaku, .homeFeed, .shareResolve, .vod] {
            #expect(!PlatformCapability.supports(feature, for: identity))
        }
        let room = LiveModel.directStream(from: first)
        #expect(PlatformHostBehavior.isPlayableRoom(room))
        #expect(PlatformHostBehavior.canResolveOriginalRoomURL(for: room))
        #expect(await PlatformHostBehavior.resolveOriginalRoomURL(for: room, directStreams: service)?.absoluteString == first.url)
        await bookmarks.remove(first)
        #expect(catalog().platforms.last == platform)
        #expect(await PlatformHostBehavior.resolveOriginalRoomURL(for: room, directStreams: service) == nil)
        await bookmarks.remove(second)
        #expect(!catalog().platforms.contains(platform))
        #expect(catalog().byLiveType[identity] == nil)
        #expect(PlatformCapability.nativeFeatures(for: identity, bookmarks: bookmarks) == [])
    }

    @Test("The manager dispatches native methods without a plugin or a saved room")
    func routesWithoutPlugins() async throws {
        let platform = try #require(SandboxPluginCatalog.platform(for: identity))
        let categories = try await LiveService.fetchCategoryList(liveType: identity)
        #expect(categories.map(\.id) == ["streams"])
        #expect(categories.first?.subList.map(\.title) == ["全部直链"])
        let missing = UUID().uuidString
        let state = try await LiveParseJSPlatformManager.getLiveState(platform: platform, roomId: missing, userId: nil)
        #expect(state == .close)
        await #expect(throws: LiveParseError.self) {
            _ = try await LiveParseJSPlatformManager.getPlayArgs(platform: platform, roomId: missing, userId: nil)
        }
        let available = !StreamBookmarkService.shared.currentBookmarksSnapshot().isEmpty
        #expect(PlatformCapability.supports(.playback, for: identity) == available)
        #expect(SandboxPluginCatalog.availablePlatforms(installedPluginIds: []).contains(platform) == available)
        #expect(PlatformCapability.features(for: identity).filter { $0.1.isSupported }.count == (available ? 6 : 0))
    }

    @Test("Reserved IDs cannot enter the installed catalog or activate the host credential policy")
    @MainActor
    func reservedManifests() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try LiveParsePluginStorage(baseDirectory: root)
        let reserved = DirectStreamPlatformIdentity.rawValue
        let manifests = [
            LiveParsePluginManifest(pluginId: reserved, version: "1.0.0", apiVersion: 1,
                                    liveTypes: ["fixture.plugin"], entry: "index.js"),
            LiveParsePluginManifest(pluginId: "fixture.plugin", version: "1.0.0", apiVersion: 1,
                                    liveTypes: ["fixture.plugin", " \(reserved) "], entry: "index.js"),
            LiveParsePluginManifest(pluginId: "source-a", version: "1.0.0", apiVersion: 1,
                                    liveTypes: ["source-a"], entry: "index.js",
                                    sessionMigration: .init(legacyPluginIds: [reserved]))
        ]
        for manifest in manifests {
            let directory = storage.pluginVersionDirectory(pluginId: manifest.pluginId, version: manifest.version)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appending(path: "manifest.json")
            try JSONEncoder().encode(manifest).write(to: url)
            try Data("var LiveParsePlugin = {};".utf8).write(to: directory.appending(path: manifest.entry))
            #expect(throws: LiveParsePluginError.self) { _ = try LiveParsePluginManifest.load(from: url) }
        }
        let manager = LiveParsePluginManager(storage: storage, session: URLSession(configuration: .ephemeral))
        let policy = PlatformAPICredentialHostPolicy()
        let availability = PluginAvailabilityService(
            pluginManager: manager,
            initializeHostPolicy: { policy.initializeIfNeeded(hasInstalledPlugins: $0) },
            updateHostPolicy: { policy.update(hasInstalledPlugins: $0) }
        )
        #expect(!policy.allowsPluginCredentials)
        await availability.checkAvailability()
        #expect(availability.installedPluginIds.isEmpty)
        #expect(!availability.hasAvailablePlugins)
        #expect(!policy.allowsPluginCredentials)
    }

    @Test("Native cards use fallback artwork and stay out of theme archives")
    func privateAppearance() async {
        var snapshot = PlatformAppearanceSnapshot()
        snapshot.orderedPluginIds = [identity.rawValue, "fixture.plugin"]
        snapshot.cardOverrides[identity.rawValue] = .init(pluginId: identity.rawValue, spansTwoColumns: true)
        let payload = PlatformAppearanceThemePayload(snapshot: snapshot)
        #expect(payload.orderedPluginIds == ["fixture.plugin"])
        #expect(payload.cardOverrides.isEmpty)
        let artwork = await PlatformAppearanceArtworkLoader().artwork(
            pluginID: identity.rawValue, liveType: identity, dark: false, revision: 0, includesWordmark: true
        )
        #expect(artwork.wordmark == nil && artwork.square == nil && artwork.dominantColor == nil)
    }
}
