import AngelLiveCore
import Foundation

#if os(iOS)
import AVFAudio
#if canImport(KSPlayer)
import KSPlayer

// KSPlayer variants with an internal initializer use this fallback. The
// public one-time initializer takes precedence where it is available.
private protocol KSOptionsAudioSessionPriming {}
extension KSOptions: KSOptionsAudioSessionPriming {}
private extension KSOptionsAudioSessionPriming {
    static var setAudioSession: Void { () }
}
#endif
#endif

@MainActor
protocol PlaybackAudioSessionBackend: AnyObject {
    var mixesWithOthers: Bool { get }
    func applyLaunchCategory(mixWithOthers: Bool) throws
    func primeOneTimePlayerAudioSession(preservingMixWithOthers: Bool)
    func applyPlaybackCategory(mixWithOthers: Bool, activate: Bool) throws
}

@MainActor
public final class PlaybackAudioSessionCoordinator {
    public static let shared: PlaybackAudioSessionCoordinator = {
        let coordinator = PlaybackAudioSessionCoordinator(backend: IOSPlaybackAudioSessionBackend.system)
        #if os(iOS)
        coordinator.observeCategoryChanges()
        #endif
        return coordinator
    }()

    private let backend: any PlaybackAudioSessionBackend
    private(set) var hasPrimedPlayerAudioSession = false
    private var needsExclusiveRestoration = false
    private var mixingSurfaceID: PlaybackSurfaceID?
    private var isRestoringMixingCategory = false
    #if os(iOS)
    private var routeChangeObserver: (any NSObjectProtocol)?
    #endif

    init(backend: any PlaybackAudioSessionBackend) {
        self.backend = backend
    }

    #if os(iOS)
    isolated deinit {
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
        }
    }
    #endif

    public func configureForLaunch(allowsMixing: Bool, mixWithOthers: Bool) {
        let shouldMix = allowsMixing && mixWithOthers
        if (try? backend.applyLaunchCategory(mixWithOthers: shouldMix)) != nil {
            needsExclusiveRestoration = shouldMix
        }
    }

    public func applyForPlayback(mixWithOthers: Bool, activate: Bool) {
        if mixWithOthers {
            // A failure to activate can still leave the mixing category applied.
            needsExclusiveRestoration = true
        }
        if !hasPrimedPlayerAudioSession {
            hasPrimedPlayerAudioSession = true
            backend.primeOneTimePlayerAudioSession(preservingMixWithOthers: mixWithOthers)
        }
        if (try? backend.applyPlaybackCategory(mixWithOthers: mixWithOthers, activate: activate)) != nil {
            needsExclusiveRestoration = mixWithOthers
        }
    }

    func applyForPlayback(mixWithOthers: Bool, for surfaceID: PlaybackSurfaceID) {
        mixingSurfaceID = mixWithOthers ? surfaceID : nil
        applyForPlayback(mixWithOthers: mixWithOthers, activate: true)
    }

    func releaseAudioFocus(for surfaceID: PlaybackSurfaceID) {
        if mixingSurfaceID == surfaceID {
            mixingSurfaceID = nil
        }
    }

    func restoreMixingCategoryAfterRouteChange() {
        guard mixingSurfaceID != nil, !isRestoringMixingCategory, !backend.mixesWithOthers else {
            return
        }
        isRestoringMixingCategory = true
        defer { isRestoringMixingCategory = false }
        try? backend.applyPlaybackCategory(mixWithOthers: true, activate: false)
    }

    /// Restore exclusive playback without activating the session or priming the player.
    public func restoreExclusiveCategory() {
        mixingSurfaceID = nil
        guard needsExclusiveRestoration else { return }
        if hasPrimedPlayerAudioSession {
            applyForPlayback(mixWithOthers: false, activate: false)
        } else {
            configureForLaunch(allowsMixing: false, mixWithOthers: false)
        }
    }

    #if os(iOS)
    private func observeCategoryChanges() {
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                == AVAudioSession.RouteChangeReason.categoryChange.rawValue else { return }
            // AVAudioSession posts route changes on a secondary thread.
            Task { @MainActor [weak self] in
                self?.restoreMixingCategoryAfterRouteChange()
            }
        }
    }
    #endif
}

@MainActor
final class IOSPlaybackAudioSessionBackend: PlaybackAudioSessionBackend {
    enum Category: Equatable {
        case standardPlayback
        case mixingPlayback
        case mixingPriming
        case longFormVideo
        case longFormFallback
    }

    private let setCategory: (Category) throws -> Void
    private let activateSession: () throws -> Void
    private let initializePlayerAudioSession: () -> Void
    private let readMixesWithOthers: () -> Bool

    var mixesWithOthers: Bool { readMixesWithOthers() }

    init(
        setCategory: @escaping (Category) throws -> Void,
        activateSession: @escaping () throws -> Void,
        initializePlayerAudioSession: @escaping () -> Void,
        readMixesWithOthers: @escaping () -> Bool
    ) {
        self.setCategory = setCategory
        self.activateSession = activateSession
        self.initializePlayerAudioSession = initializePlayerAudioSession
        self.readMixesWithOthers = readMixesWithOthers
    }

    func applyLaunchCategory(mixWithOthers: Bool) throws {
        try setCategory(mixWithOthers ? .mixingPlayback : .standardPlayback)
    }

    func primeOneTimePlayerAudioSession(preservingMixWithOthers: Bool) {
        // KSPlayer retains playAndRecord but its long-form video policy is rejected
        // for that category. Its one-time activation then keeps the mixing option.
        if preservingMixWithOthers {
            try? setCategory(.mixingPriming)
        }
        initializePlayerAudioSession()
    }

    func applyPlaybackCategory(mixWithOthers: Bool, activate: Bool) throws {
        if mixWithOthers {
            try setCategory(.mixingPlayback)
        } else {
            do {
                try setCategory(.longFormVideo)
            } catch {
                try setCategory(.longFormFallback)
            }
        }
        if activate {
            try activateSession()
        }
    }

    static var system: IOSPlaybackAudioSessionBackend {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        return IOSPlaybackAudioSessionBackend { category in
            switch category {
            case .standardPlayback:
                try session.setCategory(.playback, mode: .moviePlayback)
            case .mixingPlayback:
                try session.setCategory(.playback, mode: .moviePlayback, policy: .default, options: [.mixWithOthers])
            case .mixingPriming:
                try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers])
            case .longFormVideo:
                try session.setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo, options: [])
            case .longFormFallback:
                try session.setCategory(.playback, mode: .moviePlayback, policy: .default, options: [])
            }
        } activateSession: {
            try session.setActive(true)
        } initializePlayerAudioSession: {
            #if canImport(KSPlayer)
            _ = KSOptions.setAudioSession
            #endif
        } readMixesWithOthers: {
            session.categoryOptions.contains(.mixWithOthers)
        }
        #else
        return IOSPlaybackAudioSessionBackend(
            setCategory: { _ in },
            activateSession: {},
            initializePlayerAudioSession: {},
            readMixesWithOthers: { false }
        )
        #endif
    }
}
