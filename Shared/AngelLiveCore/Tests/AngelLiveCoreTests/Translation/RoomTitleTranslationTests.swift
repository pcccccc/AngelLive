import Foundation
import Observation
import Synchronization
import Testing
@testable import AngelLiveCore

@Suite("Room title translation", .serialized)
struct RoomTitleTranslationTests {
    @Test(arguments: [
        RoomTranslationError.appleTranslationUnsupported, .simulatorUnsupported,
        .languageResourcesRequired, .unavailable, .serviceUnavailable, .invalidResponse
    ])
    func nativeEngineFailuresRecommendManualCloudSetup(_ error: RoomTranslationError) {
        #expect(error.recommendsLLMFallback(for: .apple))
        let message = error.recoveryMessage(for: .apple)
        #expect(message.hasPrefix(error.localizedDescription))
        #expect(message.components(separatedBy: RoomTranslationEngine.llmSetupInstructions).count == 2)
        #expect(!error.recommendsLLMFallback(for: .llm))
        #expect(error.recoveryMessage(for: .llm) == error.localizedDescription)
    }

    @Test(arguments: [
        RoomTranslationError.invalidBaseURL, .invalidModel, .apiKeyRequired,
        .cloudConfigurationRequired, .unsupportedSourceLanguage, .secureStorage,
        .authentication, .rateLimited, .busy
    ], RoomTranslationEngine.allCases)
    func unrelatedFailuresKeepTheirOwnRecovery(
        _ error: RoomTranslationError,
        engine: RoomTranslationEngine
    ) {
        #expect(!error.recommendsLLMFallback(for: engine))
        #expect(error.recoveryMessage(for: engine) == error.localizedDescription)
    }

