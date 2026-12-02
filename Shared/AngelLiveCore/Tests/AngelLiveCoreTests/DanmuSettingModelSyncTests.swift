import Foundation
import Observation
import Testing
@testable import AngelLiveCore

@Suite("Danmu settings across windows")
@MainActor
struct DanmuSettingModelSyncTests {
    @Test func eachPreferenceNotifiesTheOtherWindowAndPersistsInItsSuite() async throws {
        let suite = "DanmuSettingModelSyncTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let changes = ObservationRegistrar()
        let settings = DanmuSettingModel(defaults: defaults, changes: changes)
        let player = DanmuSettingModel(defaults: defaults, changes: changes)

        func check<Value: Equatable>(
            _ path: ReferenceWritableKeyPath<DanmuSettingModel, Value>,
            key: String, initial: Value, write value: Value, expected: Value? = nil
        ) async {
            await confirmation("Change to \(key)") { changed in
                let previous = withObservationTracking { player[keyPath: path] } onChange: { changed() }
                #expect(previous == initial)
                settings[keyPath: path] = value
                #expect(player[keyPath: path] == (expected ?? value))
                #expect(settings[keyPath: path] == player[keyPath: path])
                #expect(defaults.object(forKey: key) != nil)
            }
        }

        typealias Model = DanmuSettingModel
        #if os(tvOS)
        let defaultFontSize = 50
        #else
        let defaultFontSize = 15
        #endif
        await check(\.showDanmu, key: Model.globalShowDanmu, initial: true, write: false)
        await check(\.showColorDanmu, key: Model.globalShowColorDanmu, initial: true, write: false)
        await check(\.danmuTopMargin, key: Model.globalDanmuTopMargin, initial: 0, write: 8)
        await check(\.danmuBottomMargin, key: Model.globalDanmuBottomMargin, initial: 0, write: 12)
        await check(\.danmuFontSize, key: Model.globalDanmuFontSize, initial: defaultFontSize, write: 40)
        await check(\.danmuSpeed, key: Model.globalDanmuSpeed, initial: 0.7, write: 0.85)
        await check(\.danmuAlpha, key: Model.globalDanmuAlpha, initial: 1, write: 0.5)
        await check(\.danmuAreaIndex, key: Model.globalDanmuAreaIndex, initial: 2, write: 4)
        await check(\.danmuFontSizeIndex, key: Model.globalDanmuFontSizeIndex, initial: 1, write: 3)
        await check(\.danmuSpeedIndex, key: Model.globalDanmuSpeedIndex, initial: 1, write: 2)
        await check(\.avoidanceMode, key: Model.globalDanmuAvoidanceMode, initial: .off, write: .personPriority)
        await check(\.blockedKeywords, key: Model.globalDanmuBlockedKeywords,
                    initial: [], write: [" mute ", "MUTE", ""], expected: ["mute"])
        #expect(defaults.stringArray(forKey: Model.globalDanmuBlockedKeywords) == ["mute"])
    }

    @Test func unrelatedKeysAndIndependentSuitesDoNotNotifyThePlayer() async throws {
        let suite = "DanmuSettingModelSyncTests.\(UUID())"
        let otherSuite = "DanmuSettingModelSyncTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let otherDefaults = try #require(UserDefaults(suiteName: otherSuite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            otherDefaults.removePersistentDomain(forName: otherSuite)
        }
        let changes = ObservationRegistrar()
        let player = DanmuSettingModel(defaults: defaults, changes: changes)
        let settings = DanmuSettingModel(defaults: defaults, changes: changes)
        let other = DanmuSettingModel(defaults: otherDefaults, changes: .init())

        await confirmation(expectedCount: 0) { changed in
            _ = withObservationTracking { player.danmuAlpha } onChange: { changed() }
            settings.danmuSpeed = 0.85
            other.danmuAlpha = 0.75
            #expect(player.danmuAlpha == 1)
            #expect(other.danmuAlpha == 0.75)
        }
    }
}
