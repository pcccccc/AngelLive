import Foundation
import Observation
import Testing
@testable import AngelLiveCore

@Suite @MainActor
struct DanmakuIngestionTests {
    private let suite = "DanmakuIngestionTests.\(UUID())"
    private let defaults: UserDefaults
    private let settings: RoomTranslationSettings
    private let pipeline: DanmakuTranslationPipeline
    private let filter = CountingFilter()
    private let message = DanmakuDisplayMessage(text: "original", nickname: "viewer", color: 0xFFFFFF)

    init() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        let settings = RoomTranslationSettings(defaults: defaults, secretStorage: EmptyStorage())
        settings.engine = .apple
        self.defaults = defaults
        self.settings = settings
        pipeline = DanmakuTranslationPipeline(
            settings: settings, languageDetector: Detector(),
            appleProvider: Provider(), llmProvider: Provider(), broker: DanmakuTranslationBroker()
        )
    }

    @Test(arguments: [false, true])
    func translationOnlyRechecksTheOriginalWhenKeywordsChange(changed: Bool) async {
        defer { defaults.removePersistentDomain(forName: suite) }
        settings.isDanmakuEnabled = true
        var delivered: [String] = []
        pipeline.ingest(message, filter: filter) { delivered.append($0.text) }
        #expect(filter.checked == ["original"])
        #expect(delivered.isEmpty)
        if changed {
            filter.blocked = message.text
            filter.blockedKeywordsVersion += 1
        }
        // Queue order guarantees that the first callback has run, even if suppressed.
        await withCheckedContinuation { done in
            pipeline.enqueue(message) { _ in done.resume() }
        }
        #expect(filter.checked == (changed ? ["original", "original"] : ["original"]))
        #expect(delivered == (changed ? [] : ["translated"]))
    }

    @Test(arguments: [false, true])
    func disabledOrSuspendedTranslationDeliversImmediately(suspended: Bool) {
        defer { defaults.removePersistentDomain(forName: suite) }
        settings.isDanmakuEnabled = suspended
        var delivered: [DanmakuDisplayMessage] = []
        pipeline.ingest(message, filter: filter, isTranslationSuspended: suspended) { delivered.append($0) }
        #expect(filter.checked == ["original"])
        #expect(delivered == [message])
    }

    @Test
    func hidingTheOverlayStillFeedsChatAndHonorsBlocks() {
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DanmuSettingModel(defaults: defaults, changes: ObservationRegistrar())
        preferences.showDanmu = false
        var delivered: [DanmakuDisplayMessage] = []
        pipeline.ingest(message, danmuSettings: preferences) { delivered.append($0) }
        preferences.blockedKeywords = ["Original"]
        pipeline.ingest(message, danmuSettings: preferences) { delivered.append($0) }
        #expect(delivered == [message])
    }

    @Test
    func disablingPreservesOrderAndResetRetiresThePreviousRoom() {
        defer { defaults.removePersistentDomain(forName: suite) }
        var delivered: [String] = []
        settings.isDanmakuEnabled = true
        pipeline.ingest(message, filter: filter) { _ in delivered.append("old room") }
        pipeline.reset()
        pipeline.ingest(message, filter: filter) { _ in delivered.append("pending") }
        settings.isDanmakuEnabled = false
        pipeline.ingest(message, filter: filter) { _ in delivered.append("current") }
        #expect(delivered == ["pending", "current"])
        #expect(filter.checked.count == 3)
    }

    @Test
    func flushingPendingOriginalsCanBlockTheNewMessage() {
        defer { defaults.removePersistentDomain(forName: suite) }
        settings.isDanmakuEnabled = true
        pipeline.ingest(message, filter: filter) { [filter] delivered in
            filter.blocked = delivered.text
            filter.blockedKeywordsVersion += 1
        }
        settings.isDanmakuEnabled = false
        pipeline.ingest(message, filter: filter) { _ in Issue.record("New block must apply immediately") }
        #expect(filter.checked == ["original", "original", "original"])
    }

    @MainActor private final class CountingFilter: DanmakuKeywordFiltering {
        var checked: [String] = []
        var blockedKeywordsVersion: UInt64 = 0
        var blocked: String?
        func shouldBlockDanmu(_ text: String) -> Bool {
            checked.append(text)
            return blocked == text
        }
    }

    private struct Detector: RoomTitleLanguageDetecting {
        func sourceLanguage(for text: String) -> String? { "en" }
    }

    private struct Provider: RoomTranslationProvider {
        func translate(_ request: RoomTranslationRequest) async throws -> String { "translated" }
    }

    private struct EmptyStorage: RoomTranslationSecretStorage {
        func read() throws -> Data? { nil }
        func write(_ data: Data) throws { Issue.record("Unexpected key write") }
        func delete() throws { Issue.record("Unexpected key deletion") }
    }
}
