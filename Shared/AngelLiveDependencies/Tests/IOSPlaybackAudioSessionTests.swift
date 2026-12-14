import AngelLiveCore
import Foundation
import Observation
import Testing
@testable import AngelLiveDependencies

@MainActor
struct IOSPlaybackAudioSessionTests {
    @Test func defaultSessionDoesNotConfigureOrRegisterMixing() throws {
        let suite = "audio-session-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = PlayerSettingModel(defaults: defaults, changes: ObservationRegistrar())
        let recorder = Recorder()
        let coordinator = recorder.coordinator()
        let session = KSPlayerPlaybackSession(role: .primary, supportedGlobalCapabilities: [.audioFocus], registry: PlaybackSessionRegistry(), audioSessionCoordinator: coordinator, playerSettings: settings, notificationObject: defaults)
        #expect(session.activate())
        settings.mixWithOtherAudio = true
        settings.mixWithOtherAudio = false
        recorder.mixesWithOthers = false
        coordinator.restoreMixingCategoryAfterRouteChange()
        #expect(recorder.events.isEmpty)
        session.invalidate()
    }

    @Test func mixingFollowsPreferenceAndFocusOwnership() throws {
        let suite = "audio-session-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = PlayerSettingModel(defaults: defaults, changes: ObservationRegistrar())
        let recorder = Recorder()
        let coordinator = recorder.coordinator()
        let registry = PlaybackSessionRegistry()
        let first = KSPlayerPlaybackSession(role: .primary, supportedGlobalCapabilities: [.audioFocus], allowsAudioMixing: true, registry: registry, audioSessionCoordinator: coordinator, playerSettings: settings, notificationObject: defaults)
        let second = KSPlayerPlaybackSession(role: .secondary, supportedGlobalCapabilities: [.audioFocus], allowsAudioMixing: true, registry: registry, audioSessionCoordinator: coordinator, playerSettings: settings, notificationObject: defaults)
        #expect(first.activate())
        #expect(first.owns(.audioFocus))
        recorder.events.removeAll()
        settings.mixWithOtherAudio = true
        #expect(recorder.events == [.category(.mixingPlayback), .activate])
        recorder.events.removeAll()
        settings.mixWithOtherAudio = false
        #expect(recorder.events == [.category(.longFormVideo), .activate])
        settings.mixWithOtherAudio = true
        recorder.events.removeAll()
        #expect(second.activate())
        #expect(!first.owns(.audioFocus) && second.owns(.audioFocus))
        #expect(recorder.events == [.category(.mixingPlayback), .activate])
        second.invalidate()
        #expect(first.owns(.audioFocus))
        recorder.mixesWithOthers = false
        recorder.events.removeAll()
        coordinator.restoreMixingCategoryAfterRouteChange()
        #expect(recorder.events == [.category(.mixingPlayback)])
        first.invalidate()
        recorder.mixesWithOthers = false
        recorder.events.removeAll()
        coordinator.restoreMixingCategoryAfterRouteChange()
        #expect(recorder.events.isEmpty)
    }
    private enum Event: Equatable {
        case category(IOSPlaybackAudioSessionBackend.Category)
        case initializePlayer
        case activate
    }

    @MainActor
    private final class Recorder {
        enum RoutePolicyError: Error {
            case unsupported
        }

        var events: [Event] = []
        var mixesWithOthers = false
        var onCategoryWrite: (() -> Void)?

        func coordinator(rejectsLongFormVideo: Bool = false) -> PlaybackAudioSessionCoordinator {
            let backend = IOSPlaybackAudioSessionBackend { category in
                self.events.append(.category(category))
                if rejectsLongFormVideo, category == .longFormVideo {
                    throw RoutePolicyError.unsupported
                }
                self.onCategoryWrite?()
                self.mixesWithOthers = category == .mixingPlayback || category == .mixingPriming
            } activateSession: {
                self.events.append(.activate)
            } initializePlayerAudioSession: {
                self.events.append(.initializePlayer)
            } readMixesWithOthers: {
                self.mixesWithOthers
            }
            return PlaybackAudioSessionCoordinator(backend: backend)
        }
    }