    @Test(arguments: RoomTranslationEngine.allCases, [false, true])
    @MainActor
    func currentTitleAndExplicitTestFailuresUseEngineSpecificRecovery(
        engine: RoomTranslationEngine,
        unknownFailure: Bool
    ) async throws {
        let fixture = SettingsFixture()
        fixture.settings.isEnabled = true
        fixture.settings.engine = engine
        try fixture.settings.saveCloudConfiguration(
            baseURL: "https://translation.example.invalid/v1",
            model: "fixture-model",
            apiKey: "fixture-secret"
        )
        let expectedError: RoomTranslationError = unknownFailure ? .serviceUnavailable : .languageResourcesRequired
        let error: any Error = unknownFailure ? URLError(.timedOut) : expectedError
        let provider = FailingTranslationProvider(error: error)
        let service = makeService(fixture: fixture, provider: provider)

        await service.translate("A neutral room title")
        #expect(service.displayTitle(for: "A neutral room title") == "A neutral room title")
        #expect(service.lastErrorMessage == expectedError.recoveryMessage(for: engine))
        #expect(fixture.settings.engine == engine)

        service.clearError()
        await #expect(throws: expectedError) {
            try await service.testTranslation()
        }
        #expect(service.lastErrorMessage == expectedError.recoveryMessage(for: engine))
        #expect(fixture.settings.engine == engine)
    }

    @Test(arguments: [false, true])
    @MainActor
    func retiredNativeFailureCannotPublishFallbackAfterEngineChange(explicitTest: Bool) async throws {
        let fixture = SettingsFixture()
        fixture.settings.isEnabled = true
        fixture.settings.engine = .apple
        let provider = ManualTranslationProvider()
        let service = makeService(fixture: fixture, provider: provider)
        let task = Task { @MainActor in
            if explicitTest {
                _ = try await service.testTranslation()
            } else {
                await service.translate("A neutral room title")
            }
        }
        await provider.waitForCallCount(1)
        fixture.settings.engine = .llm
        await provider.resumeAll(throwing: RoomTranslationError.invalidResponse)

        if explicitTest {
            await #expect(throws: CancellationError.self) { try await task.value }
        } else {
            try await task.value
        }
        #expect(service.lastErrorMessage == nil)
        #expect(fixture.settings.engine == .llm)
        #expect(await provider.callCount == 1)
    }

    @Test @MainActor
    func explicitTestTranslationDeadlineAndCallerCancellation() async throws {
        let fixture = SettingsFixture()
        fixture.settings.isEnabled = true
        fixture.settings.engine = .apple

        let hungProvider = ManualTranslationProvider()
        defer {
            Task { await hungProvider.resumeAll(throwing: CancellationError()) }
        }
        let timedService = makeService(
            fixture: fixture,
            provider: hungProvider,
            testTranslationTimeout: .milliseconds(50)
        )
        await #expect(throws: RoomTranslationError.unavailable) {
            _ = try await timedService.testTranslation()
        }
        #expect(timedService.lastErrorMessage == RoomTranslationError.unavailable.recoveryMessage(for: .apple))

        let cancelProvider = ManualTranslationProvider()
        defer {
            Task { await cancelProvider.resumeAll(throwing: CancellationError()) }
        }
        let cancelService = makeService(
            fixture: fixture,
            provider: cancelProvider,
            testTranslationTimeout: .seconds(10)
        )
        let task = Task { @MainActor in
            try await cancelService.testTranslation()
        }
        await cancelProvider.waitForCallCount(1)
        task.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        #expect(cancelService.lastErrorMessage == nil)
    }

    @Test @MainActor
    func aTitleCompletionInvalidatesOnlyItsOwnObservedKey() async {
        let fixture = SettingsFixture()
        fixture.settings.isEnabled = true
        let provider = RecordingTranslationProvider(result: "translated")
        let service = makeService(fixture: fixture, provider: provider)
        let invalidations = Mutex<[String]>([])
        for title in ["first", "second"] {
            withObservationTracking {
                _ = service.displayTitle(for: title)
            } onChange: {
                invalidations.withLock { $0.append(title) }
            }
        }
        await service.translate("second")
        #expect(invalidations.withLock { $0 } == ["second"])
        #expect(service.displayTitle(for: "second") == "translated")
        #expect(service.displayTitle(for: "first") == "first")
        await service.translate("first")
        #expect(invalidations.withLock { $0 } == ["second", "first"])
    }

    @Test @MainActor
    func concurrentCardsShareWorkAndReuseCache() async {
        let fixture = SettingsFixture()
        fixture.settings.isEnabled = true
        let provider = SlowTranslationProvider(result: "已翻译")
        let service = makeService(fixture: fixture, provider: provider)

        async let first: Void = service.translate("A neutral room title")
        async let second: Void = service.translate("A neutral room title")
        _ = await (first, second)
        #expect(await provider.callCount == 1)
        #expect(service.displayTitle(for: "A neutral room title") == "已翻译")

        await service.translate("A neutral room title")
        #expect(await provider.callCount == 1)
    }

    @Test @MainActor
    func cacheIsIsolatedByConfigurationAndDisableShowsOriginalImmediately() async {
        let fixture = SettingsFixture()
        fixture.settings.isEnabled = true
        let provider = CountingTranslationProvider()
        let service = makeService(fixture: fixture, provider: provider)

        await service.translate("A neutral room title")
        #expect(service.displayTitle(for: "A neutral room title") == "zh-Hans-1")
        fixture.settings.targetLanguage = "ja"
        #expect(service.displayTitle(for: "A neutral room title") == "A neutral room title")
        await service.translate("A neutral room title")
        #expect(service.displayTitle(for: "A neutral room title") == "ja-2")

        fixture.settings.isEnabled = false
        #expect(service.displayTitle(for: "A neutral room title") == "A neutral room title")
        #expect(await provider.callCount == 2)
    }

    @Test @MainActor
    func disabledOldRequestCannotPublishLateResult() async {
        let fixture = SettingsFixture()
        fixture.settings.isEnabled = true
        let provider = ManualTranslationProvider()
        let service = makeService(fixture: fixture, provider: provider)
        let task = Task { await service.translate("A delayed room title") }
        await provider.waitForCallCount(1)

        fixture.settings.isEnabled = false
        await provider.resumeAll(returning: "过期译文")
        await task.value
        #expect(service.displayTitle(for: "A delayed room title") == "A delayed room title")
        #expect(service.lastErrorMessage == nil)
    }

    @Test @MainActor
    func testTranslationBypassesCacheUsesDifferentSourceAndRejectsStaleFailure() async throws {
        let fixture = SettingsFixture()
        fixture.settings.targetLanguage = "en"
        let recorder = RecordingTranslationProvider(result: "Test title")
        let service = makeService(fixture: fixture, provider: recorder)

        #expect(try await service.testTranslation() == "Test title")
        #expect(try await service.testTranslation() == "Test title")
        let requests = await recorder.requests
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { $0.sourceLanguage == "ja" })
        #expect(requests.allSatisfy { $0.text == "これは翻訳のテストです" })
        #expect(requests.allSatisfy {
            !roomTranslationLanguagesMatch($0.sourceLanguage, $0.targetLanguage)
        })

        let delayed = ManualTranslationProvider()
        let staleService = makeService(fixture: fixture, provider: delayed)
        let staleTask = Task { try await staleService.testTranslation() }
        await delayed.waitForCallCount(1)
        fixture.settings.targetLanguage = "fr"
        await delayed.resumeAll(throwing: RoomTranslationError.authentication)
        do {
            _ = try await staleTask.value
            Issue.record("A stale test request must not report success")
        } catch is CancellationError {
        } catch {
            Issue.record("Expected CancellationError, received \(error)")
        }
        #expect(staleService.lastErrorMessage == nil)
    }

    @MainActor
    private func makeService(
        fixture: SettingsFixture,
        provider: any RoomTranslationProvider,
        testTranslationTimeout: Duration = .seconds(30)
    ) -> RoomTitleTranslationService {
        RoomTitleTranslationService(
            settings: fixture.settings,
            languageDetector: FixedLanguageDetector(language: "en"),
            appleProvider: provider,
            llmProvider: provider,
            danmakuBroker: DanmakuTranslationBroker(cloudMinimumRequestInterval: .zero),
            testTranslationTimeout: testTranslationTimeout
        )
    }
}

