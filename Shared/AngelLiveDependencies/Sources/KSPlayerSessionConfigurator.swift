import AngelLiveCore
#if canImport(KSPlayer)
import KSPlayer
#endif

public enum KSPlayerLiveReconnectPolicy: Sendable {
    /// Preserve the plugin/resolver live semantic and allow KSPlayer's live reconnect path.
    case playerManaged
    /// Disable KSPlayer's internal live reconnect; AngelLive's recovery coordinator rebuilds the session.
    case applicationManaged
}

public struct KSPlayerAppliedSessionConfiguration {
    public let plan: RoomPlaybackPlan
    public let playerTypes: [MediaPlayerProtocol.Type]
    public let effectiveIsLive: Bool
}

/// Applies one resolved stream to one KSOptions instance without mutating global defaults.
public enum KSPlayerSessionConfigurator {
    @MainActor
    public static func apply(
        quality: LiveQualityDetail,
        to options: KSOptions,
        fallbackUserAgent: String,
        liveReconnectPolicy: KSPlayerLiveReconnectPolicy
    ) -> KSPlayerAppliedSessionConfiguration {
        let plan = RoomPlaybackResolver.resolvePlan(selectedQuality: quality)
        let mediaTransform = quality.playbackHints?.mediaTransform
        #if canImport(KSPlayer)
        let playerTypes: [MediaPlayerProtocol.Type]
        if let audioURL = plan.audioURL {
            let audioRequest = RoomPlaybackResolver.audioRequestOptions(
                for: quality, fallbackUserAgent: fallbackUserAgent
            )
            let videoRequest = RoomPlaybackResolver.requestOptions(
                for: quality, fallbackUserAgent: fallbackUserAgent
            )
            (options as? PlayerOptions)?.dualStreamAudio = DualStreamAudioConfiguration(
                url: audioURL, userAgent: audioRequest.userAgent,
                headers: audioRequest.headers, decryption: quality.decryption,
                sharesVideoRequest: mediaTransform == nil
                    && sameRequest(videoRequest, audioRequest)
            )
            // Plain KSOptions is rejected by this player's explicit options error.
            playerTypes = [DualStreamPlayer.self]
        } else {
            (options as? PlayerOptions)?.dualStreamAudio = nil
            playerTypes = mediaTransform == nil
                ? plan.playerKinds.map(playerType(for:))
                : [MediaTransformPlayer.self]
        }
        #else
        let playerTypes = plan.playerKinds.map(playerType(for:))
        #endif
        (options as? PlayerOptions)?.mediaTransform = mediaTransform
        let requestOptions = RoomPlaybackResolver.requestOptions(
            for: quality,
            fallbackUserAgent: fallbackUserAgent
        )

        options.userAgent = requestOptions.userAgent
        // FFmpeg consumes this as an input option when opening the format context.
        // Assignment also clears any prior stream's key when the next quality is unencrypted.
        options.formatContextOptions["decryption_key"] = quality.decryption?.key
        options.avOptions["AVURLAssetHTTPHeaderFieldsKey"] = nil
        options.formatContextOptions["headers"] = nil
        if !requestOptions.headers.isEmpty {
            options.appendHeader(requestOptions.headers)
        }

        let effectiveIsLive: Bool
        switch liveReconnectPolicy {
        case .playerManaged:
            // The composed player must reopen through the transform factory after recovery.
            effectiveIsLive = mediaTransform == nil && plan.isLive
        case .applicationManaged:
            // Some hosts may intentionally rebuild the entire session after an IO failure.
            effectiveIsLive = false
        }

        #if canImport(KSPlayer)
        options.playerTypes = playerTypes
        options.isLive = effectiveIsLive
        if let host = options as? PlayerOptions {
            host.subtitleIsHLS = plan.isHLS
            host.subtitleIsProtected = quality.decryption != nil
            host.subtitleIsLive = plan.isLive
        }
        #endif

        return KSPlayerAppliedSessionConfiguration(
            plan: plan,
            playerTypes: playerTypes,
            effectiveIsLive: effectiveIsLive
        )
    }

    /// The protocol forbids audio inheriting video credentials, so a combined input is used
    /// only when both requests are already identical (header names compared case-insensitively).
    static func sameRequest(_ video: RoomPlaybackRequestOptions, _ audio: RoomPlaybackRequestOptions) -> Bool {
        func normalized(_ headers: [String: String]) -> [String: String] {
            Dictionary(
                headers.filter { $0.key.caseInsensitiveCompare("User-Agent") != .orderedSame }
                    .map { ($0.key.lowercased(), $0.value) },
                uniquingKeysWith: { first, _ in first }
            )
        }
        return video.userAgent == audio.userAgent && normalized(video.headers) == normalized(audio.headers)
    }

    @MainActor
    private static func playerType(for kind: RoomPlaybackPlayerKind) -> MediaPlayerProtocol.Type {
        switch kind {
        case .avPlayer:
            KSAVPlayer.self
        case .mePlayer:
            KSMEPlayer.self
        }
    }
}