    @Test func launchConfiguresCategoryWithoutActivationOrPlayerInitialization() {
        let recorder = Recorder()
        let coordinator = recorder.coordinator()

        coordinator.configureForLaunch(isFullUI: true, mixWithOthers: true)
        coordinator.configureForLaunch(isFullUI: false, mixWithOthers: true)
        coordinator.configureForLaunch(isFullUI: true, mixWithOthers: false)

        #expect(recorder.events == [
            .category(.mixingPlayback), .category(.standardPlayback), .category(.standardPlayback)
        ])
        #expect(!coordinator.hasPrimedPlayerAudioSession)
    }

    @Test func firstMixingPlaybackProtectsPlayerInitialization() {
        let recorder = Recorder()
        let coordinator = recorder.coordinator()

        coordinator.applyForPlayback(mixWithOthers: true, activate: true)

        #expect(recorder.events == [
            .category(.mixingPriming), .initializePlayer, .category(.mixingPlayback), .activate
        ])
        #expect(coordinator.hasPrimedPlayerAudioSession)
    }

    @Test func activePlaybackSwitchesInBothDirectionsWithoutRepriming() {
        let recorder = Recorder()
        let coordinator = recorder.coordinator()

        coordinator.applyForPlayback(mixWithOthers: false, activate: true)
        coordinator.applyForPlayback(mixWithOthers: true, activate: true)
        coordinator.applyForPlayback(mixWithOthers: false, activate: true)

        #expect(recorder.events == [
            .initializePlayer, .category(.longFormVideo), .activate,
            .category(.mixingPlayback), .activate,
            .category(.longFormVideo), .activate
        ])
    }

    @Test func unsupportedLongFormVideoFallsBackBeforeActivation() {
        let recorder = Recorder()
        let coordinator = recorder.coordinator(rejectsLongFormVideo: true)

        coordinator.applyForPlayback(mixWithOthers: false, activate: true)

        #expect(recorder.events == [
            .initializePlayer, .category(.longFormVideo), .category(.longFormFallback), .activate
        ])
    }

    @Test func leavingFullUIRestoresExclusiveCategoryWithoutActivation() {
        let recorder = Recorder()
        let coordinator = recorder.coordinator()

        coordinator.configureForLaunch(isFullUI: true, mixWithOthers: true)
        coordinator.restoreExclusiveCategoryAfterFullUI()
        #expect(recorder.events == [.category(.mixingPlayback), .category(.standardPlayback)])
        #expect(!coordinator.hasPrimedPlayerAudioSession)

        coordinator.applyForPlayback(mixWithOthers: true, activate: true)
        recorder.events.removeAll()
        coordinator.restoreExclusiveCategoryAfterFullUI()
        coordinator.restoreExclusiveCategoryAfterFullUI()

        #expect(recorder.events == [.category(.longFormVideo)])
    }

    @Test func categoryOverrideDuringMixingIsRepairedWithoutReactivation() {
        let recorder = Recorder()
        let coordinator = recorder.coordinator()
        let owner = PlaybackSurfaceID()
        coordinator.applyForPlayback(mixWithOthers: true, for: owner)
        recorder.events.removeAll()

        coordinator.restoreMixingCategoryAfterRouteChange()
        #expect(recorder.events.isEmpty)

        recorder.mixesWithOthers = false
        recorder.onCategoryWrite = { [weak coordinator] in
            coordinator?.restoreMixingCategoryAfterRouteChange()
        }
        coordinator.restoreMixingCategoryAfterRouteChange()

        #expect(recorder.mixesWithOthers)
        #expect(recorder.events == [.category(.mixingPlayback)])
    }

    @Test func categoryRepairFollowsAudioFocusAcrossSurfaces() {
        let recorder = Recorder()
        let coordinator = recorder.coordinator()
        let first = PlaybackSurfaceID()
        let second = PlaybackSurfaceID()
        coordinator.applyForPlayback(mixWithOthers: true, for: first)
        coordinator.applyForPlayback(mixWithOthers: true, for: second)
        coordinator.releaseAudioFocus(for: first)
        recorder.mixesWithOthers = false
        recorder.events.removeAll()

        coordinator.restoreMixingCategoryAfterRouteChange()
        #expect(recorder.events == [.category(.mixingPlayback)])

        coordinator.releaseAudioFocus(for: second)
        recorder.mixesWithOthers = false
        recorder.events.removeAll()
        coordinator.restoreMixingCategoryAfterRouteChange()
        #expect(recorder.events.isEmpty)
    }
}
