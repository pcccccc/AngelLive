/// A read-only view of the host's current sources. Only installed JavaScript
/// plugins can authorize plugin services, regardless of what is playable.
public struct ApplicationCapabilities: Equatable, Sendable {
    public let hasInstalledPlugins: Bool
    public let hasPlaylists: Bool
    public let hasDirectStreams: Bool
    public let hasHomeFeed: Bool

    public init(hasInstalledPlugins: Bool, hasPlaylists: Bool, hasDirectStreams: Bool, hasHomeFeed: Bool) {
        self.hasInstalledPlugins = hasInstalledPlugins
        self.hasPlaylists = hasPlaylists
        self.hasDirectStreams = hasDirectStreams
        self.hasHomeFeed = hasHomeFeed
    }

    public var hasAnyPlayableSource: Bool { hasInstalledPlugins || hasPlaylists || hasDirectStreams }
    public var supportsSearch: Bool { hasAnyPlayableSource }
    public var supportsPluginAccounts: Bool { hasInstalledPlugins }
    public var supportsPluginSilentUpdates: Bool { hasInstalledPlugins }
    public var supportsCloudPluginRestorePrompt: Bool { !hasInstalledPlugins }
    public var supportsPluginAPICredentials: Bool { hasInstalledPlugins }
}