private struct FailingTranslationProvider: RoomTranslationProvider {
    let error: any Error

    func translate(_ request: RoomTranslationRequest) async throws -> String {
        throw error
    }
}

private actor SlowTranslationProvider: RoomTranslationProvider {
    let result: String
    private(set) var callCount = 0
    init(result: String) { self.result = result }
    func translate(_ request: RoomTranslationRequest) async throws -> String {
        callCount += 1
        try await Task.sleep(for: .milliseconds(50))
        return result
    }
}

private actor CountingTranslationProvider: RoomTranslationProvider {
    private(set) var callCount = 0
    func translate(_ request: RoomTranslationRequest) async throws -> String {
        callCount += 1
        return "\(request.targetLanguage)-\(callCount)"
    }
}

private actor ManualTranslationProvider: RoomTranslationProvider {
    private var continuations: [CheckedContinuation<String, any Error>] = []
    private(set) var callCount = 0

    func translate(_ request: RoomTranslationRequest) async throws -> String {
        callCount += 1
        return try await withCheckedThrowingContinuation { continuations.append($0) }
    }

    func waitForCallCount(_ expected: Int) async {
        while callCount < expected { await Task.yield() }
    }

    func resumeAll(returning value: String) {
        let pending = continuations
        continuations.removeAll()
        for continuation in pending { continuation.resume(returning: value) }
    }

    func resumeAll(throwing error: any Error) {
        let pending = continuations
        continuations.removeAll()
        for continuation in pending { continuation.resume(throwing: error) }
    }
}
