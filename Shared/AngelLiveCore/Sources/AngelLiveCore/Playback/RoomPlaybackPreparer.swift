import Foundation

public protocol LivePluginPlaybackRefreshing: Sendable {
    func refreshPlayback(
        roomId: String,
        cdn: LiveQualityModel,
        quality: LiveQualityDetail
    ) async throws -> LiveQualityDetail
}

extension LiveParseJSPlatform: LivePluginPlaybackRefreshing {
    public func refreshPlayback(
        roomId: String,
        cdn: LiveQualityModel,
        quality: LiveQualityDetail
    ) async throws -> LiveQualityDetail {
        try await LiveParseJSPlatformManager.refreshPlayback(
            platform: self,
            roomId: roomId,
            cdn: cdn,
            quality: quality
        )
    }
}

public enum RoomPlaybackPreparer {
    public static func prepare(
        roomId: String,
        cdn: LiveQualityModel,
        quality: LiveQualityDetail,
        plugin: LivePluginPlaybackRefreshing
    ) async throws -> LiveQualityDetail {
        guard RoomPlaybackResolver.requiresRefreshOnSelect(quality) else {
            return quality
        }
        var refreshed = try await plugin.refreshPlayback(roomId: roomId, cdn: cdn, quality: quality)
        if refreshed.playbackHints == nil, let framing = quality.playbackHints?.videoFraming {
            refreshed.playbackHints = LivePlaybackHints(videoFraming: framing)
        }
        return refreshed
    }
}
