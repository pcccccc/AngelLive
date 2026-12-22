import Testing
@testable import AngelLiveCore

@Suite("Application capabilities")
struct ApplicationCapabilitiesTests {
    @Test("source and plugin capabilities follow all combinations", arguments: 0..<16)
    func sourceCombinations(_ bits: Int) {
        let plugins = bits & 1 != 0
        let playlists = bits & 2 != 0
        let streams = bits & 4 != 0
        let homeFeed = bits & 8 != 0
        let capabilities = ApplicationCapabilities(
            hasInstalledPlugins: plugins,
            hasPlaylists: playlists,
            hasDirectStreams: streams,
            hasHomeFeed: homeFeed
        )
        #expect(capabilities.hasInstalledPlugins == plugins)
        #expect(capabilities.hasPlaylists == playlists)
        #expect(capabilities.hasDirectStreams == streams)
        #expect(capabilities.hasHomeFeed == homeFeed)
        #expect(capabilities.hasAnyPlayableSource == (plugins || playlists || streams))
        #expect(capabilities.supportsSearch == (plugins || playlists || streams))
        #expect(capabilities.supportsPluginAccounts == plugins)
        #expect(capabilities.supportsPluginSilentUpdates == plugins)
        #expect(capabilities.supportsPluginAPICredentials == plugins)
        #expect(capabilities.supportsCloudPluginRestorePrompt == !plugins)
    }
}
