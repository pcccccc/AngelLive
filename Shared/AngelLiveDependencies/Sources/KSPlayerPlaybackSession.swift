import AngelLiveCore
import Combine
import Foundation
#if canImport(KSPlayer)
import KSPlayer
#endif

/// Binds a KSPlayer layer to AngelLive's process-wide playback ownership registry.
/// The registry owns no player objects; this bridge remains view/session scoped.
@MainActor
public final class KSPlayerPlaybackSession: ObservableObject, PlaybackSessionParticipant {
    public let playbackSessionDescriptor: PlaybackSessionDescriptor

    @Published public private(set) var ownedGlobalCapabilities: Set<PlaybackGlobalCapability> = []

    public var surfaceID: PlaybackSurfaceID {
        playbackSessionDescriptor.surfaceID
    }

    public var onResourceRelease: (@MainActor () -> Void)?

    private let registry: PlaybackSessionRegistry
    private let allowsAudioMixing: Bool
    private let audioSessionCoordinator: PlaybackAudioSessionCoordinator
    private let playerSettings: PlayerSettingModel
    private weak var playerLayer: KSPlayerLayer?
    private var isRegistered = false
    private var audioMixingObserver: (any NSObjectProtocol)?

    public convenience init(
        surfaceID: PlaybackSurfaceID = PlaybackSurfaceID(),
        role: PlaybackSessionRole,
        supportedGlobalCapabilities: Set<PlaybackGlobalCapability>,
        allowsAudioMixing: Bool = false,
        registry: PlaybackSessionRegistry = .shared
    ) {
        self.init(
            surfaceID: surfaceID,
            role: role,
            supportedGlobalCapabilities: supportedGlobalCapabilities,
            allowsAudioMixing: allowsAudioMixing,
            registry: registry,
            audioSessionCoordinator: .shared
        )
    }

    init(
        surfaceID: PlaybackSurfaceID = PlaybackSurfaceID(),
        role: PlaybackSessionRole,
        supportedGlobalCapabilities: Set<PlaybackGlobalCapability>,
        allowsAudioMixing: Bool = false,
        registry: PlaybackSessionRegistry = .shared,
        audioSessionCoordinator: PlaybackAudioSessionCoordinator,
        playerSettings: PlayerSettingModel = PlayerSettingModel(),
        notificationObject: AnyObject? = UserDefaults.shared
    ) {
        playbackSessionDescriptor = PlaybackSessionDescriptor(
            surfaceID: surfaceID,
            role: role,
            supportedGlobalCapabilities: supportedGlobalCapabilities
        )
        self.registry = registry
        self.allowsAudioMixing = allowsAudioMixing
        self.audioSessionCoordinator = audioSessionCoordinator
        self.playerSettings = playerSettings
        if allowsAudioMixing {
            audioMixingObserver = NotificationCenter.default.addObserver(
                forName: PlayerSettingModel.mixWithOtherAudioDidChangeNotification,
                object: notificationObject,
                queue: nil
            ) { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.audioMixingPreferenceDidChange()
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.audioMixingPreferenceDidChange()
                    }
                }
            }
        }
    }

    isolated deinit {
        if let audioMixingObserver {
            releaseAudioFocus()
            NotificationCenter.default.removeObserver(audioMixingObserver)
        }
    }

    @discardableResult
    public func register(eligibleForGlobalOwnership: Bool = true) -> Bool {
        if isRegistered { return true }
        isRegistered = registry.register(
            self,
            eligibleForGlobalOwnership: eligibleForGlobalOwnership
        )
        return isRegistered
    }

    @discardableResult
    public func activate() -> Bool {
        guard register() else { return false }
        let alreadyOwnedAudioFocus = owns(.audioFocus)
        guard registry.activate(surfaceID) else { return false }
        // A new owner applies the category synchronously in the registry callback.
        if alreadyOwnedAudioFocus {
            applyAudioFocus()
        }
        return true
    }

    @discardableResult
    public func setEligibility(_ isEligible: Bool) -> Bool {
        guard register(eligibleForGlobalOwnership: isEligible) else { return false }
        return registry.setEligibility(isEligible, for: surfaceID)
    }

    public func attach(playerLayer: KSPlayerLayer?) {
        guard self.playerLayer !== playerLayer else { return }

        #if canImport(KSPlayer)
        if ownedGlobalCapabilities.contains(.remoteCommands),
           let oldLayer = self.playerLayer as? KSComplexPlayerLayer {
            oldLayer.removeRemoteControllEvent()
        }
        #endif

        self.playerLayer = playerLayer
        if playerLayer != nil {
            applyAudioFocus()
        }
        applyRemoteCommandOwnership()
    }

    public func owns(_ capability: PlaybackGlobalCapability) -> Bool {
        ownedGlobalCapabilities.contains(capability)
    }

    public func invalidate(releasingResources: Bool = false) {
        guard isRegistered else { return }
        releaseAudioFocus()
        registry.unregister(surfaceID, releasingResources: releasingResources)
        isRegistered = false
        playerLayer = nil
    }

    public func playbackSessionDidChangeOwnedCapabilities(
        _ capabilities: Set<PlaybackGlobalCapability>
    ) {
        let previouslyOwnedAudioFocus = owns(.audioFocus)
        ownedGlobalCapabilities = capabilities
        if capabilities.contains(.audioFocus), !previouslyOwnedAudioFocus {
            applyAudioFocus()
        } else if previouslyOwnedAudioFocus, !capabilities.contains(.audioFocus) {
            releaseAudioFocus()
        }
        applyRemoteCommandOwnership()
    }

    public func playbackSessionRegistryDidRequestResourceRelease() {
        playerLayer?.stop()
        onResourceRelease?()
    }

    private var mixesWithOtherAudio: Bool {
        allowsAudioMixing && playerSettings.mixWithOtherAudio
    }

    private func audioMixingPreferenceDidChange() {
        guard isRegistered else { return }
        applyAudioFocus()
        applyRemoteCommandOwnership()
    }

    private func applyAudioFocus() {
        guard allowsAudioMixing, owns(.audioFocus) else { return }
        audioSessionCoordinator.applyForPlayback(mixWithOthers: mixesWithOtherAudio, for: surfaceID)
    }

    private func releaseAudioFocus() {
        if allowsAudioMixing {
            audioSessionCoordinator.releaseAudioFocus(for: surfaceID)
        }
    }

    private func applyRemoteCommandOwnership() {
        #if canImport(KSPlayer)
        guard let playerLayer = playerLayer as? KSComplexPlayerLayer else { return }
        if owns(.remoteCommands), !mixesWithOtherAudio {
            playerLayer.registerRemoteControllEvent()
        } else {
            playerLayer.removeRemoteControllEvent()
        }
        #endif
    }
}
