import Foundation
import Observation
import Testing
@testable import AngelLiveCore

@Suite("Settings across instances")
@MainActor
struct SettingModelCrossInstanceSyncTests {
    private func check<Model: AnyObject, Value: Equatable, Stored: Equatable>(
        make: (UserDefaults, ObservationRegistrar) -> Model,
        paths: [PartialKeyPath<Model>],
        _ path: ReferenceWritableKeyPath<Model, Value>,
        key: String, initial: Value, write value: Value, stored: Stored,
        related: [PartialKeyPath<Model>] = []
    ) async throws {
        let suite = "SettingModelCrossInstanceSyncTests.\(UUID())"
        let otherSuite = "SettingModelCrossInstanceSyncTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let otherDefaults = try #require(UserDefaults(suiteName: otherSuite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            otherDefaults.removePersistentDomain(forName: otherSuite)
        }
        let changes = ObservationRegistrar()
        let writer = make(defaults, changes)
        let reader = make(defaults, changes)
        let other = make(otherDefaults, ObservationRegistrar())

        await confirmation("Unrelated observations for \(key)", expectedCount: 0) { unrelated in
            withObservationTracking {
                for otherPath in paths where otherPath != path && !related.contains(otherPath) {
                    _ = reader[keyPath: otherPath]
                }
                _ = other[keyPath: path]
            } onChange: { unrelated() }

            await confirmation("Change to \(key)") { changed in
                let previous = withObservationTracking { reader[keyPath: path] } onChange: { changed() }
                #expect(previous == initial)
                writer[keyPath: path] = value
                #expect(reader[keyPath: path] == value)
                #expect(writer[keyPath: path] == value)
                #expect(other[keyPath: path] == initial)
                #expect(defaults.object(forKey: key) as? Stored == stored)
                #expect(otherDefaults.object(forKey: key) == nil)
            }
        }
    }

    @Test func generalPreferencesNotifyAndPersist() async throws {
        typealias Model = GeneralSettingModel
        let make = Model.init(defaults:changes:)
        let paths: [PartialKeyPath<Model>] = [
            \.vodAutoplayEnabled, \.roomEntryAnimation, \.generalDisableMaterialBackground,
            \.globalGeneralSettingFavoriteStyle, \.enablePlayerGesture, \.developerModeEnabled,
            \.tvStartupTab, \.tvLastVisitedTabRawValue
        ]
        try await check(make: make, paths: paths, \.vodAutoplayEnabled, key: Model.globalVodAutoplay,
                        initial: true, write: false, stored: false)
        try await check(make: make, paths: paths, \.roomEntryAnimation, key: Model.roomEntryAnimationKey,
                        initial: .zoom, write: .push, stored: RoomEntryAnimation.push.rawValue)
        try await check(make: make, paths: paths, \.generalDisableMaterialBackground, key: Model.globalGeneralDisableMaterialBackground,
                        initial: false, write: true, stored: true)
        try await check(make: make, paths: paths, \.globalGeneralSettingFavoriteStyle, key: Model.globalGeneralSettingFavoriteStyle,
                        initial: 0, write: 2, stored: 2)
        try await check(make: make, paths: paths, \.enablePlayerGesture, key: Model.globalEnablePlayerGesture,
                        initial: true, write: false, stored: false)
        try await check(make: make, paths: paths, \.developerModeEnabled, key: Model.globalDeveloperMode,
                        initial: false, write: true, stored: true)
        try await check(make: make, paths: paths, \.tvStartupTab, key: "SimpleLive.Setting.tvStartupTab",
                        initial: .recommended, write: .lastVisited, stored: "lastVisited")
        try await check(make: make, paths: paths, \.tvLastVisitedTabRawValue, key: "SimpleLive.Setting.tvLastVisitedTab",
                        initial: nil, write: "search", stored: "search")
    }

    @Test func startupChoiceAndLastVisitedPageAreIndependent() throws {
        let suite = "SettingModelCrossInstanceSyncTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("unknown", forKey: GeneralSettingModel.tvStartupTabKey)
        let model = GeneralSettingModel(defaults: defaults, changes: ObservationRegistrar())
        #expect(model.tvStartupTab == .recommended)
        #expect(TVStartupTab.allCases.map(\.displayTitle) == ["推荐", "收藏", "平台", "上次所在页"])

        model.tvStartupTab = .favorites
        model.tvLastVisitedTabRawValue = "settings"
        let reopened = GeneralSettingModel(defaults: defaults, changes: ObservationRegistrar())
        #expect(reopened.tvStartupTab == .favorites)
        #expect(reopened.tvLastVisitedTabRawValue == "settings")
        model.tvLastVisitedTabRawValue = nil
        #expect(defaults.object(forKey: GeneralSettingModel.tvLastVisitedTabKey) == nil)
        #expect(reopened.tvStartupTab == .favorites)
    }

    @Test func playerPreferencesNotifyAndPersist() async throws {
        typealias Model = PlayerSettingModel
        let make = Model.init(defaults:changes:)
        let paths: [PartialKeyPath<Model>] = [
            \.defaultPlaybackQuality, \.videoScaleMode, \.hasUserSetVideoScaleMode,
            \.openExitPlayerViewWhenLiveEnd, \.openExitPlayerViewWhenLiveEndSecond,
            \.openExitPlayerViewWhenLiveEndSecondIndex, \.enableBackgroundAudio,
            \.enableAutoPiPOnBackground, \.mixWithOtherAudio, \.playerKernel
        ]
        try await check(make: make, paths: paths, \.defaultPlaybackQuality, key: Model.globalDefaultPlaybackQuality,
                        initial: .highest, write: .balanced, stored: DefaultPlaybackQuality.balanced.rawValue)
        try await check(make: make, paths: paths, \.videoScaleMode, key: Model.globalVideoScaleMode,
                        initial: .fit, write: .fill, stored: VideoScaleMode.fill.rawValue, related: [\.hasUserSetVideoScaleMode])
        try await check(make: make, paths: paths, \.openExitPlayerViewWhenLiveEnd, key: Model.globalOpenExitPlayerViewWhenLiveEnd,
                        initial: false, write: true, stored: true)
        try await check(make: make, paths: paths, \.openExitPlayerViewWhenLiveEndSecond, key: Model.globalOpenExitPlayerViewWhenLiveEndSecond,
                        initial: 180, write: 300, stored: 300)
        try await check(make: make, paths: paths, \.openExitPlayerViewWhenLiveEndSecondIndex, key: Model.globalOpenExitPlayerViewWhenLiveEndSecondIndex,
                        initial: 2, write: 3, stored: 3)
        try await check(make: make, paths: paths, \.enableBackgroundAudio, key: Model.globalEnableBackgroundAudio,
                        initial: false, write: true, stored: true)
        try await check(make: make, paths: paths, \.enableAutoPiPOnBackground, key: Model.globalEnableAutoPiPOnBackground,
                        initial: false, write: true, stored: true)
        try await check(make: make, paths: paths, \.mixWithOtherAudio, key: Model.globalMixWithOtherAudio,
                        initial: false, write: true, stored: true)
    }

    @Test func retiredKernelPreferenceFallsBackToKSPlayer() throws {
        let suite = "SettingModelCrossInstanceSyncTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(1, forKey: PlayerSettingModel.globalPlayerKernel)
        let model = PlayerSettingModel(defaults: defaults, changes: ObservationRegistrar())

        #expect(model.playerKernel == .ksplayer)
        #expect(defaults.integer(forKey: PlayerSettingModel.globalPlayerKernel) == 1)
        model.playerKernel = .ksplayer
        #expect(defaults.integer(forKey: PlayerSettingModel.globalPlayerKernel) == PlayerKernel.ksplayer.rawValue)
    }

    @Test func firstExplicitDefaultScaleNotifiesPresence() async throws {
        let suite = "SettingModelCrossInstanceSyncTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let changes = ObservationRegistrar()
        let writer = PlayerSettingModel(defaults: defaults, changes: changes)
        let reader = PlayerSettingModel(defaults: defaults, changes: changes)

        #expect(reader.videoScaleMode == .fit)
        #expect(!reader.hasUserSetVideoScaleMode)
        await confirmation("Explicit scale preference") { changed in
            _ = withObservationTracking { reader.hasUserSetVideoScaleMode } onChange: { changed() }
            writer.videoScaleMode = .fit
            #expect(reader.hasUserSetVideoScaleMode)
            #expect(writer.hasUserSetVideoScaleMode)
            #expect(reader.videoScaleMode == .fit)
            #expect(defaults.object(forKey: PlayerSettingModel.globalVideoScaleMode) as? Int == VideoScaleMode.fit.rawValue)
        }
    }

    @Test func timeSelectionNotifiesBothPersistedValues() async throws {
        let suite = "SettingModelCrossInstanceSyncTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let changes = ObservationRegistrar()
        let writer = PlayerSettingModel(defaults: defaults, changes: changes)
        let reader = PlayerSettingModel(defaults: defaults, changes: changes)

        await confirmation("Time values", expectedCount: 2) { changed in
            _ = withObservationTracking { reader.openExitPlayerViewWhenLiveEndSecond } onChange: { changed() }
            _ = withObservationTracking { reader.openExitPlayerViewWhenLiveEndSecondIndex } onChange: { changed() }
            writer.getTimeSecond(index: 4)
            #expect(reader.openExitPlayerViewWhenLiveEndSecond == 600)
            #expect(reader.openExitPlayerViewWhenLiveEndSecondIndex == 4)
            #expect(defaults.integer(forKey: PlayerSettingModel.globalOpenExitPlayerViewWhenLiveEndSecond) == 600)
            #expect(defaults.integer(forKey: PlayerSettingModel.globalOpenExitPlayerViewWhenLiveEndSecondIndex) == 4)
        }
    }
}
