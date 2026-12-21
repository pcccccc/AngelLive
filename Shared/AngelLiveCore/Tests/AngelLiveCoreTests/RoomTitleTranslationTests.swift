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
    func cloudAvailabilitySeparatesConfigurationCredentialsAndSecureStorage() async throws {
        let fixture = SettingsFixture()
        fixture.settings.engine = .llm
        #expect(fixture.settings.availabilityError == .cloudConfigurationRequired)
        #expect(fixture.settings.availabilityMessage == RoomTranslationError.cloudConfigurationRequired.localizedDescription)
        try fixture.settings.saveCloudConfiguration(
            baseURL: "https://translation.example.invalid/v1",
            model: "fixture-model",
            apiKey: "fixture-secret"
        )
        #expect(fixture.settings.availabilityError == nil)
        fixture.secrets.readError = true
        #expect(fixture.settings.availabilityError == nil)
        await fixture.settings.reloadAPIKey()
        #expect(fixture.settings.availabilityError == .secureStorage)
        fixture.secrets.readError = false
        try fixture.settings.deleteAPIKey()
        #expect(fixture.settings.availabilityError == .apiKeyRequired)
    }

    @Test @MainActor
    func cloudSettingsBindSecretToEndpointAndPreserveItOnlyForSameEndpoint() throws {
        let fixture = SettingsFixture()
        let settings = fixture.settings
        #expect(!settings.isEnabled)

        try settings.saveCloudConfiguration(
            baseURL: " https://api.example.invalid/openai/ ",
            model: " fixture-model ",
            apiKey: " fixture-secret "
        )
        #expect(settings.cloudBaseURL == "https://api.example.invalid/openai")
        #expect(settings.cloudModel == "fixture-model")
        #expect(settings.hasAPIKey)
        #expect(try settings.cloudConfiguration().apiKey == "fixture-secret")

        try settings.saveCloudConfiguration(
            baseURL: "https://api.example.invalid/openai",
            model: "fixture-model-2",
            apiKey: ""
        )
        #expect(try settings.cloudConfiguration().apiKey == "fixture-secret")
        #expect(throws: RoomTranslationError.apiKeyRequired) {
            try settings.saveCloudConfiguration(
                baseURL: "https://other.example.invalid/v4",
                model: "fixture-model",
                apiKey: ""
            )
        }
        #expect(settings.cloudBaseURL == "https://api.example.invalid/openai")
    }

    @Test @MainActor
    func asyncCloudChangesUseBackgroundStorageAndWaitForAnUnchangedEndpointsKey() async throws {
        let fixture = SettingsFixture()
        let endpoint = "https://translation.example.invalid/v1"
        try await fixture.settings.saveCloudConfigurationAsync(
            baseURL: " \(endpoint)/ ", model: " first ", apiKey: " fixture-value "
        )
        #expect(fixture.settings.cloudBaseURL == endpoint)
        #expect(fixture.settings.cloudModel == "first")
        #expect(fixture.settings.hasAPIKey)
        #expect(fixture.secrets.writeCount == 1)

        let restored = RoomTranslationSettings(defaults: fixture.defaults, secretStorage: fixture.secrets)
        let initial = restored.revision
        try await restored.saveCloudConfigurationAsync(baseURL: endpoint + "/", model: "next", apiKey: " ")
        #expect(restored.revision == initial + 1)
        #expect(try restored.cloudConfiguration().apiKey == "fixture-value")
        #expect(restored.cloudModel == "next")
        #expect(fixture.secrets.writeCount == 1)
        await #expect(throws: RoomTranslationError.apiKeyRequired) {
            try await restored.saveCloudConfigurationAsync(
                baseURL: "https://other.example.invalid/v1", model: "next", apiKey: ""
            )
        }
        #expect(restored.revision == initial + 1)
        try await restored.deleteAPIKeyAsync()
        #expect(restored.revision == initial + 2)
        #expect(!restored.hasAPIKey)
        #expect(throws: RoomTranslationError.apiKeyRequired) { _ = try restored.cloudConfiguration() }
        #expect(fixture.secrets.deleteCount == 1)
        #expect(!fixture.secrets.mutatedOnMainThread)
    }

    @Test @MainActor
    func failedAsyncCloudChangesKeepTheCommittedConfigurationAndRevision() async throws {
        let fixture = SettingsFixture()
        let settings = fixture.settings
        let endpoint = "https://translation.example.invalid/v1"
        try await settings.saveCloudConfigurationAsync(baseURL: endpoint, model: "first", apiKey: "fixture-first")
        let revision = settings.revision
        fixture.secrets.mutationError = true
        await #expect(throws: RoomTranslationError.secureStorage) {
            try await settings.saveCloudConfigurationAsync(
                baseURL: "https://other.example.invalid/v1", model: "second", apiKey: "fixture-second"
            )
        }
        await #expect(throws: RoomTranslationError.secureStorage) { try await settings.deleteAPIKeyAsync() }
        #expect(settings.revision == revision)
        #expect(settings.cloudBaseURL == endpoint)
        #expect(settings.cloudModel == "first")
        #expect(settings.hasAPIKey)
        #expect(try settings.cloudConfiguration().apiKey == "fixture-first")
        let cold = RoomTranslationSettings(defaults: fixture.defaults, secretStorage: fixture.secrets)
        let restored = try await cold.cloudConfigurationAsync()
        #expect(cold.revision == revision)
        #expect(restored.baseURL.absoluteString == endpoint)
        #expect(restored.model == "first")
        #expect(restored.apiKey == "fixture-first")
    }

    @Test @MainActor
    func cancellationAfterStorageCommitStillPublishesBeforeTheNextEdit() async throws {
        let fixture = SettingsFixture()
        let (committed, didCommit) = AsyncStream.makeStream(of: Void.self)
        let (release, resume) = AsyncStream.makeStream(of: Void.self)
        let storage = MemoryTranslationSecretStorage(didWrite: {
            didCommit.yield(())
            for await _ in release { break }
        })
        let settings = RoomTranslationSettings(defaults: fixture.defaults, secretStorage: storage)
        let endpoint = "https://translation.example.invalid/v1"
        let initial = settings.revision
        let save = Task {
            try await settings.saveCloudConfigurationAsync(baseURL: endpoint, model: "first", apiKey: "fixture-value")
        }
        for await _ in committed { break }
        #expect(settings.revision == initial)
        #expect(!settings.hasAPIKey)
        #expect(throws: RoomTranslationError.busy) { try settings.deleteAPIKey() }
        #expect(throws: RoomTranslationError.busy) {
            try settings.saveCloudConfiguration(baseURL: endpoint, model: "other", apiKey: "fixture-other")
        }
        let (started, didStart) = AsyncStream.makeStream(of: Void.self)
        let edit = Task {
            didStart.yield(())
            try await settings.saveCloudConfigurationAsync(baseURL: endpoint, model: "second", apiKey: "")
        }
        for await _ in started { break }
        save.cancel()
        resume.finish()
        try await save.value
        try await edit.value
        #expect(settings.revision == initial + 2)
        #expect(settings.cloudModel == "second")
        #expect(try settings.cloudConfiguration().apiKey == "fixture-value")
        #expect(storage.writeCount == 1)
        #expect(storage.deleteCount == 0)
    }

    @Test @MainActor
    func mismatchedKeychainEndpointIsNeverReused() async throws {
        let fixture = SettingsFixture()
        try fixture.settings.saveCloudConfiguration(
            baseURL: "https://first.example.invalid/v1",
            model: "fixture-model",
            apiKey: "fixture-secret"
        )
        fixture.defaults.set(
            "https://second.example.invalid/v1",
            forKey: "roomTranslation.cloudBaseURL"
        )

        let restored = RoomTranslationSettings(
            defaults: fixture.defaults,
            secretStorage: fixture.secrets
        )
        await #expect(throws: RoomTranslationError.apiKeyRequired) {
            _ = try await restored.cloudConfigurationAsync()
        }
        #expect(!restored.hasAPIKey)
        #expect(throws: RoomTranslationError.apiKeyRequired) {
            _ = try restored.cloudConfiguration()
        }
    }

    @Test @MainActor
    func coldCloudConfigurationSharesOneBackgroundReadUntilExplicitMutation() async throws {
        let fixture = SettingsFixture()
        let endpoint = "https://translation.example.invalid/v1"
        fixture.settings.engine = .llm
        fixture.settings.isEnabled = true
        fixture.settings.isDanmakuEnabled = true
        try fixture.settings.saveCloudConfiguration(baseURL: endpoint, model: "first", apiKey: "fixture-secret")
        let restored = RoomTranslationSettings(defaults: fixture.defaults, secretStorage: fixture.secrets)
        #expect(fixture.secrets.readCount == 0)
        #expect(!restored.hasAPIKey)
        #expect(restored.availabilityError == nil)

        async let first = restored.cloudConfigurationAsync()
        async let second = restored.cloudConfigurationAsync()
        let credentials = try await (first, second)
        #expect(credentials.0.apiKey == "fixture-secret")
        #expect(credentials.1.model == "first")
        #expect(restored.hasAPIKey)

        let provider = RecordingTranslationProvider(result: "translated")
        let detector = BackgroundLanguageDetector()
        let titles = RoomTitleTranslationService(
            settings: restored, languageDetector: detector, appleProvider: provider, llmProvider: provider
        )
        let messages = DanmakuTranslationPipeline(
            settings: restored, languageDetector: detector, appleProvider: provider, llmProvider: provider,
            broker: DanmakuTranslationBroker(cloudMinimumRequestInterval: .zero)
        )
        for index in 0..<4 {
            await titles.translate("title \(index)")
            let result = await withCheckedContinuation { continuation in
                messages.enqueue(.init(text: "message \(index)", nickname: "viewer", color: 0xFFFFFF)) {
                    continuation.resume(returning: $0)
                }
            }
            #expect(result.text == "translated")
            #expect(try restored.cloudConfiguration().model == "first")
        }
        #expect(await provider.callCount == 8)
        #expect(fixture.secrets.readCount == 1)
        #expect(!fixture.secrets.readOnMainThread)

        try restored.saveCloudConfiguration(baseURL: endpoint, model: "second", apiKey: "")
        #expect(try await restored.cloudConfigurationAsync().model == "second")
        try restored.saveCloudConfiguration(baseURL: endpoint, model: "third", apiKey: "fixture-replacement")
        #expect(try restored.cloudConfiguration().apiKey == "fixture-replacement")
        #expect(fixture.secrets.readCount == 1)
        await restored.reloadAPIKey()
        #expect(try await restored.cloudConfigurationAsync().apiKey == "fixture-replacement")
        #expect(fixture.secrets.readCount == 2)
        try restored.deleteAPIKey()
        #expect(!restored.hasAPIKey)
        await #expect(throws: RoomTranslationError.apiKeyRequired) { _ = try await restored.cloudConfigurationAsync() }
        #expect(fixture.secrets.readCount == 2)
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

    @Test(arguments: [false, true], [false, true]) @MainActor
    func anOutstandingReadCannotRestoreADeletedOrReplacedKey(delete: Bool, asynchronously: Bool) async throws {
        let fixture = SettingsFixture()
        let (started, didStart) = AsyncStream.makeStream(of: Void.self)
        let (release, resume) = AsyncStream.makeStream(of: Void.self)
        let storage = MemoryTranslationSecretStorage(didRead: {
            didStart.yield(())
            for await _ in release { break }
        })
        let settings = RoomTranslationSettings(defaults: fixture.defaults, secretStorage: storage)
        let endpoint = "https://translation.example.invalid/v1"
        try settings.saveCloudConfiguration(baseURL: endpoint, model: "model", apiKey: "fixture-previous")
        let reload = Task { await settings.reloadAPIKey() }
        for await _ in started { break }
        if asynchronously && delete {
            try await settings.deleteAPIKeyAsync()
        } else if asynchronously {
            try await settings.saveCloudConfigurationAsync(baseURL: endpoint, model: "model", apiKey: "fixture-current")
        } else if delete {
            try settings.deleteAPIKey()
        } else {
            try settings.saveCloudConfiguration(baseURL: endpoint, model: "model", apiKey: "fixture-current")
        }
        resume.finish()
        await reload.value
        #expect(settings.hasAPIKey == !delete)
        if delete {
            #expect(throws: RoomTranslationError.apiKeyRequired) { _ = try settings.cloudConfiguration() }
        } else {
            #expect(try settings.cloudConfiguration().apiKey == "fixture-current")
        }
    }

    @Test @MainActor
    func settingsRejectUnsafeURLsAndNormalizeTargetLanguage() {
        let fixture = SettingsFixture()
        let settings = fixture.settings
        for rawURL in [
            "http://api.example.invalid/v1",
            "https://user:password@api.example.invalid/v1",
            "https://api.example.invalid/v1?token=secret",
            "https://api.example.invalid/v1#fragment"
        ] {
            #expect(throws: RoomTranslationError.invalidBaseURL) {
                try settings.saveCloudConfiguration(
                    baseURL: rawURL,
                    model: "fixture-model",
                    apiKey: "fixture-secret"
                )
            }
        }

        let revision = settings.revision
        settings.targetLanguage = "en-US"
        #expect(settings.targetLanguage == "en-US")
        #expect(settings.revision == revision + 1)
    }

    @Test @MainActor
    func sameLanguageAndUncertainTitlesNeverCallProvider() async {
        let fixture = SettingsFixture()
        fixture.settings.isEnabled = true
        fixture.settings.targetLanguage = "en-US"
        let provider = RecordingTranslationProvider(result: "不应调用")
        let sameLanguage = RoomTitleTranslationService(
            settings: fixture.settings,
            languageDetector: FixedLanguageDetector(language: "en-GB"),
            appleProvider: provider,
            llmProvider: provider
        )
        await sameLanguage.translate("A neutral live room title")

        let uncertain = RoomTitleTranslationService(
            settings: fixture.settings,
            languageDetector: FixedLanguageDetector(language: nil),
            appleProvider: provider,
            llmProvider: provider
        )
        await uncertain.translate("2026 !!!")
        #expect(await provider.callCount == 0)
    }

    @Test @MainActor
    func automaticTitlesDetectAdditionalLanguagesFromActualTextForAppleAndLLM() async throws {
        for engine in [RoomTranslationEngine.apple, .llm] {
            let fixture = SettingsFixture()
            fixture.settings.isEnabled = true
            fixture.settings.engine = engine
            if engine == .llm {
                try fixture.settings.saveCloudConfiguration(
                    baseURL: "https://api.example.invalid/v1",
                    model: "fixture-model",
                    apiKey: "fixture-secret"
                )
            }
            let provider = RecordingTranslationProvider(result: "translated")
            let service = RoomTitleTranslationService(
                settings: fixture.settings,
                languageDetector: NaturalRoomTitleLanguageDetector(),
                appleProvider: provider,
                llmProvider: provider
            )

            await service.translate("Bonjour tout le monde, bienvenue dans cette émission en direct")
            await service.translate("Guten Abend zusammen, willkommen zu dieser Liveübertragung")
            let requests = await provider.requests
            #expect(requests.map(\.sourceLanguage) == ["fr", "de"])
            #expect(requests.count == 2)
        }
    }

    @Test @MainActor
    func actualUncertainAndTargetLanguageTitlesNeverRequestTranslation() async {
        let fixture = SettingsFixture()
        fixture.settings.isEnabled = true
        fixture.settings.targetLanguage = "en-US"
        let provider = RecordingTranslationProvider(result: "unused")
        let service = RoomTitleTranslationService(
            settings: fixture.settings,
            languageDetector: NaturalRoomTitleLanguageDetector(),
            appleProvider: provider,
            llmProvider: provider
        )
        for original in ["OK", "12345 !!!", "Welcome everyone to this live broadcast today"] {
            await service.translate(original)
            #expect(service.displayTitle(for: original) == original)
        }
        #expect(await provider.callCount == 0)
        #expect(service.lastErrorMessage == nil)
    }

    @Test @MainActor
    func commonSourceLanguageVariantsRemainEligible() async {
        for language in ["en-US", "ja_JP", "ko-KR"] {
            #expect(RoomTranslationLanguageCatalog.supportsAutomaticTranslation(from: language))
        }
        for language in ["fr", "de-DE", "zh-Hant"] {
            #expect(!RoomTranslationLanguageCatalog.supportsAutomaticTranslation(from: language))
        }

        let fixture = SettingsFixture()
        fixture.settings.isEnabled = true
        let provider = RecordingTranslationProvider(result: "译文")
        let service = RoomTitleTranslationService(
            settings: fixture.settings,
            languageDetector: FixedLanguageDetector(language: "en-US"),
            appleProvider: provider,
            llmProvider: provider
        )
        await service.translate("A neutral room title")
        #expect(await provider.callCount == 1)
    }

    @Test @MainActor
    func nativeLanguagePairsAreFixedAndExcludeTargetLanguageVariants() {
        let fixture = SettingsFixture()
        let provider = NativeLanguageProvider()
        let service = RoomTitleTranslationService(
            settings: fixture.settings,
            languageDetector: FixedLanguageDetector(language: "en"),
            appleProvider: provider,
            llmProvider: provider
        )
        #expect(service.nativeLanguagePairs.map(\.sourceLanguage) == ["en", "ja", "ko"])
        #expect(service.nativeLanguagePairs.allSatisfy { $0.targetLanguage == "zh-Hans" })

        fixture.settings.targetLanguage = "en-US"
        #expect(service.nativeLanguagePairs.map(\.sourceLanguage) == ["ja", "ko"])
        #expect(service.nativeLanguagePairs.allSatisfy { $0.targetLanguage == "en-US" })
    }

    @Test @MainActor
    func nativeLanguageStatusesRefreshFromProviderAndUnavailableProvider() async {
        let fixture = SettingsFixture()
        let pairs = RoomTranslationLanguageCatalog.nativePairs(targetLanguage: "zh-Hans")
        let provider = NativeLanguageProvider(statuses: [
            pairs[0]: .installed,
            pairs[1]: .notDownloaded,
            pairs[2]: .unsupported
        ])
        let service = RoomTitleTranslationService(
            settings: fixture.settings,
            languageDetector: FixedLanguageDetector(language: "en"),
            appleProvider: provider,
            llmProvider: provider
        )
        #expect(service.nativeLanguageStatus(for: pairs[0]) == .checking)
        await service.refreshNativeLanguageStatuses()
        #expect(service.nativeLanguageStatus(for: pairs[0]) == .installed)
        #expect(service.nativeLanguageStatus(for: pairs[1]) == .notDownloaded)
        #expect(service.nativeLanguageStatus(for: pairs[2]) == .unsupported)

        let unavailable = RecordingTranslationProvider(result: "unused")
        let unavailableService = RoomTitleTranslationService(
            settings: fixture.settings,
            languageDetector: FixedLanguageDetector(language: "en"),
            appleProvider: unavailable,
            llmProvider: unavailable
        )
        await unavailableService.refreshNativeLanguageStatuses()
        #expect(pairs.allSatisfy {
            unavailableService.nativeLanguageStatus(for: $0) == .unsupported
        })
    }

    @Test @MainActor
    func nativeLanguageRefreshCancellationDoesNotPublishPartialStatuses() async {
        let fixture = SettingsFixture()
        let provider = SuspendingNativeLanguageProvider()
        let service = RoomTitleTranslationService(
            settings: fixture.settings,
            languageDetector: FixedLanguageDetector(language: "en"),
            appleProvider: provider,
            llmProvider: provider
        )
        let pairs = service.nativeLanguagePairs
        let task = Task { @MainActor in await service.refreshNativeLanguageStatuses() }
        await provider.waitUntilCalled()
        task.cancel()
        provider.resume()
        await task.value

        #expect(pairs.allSatisfy { service.nativeLanguageStatus(for: $0) == .checking })
    }

    @Test @MainActor
    func nativeLanguageRefreshSurvivesUnrelatedTranslationToggle() async {
        let fixture = SettingsFixture()
        let provider = SuspendingNativeLanguageProvider()
        let service = RoomTitleTranslationService(
            settings: fixture.settings,
            languageDetector: FixedLanguageDetector(language: "en"),
            appleProvider: provider,
            llmProvider: provider
        )
        let pairs = service.nativeLanguagePairs
        let task = Task { @MainActor in await service.refreshNativeLanguageStatuses() }
        await provider.waitUntilCalled()

        fixture.settings.isEnabled.toggle()
        provider.resume()
        await provider.resumeEachSubsequentCall(until: pairs.count)
        await task.value

        #expect(pairs.allSatisfy { service.nativeLanguageStatus(for: $0) == .installed })
    }

    @Test @MainActor
    func preparingNativeLanguageUpdatesInstalledOrActualFailureStatus() async throws {
        let fixture = SettingsFixture()
        fixture.settings.engine = .apple
        let pair = RoomTranslationLanguageCatalog.nativePairs(targetLanguage: "zh-Hans")[0]
        let provider = NativeLanguageProvider(
            statuses: [pair: .notDownloaded],
            prepareError: .serviceUnavailable
        )
        let service = RoomTitleTranslationService(
            settings: fixture.settings,
            languageDetector: FixedLanguageDetector(language: "en"),
            appleProvider: provider,
            llmProvider: provider
        )

        await #expect(throws: RoomTranslationError.serviceUnavailable) {
            try await service.prepareNativeLanguages(pair)
        }
        #expect(service.nativeLanguageStatus(for: pair) == .notDownloaded)
        #expect(service.lastErrorMessage == RoomTranslationError.serviceUnavailable.recoveryMessage(for: .apple))

        provider.prepareError = nil
        try await service.prepareNativeLanguages(pair)
        #expect(service.nativeLanguageStatus(for: pair) == .installed)
        #expect(service.lastErrorMessage == nil)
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

    @Test
    func coordinatorKeepsSharedFlightUntilLastConsumerCancels() async throws {
        let coordinator = TranslationWorkCoordinator(maximumConcurrent: 1)
        let probe = CancellationProbe()
        let key = translationKey(revision: 1)
        let first = try requireLease(try await coordinator.acquire(key: key) {
            try await probe.run()
        })
        let second = try requireLease(try await coordinator.acquire(key: key) {
            Issue.record("Duplicate operation must not start")
            return "duplicate"
        })
        await probe.waitUntilStarted()

        await coordinator.release(key: key, flightID: first.flightID, consumerID: first.consumerID)
        await Task.yield()
        #expect(!(await probe.wasCancelled))
        await coordinator.release(key: key, flightID: second.flightID, consumerID: second.consumerID)
        await probe.waitUntilCancelled()
        #expect(await probe.wasCancelled)
    }

    @Test
    func coordinatorRejectsLateCompletionFromRetiredFlight() async throws {
        let coordinator = TranslationWorkCoordinator(maximumConcurrent: 2)
        let oldProbe = ManualValueProbe()
        let key = translationKey(revision: 2)
        let old = try requireLease(try await coordinator.acquire(key: key) {
            await oldProbe.value()
        })
        await oldProbe.waitUntilStarted()
        await coordinator.release(key: key, flightID: old.flightID, consumerID: old.consumerID)

        let replacement = try requireLease(try await coordinator.acquire(key: key) { "new" })
        let replacementValue = try await replacement.task.value
        await coordinator.complete(key: key, flightID: replacement.flightID, value: replacementValue)
        await oldProbe.resume(returning: "old")
        let oldValue = try await old.task.value
        await coordinator.complete(key: key, flightID: old.flightID, value: oldValue)

        let cached = try await coordinator.acquire(key: key) { "unexpected" }
        switch cached {
        case let .cached(value): #expect(value == "new")
        case .lease: Issue.record("Replacement value should remain cached")
        }
    }

    @Test
    func chatCompletionParsingRejectsEmptyAndMalformedResponses() throws {
        let valid = Data(#"{"choices":[{"message":{"content":"  translated title  "}}]}"#.utf8)
        #expect(try OpenAICompatibleTranslationProvider.parseResponse(valid) == "translated title")
        for invalid in [
            Data(#"{"choices":[]}"#.utf8),
            Data(#"{"choices":[{"message":{"content":"   "}}]}"#.utf8),
            Data("not-json".utf8)
        ] {
            #expect(throws: RoomTranslationError.invalidResponse) {
                try OpenAICompatibleTranslationProvider.parseResponse(invalid)
            }
        }
    }

    @Test
    func compatibleRequestPreservesBasePathAndMapsCredentialSafeErrors() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TranslationURLProtocol.self]
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        let provider = OpenAICompatibleTranslationProvider(
            session: URLSession(configuration: configuration)
        )
        let request = RoomTranslationRequest(
            text: "A neutral room title",
            sourceLanguage: "en",
            targetLanguage: "zh-Hans",
            baseURL: try #require(URL(string: "https://api.example.invalid/custom/base")),
            model: "fixture-model",
            apiKey: "fixture-secret"
        )

        TranslationURLProtocol.reset(statusCode: 200, body: #"{"choices":[{"message":{"content":"译文"}}]}"#)
        #expect(try await provider.translate(request) == "译文")
        let captured = TranslationURLProtocol.captured
        #expect(captured?.path == "/custom/base/chat/completions")
        #expect(captured?.authorization == "Bearer fixture-secret")
        #expect(captured?.cookie == nil)
        let body = try #require(captured?.body)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model"] as? String == "fixture-model")
        #expect(json["stream"] as? Bool == false)
        let messages = try #require(json["messages"] as? [[String: String]])
        #expect(messages.map { $0["role"] } == ["system", "user"])
        #expect(messages.first?["content"]?.contains("room title") == true)
        #expect(messages.last?["content"] == "A neutral room title")

        let danmakuRequest = RoomTranslationRequest(
            text: "A neutral chat message",
            sourceLanguage: "en",
            targetLanguage: "zh-Hans",
            baseURL: request.baseURL,
            model: request.model,
            apiKey: request.apiKey,
            contentKind: .danmaku
        )
        TranslationURLProtocol.reset(statusCode: 200, body: #"{"choices":[{"message":{"content":"弹幕译文"}}]}"#)
        #expect(try await provider.translate(danmakuRequest) == "弹幕译文")
        let danmakuBody = try #require(TranslationURLProtocol.captured?.body)
        let danmakuJSON = try #require(JSONSerialization.jsonObject(with: danmakuBody) as? [String: Any])
        let danmakuMessages = try #require(danmakuJSON["messages"] as? [[String: String]])
        #expect(danmakuMessages.first?["content"]?.contains("live-chat message") == true)
        #expect(danmakuMessages.first?["content"]?.contains("room title") == false)
        #expect(danmakuMessages.last?["content"] == "A neutral chat message")

        for (status, expected) in [(401, RoomTranslationError.authentication), (429, .rateLimited)] {
            TranslationURLProtocol.reset(
                statusCode: status,
                body: #"{"error":"remote fixture-secret detail"}"#
            )
            do {
                _ = try await provider.translate(request)
                Issue.record("HTTP \(status) must fail")
            } catch let error as RoomTranslationError {
                #expect(error == expected)
                #expect(!error.localizedDescription.contains("fixture-secret"))
                #expect(!error.localizedDescription.contains("remote"))
                #expect(!error.localizedDescription.contains("api.example.invalid"))
            }
        }
    }

    @Test
    func hostOwnershipIgnoresRetiredGeneration() {
        var ownership = RoomTranslationHostOwnership()
        let owner = UUID()
        let first = UUID()
        let replacement = UUID()
        ownership.install(owner: owner, generation: first)
        ownership.install(owner: owner, generation: replacement)
        #expect(!ownership.isCurrent(owner: owner, generation: first))
        #expect(ownership.isCurrent(owner: owner, generation: replacement))
        ownership.remove(owner: owner)
        #expect(!ownership.isCurrent(owner: owner, generation: replacement))
    }

    @Test
    func nativeExecutionCanMoveToAnotherHostWithoutAcceptingRetiredResult() throws {
        var state = RoomTranslationNativeExecutionState()
        let departingOwner = UUID()
        let survivingOwner = UUID()
        let sharedRequest = UUID()
        let unrelatedRequest = UUID()
        let retiredExecution = state.assign(requestID: sharedRequest, owner: departingOwner)
        let unrelatedExecution = state.assign(requestID: unrelatedRequest, owner: survivingOwner)

        let retiredRequests = state.retire(owner: departingOwner)
        #expect(retiredRequests == [sharedRequest])
        #expect(!state.isCurrent(requestID: sharedRequest, executionID: retiredExecution))
        #expect(state.isCurrent(requestID: unrelatedRequest, executionID: unrelatedExecution))

        let replacementExecution = state.assign(requestID: sharedRequest, owner: survivingOwner)
        #expect(!state.isCurrent(requestID: sharedRequest, executionID: retiredExecution))
        #expect(state.isCurrent(requestID: sharedRequest, executionID: replacementExecution))
    }
}

@MainActor
private final class SettingsFixture {
    let defaults: UserDefaults
    let secrets = MemoryTranslationSecretStorage()
    let settings: RoomTranslationSettings

    init() {
        let suite = "RoomTitleTranslationTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        settings = RoomTranslationSettings(defaults: defaults, secretStorage: secrets)
    }
}

private final class MemoryTranslationSecretStorage: RoomTranslationSecretStorage, Sendable {
    private struct State {
        var data: Data?
        var readError = false
        var readCount = 0
        var readOnMainThread = false
        var mutationError = false
        var mutatedOnMainThread = false
        var writeCount = 0
        var deleteCount = 0
    }
    private let state = Mutex(State())
    private let didRead: @Sendable () async -> Void
    private let didWrite: @Sendable () async -> Void
    init(didRead: @escaping @Sendable () async -> Void = {}, didWrite: @escaping @Sendable () async -> Void = {}) {
        self.didRead = didRead
        self.didWrite = didWrite
    }
    var readError: Bool {
        get { state.withLock { $0.readError } }
        set { state.withLock { $0.readError = newValue } }
    }
    var readCount: Int { state.withLock { $0.readCount } }
    var readOnMainThread: Bool { state.withLock { $0.readOnMainThread } }
    @concurrent func readForWarmup() async throws -> Data? {
        let data = try read()
        await didRead()
        return data
    }
    func read() throws -> Data? {
        try state.withLock {
            $0.readCount += 1
            $0.readOnMainThread = $0.readOnMainThread || Thread.isMainThread
            if $0.readError { throw RoomTranslationError.secureStorage }
            return $0.data
        }
    }
    var mutationError: Bool {
        get { state.withLock { $0.mutationError } }
        set { state.withLock { $0.mutationError = newValue } }
    }
    var mutatedOnMainThread: Bool { state.withLock { $0.mutatedOnMainThread } }
    var writeCount: Int { state.withLock { $0.writeCount } }
    var deleteCount: Int { state.withLock { $0.deleteCount } }

    @concurrent func writeAsync(_ data: Data) async throws {
        try write(data)
        await didWrite()
    }
    @concurrent func deleteAsync() async throws { try delete() }
    func write(_ data: Data) throws { try store(data) }
    func delete() throws { try store(nil) }

    private func store(_ data: Data?) throws {
        try state.withLock {
            $0.mutatedOnMainThread = $0.mutatedOnMainThread || Thread.isMainThread
            if $0.mutationError { throw RoomTranslationError.secureStorage }
            if data == nil { $0.deleteCount += 1 } else { $0.writeCount += 1 }
            $0.data = data
        }
    }
}

private struct BackgroundLanguageDetector: RoomTitleLanguageDetecting {
    func sourceLanguage(for text: String) -> String? {
        #expect(!Thread.isMainThread)
        return "en"
    }
}

private struct FixedLanguageDetector: RoomTitleLanguageDetecting {
    let language: String?
    func sourceLanguage(for text: String) -> String? { language }
}

private actor RecordingTranslationProvider: RoomTranslationProvider {
    let result: String
    private(set) var requests: [RoomTranslationRequest] = []
    var callCount: Int { requests.count }

    init(result: String) { self.result = result }
    func translate(_ request: RoomTranslationRequest) async throws -> String {
        requests.append(request)
        return result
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

@MainActor
private final class NativeLanguageProvider:
    RoomTranslationProvider,
    RoomTranslationLanguagePreparing
{
    var statuses: [NativeTranslationLanguagePair: NativeTranslationLanguageStatus]
    var prepareError: RoomTranslationError?

    init(
        statuses: [NativeTranslationLanguagePair: NativeTranslationLanguageStatus] = [:],
        prepareError: RoomTranslationError? = nil
    ) {
        self.statuses = statuses
        self.prepareError = prepareError
    }

    func translate(_ request: RoomTranslationRequest) async throws -> String {
        "translated"
    }

    func prepareLanguages(sourceLanguage: String, targetLanguage: String) async throws {
        if let prepareError { throw prepareError }
    }

    func nativeLanguageStatus(
        for pair: NativeTranslationLanguagePair
    ) async -> NativeTranslationLanguageStatus {
        statuses[pair] ?? .unsupported
    }
}

@MainActor
private final class SuspendingNativeLanguageProvider:
    RoomTranslationProvider,
    RoomTranslationLanguagePreparing
{
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var callCount = 0

    func translate(_ request: RoomTranslationRequest) async throws -> String {
        "translated"
    }

    func prepareLanguages(sourceLanguage: String, targetLanguage: String) async throws {}

    func nativeLanguageStatus(
        for pair: NativeTranslationLanguagePair
    ) async -> NativeTranslationLanguageStatus {
        callCount += 1
        await withCheckedContinuation { continuation = $0 }
        return .installed
    }

    func waitUntilCalled() async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while callCount == 0, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(callCount == 1)
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }

    func resumeEachSubsequentCall(until expected: Int) async {
        while callCount < expected {
            await waitForCallCount(callCount + 1)
            resume()
        }
    }

    private func waitForCallCount(_ expected: Int) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while callCount < expected, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(callCount >= expected)
    }
}

private actor CancellationProbe {
    private(set) var started = false
    private(set) var wasCancelled = false

    func run() async throws -> String {
        started = true
        do {
            try await Task.sleep(for: .seconds(60))
            return "unexpected"
        } catch {
            wasCancelled = true
            throw error
        }
    }

    func waitUntilStarted() async { while !started { await Task.yield() } }
    func waitUntilCancelled() async { while !wasCancelled { await Task.yield() } }
}

private actor ManualValueProbe {
    private var continuation: CheckedContinuation<String, Never>?
    private(set) var started = false

    func value() async -> String {
        started = true
        return await withCheckedContinuation { continuation = $0 }
    }

    func waitUntilStarted() async { while !started { await Task.yield() } }
    func resume(returning value: String) { continuation?.resume(returning: value); continuation = nil }
}

private final class TranslationURLProtocol: URLProtocol {
    struct Captured: Sendable {
        let path: String
        let authorization: String?
        let cookie: String?
        let body: Data?
    }

    private struct State: Sendable {
        var statusCode = 200
        var body = Data()
        var captured: Captured?
    }

    // URLSession invokes URLProtocol on arbitrary threads. Every fixture-state
    // access goes through this mutex, and the containing suite runs serialized.
    private static let state = Mutex(State())

    static var captured: Captured? {
        state.withLock { $0.captured }
    }

    static func reset(statusCode: Int, body: String) {
        state.withLock {
            $0.statusCode = statusCode
            $0.body = Data(body.utf8)
            $0.captured = nil
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "api.example.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let snapshot = Self.state.withLock { state -> (Int, Data) in
            state.captured = Captured(
                path: url.path,
                authorization: request.value(forHTTPHeaderField: "Authorization"),
                cookie: request.value(forHTTPHeaderField: "Cookie"),
                body: requestBody(request)
            )
            return (state.statusCode, state.body)
        }
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: snapshot.0,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: snapshot.1)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private func requestBody(_ request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return nil
        }

        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count >= 0 else {
                return nil
            }
            guard count > 0 else {
                break
            }
            result.append(contentsOf: buffer.prefix(count))
        }
        return result
    }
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

private func translationKey(revision: Int) -> RoomTranslationCacheKey {
    RoomTranslationCacheKey(
        original: "A neutral room title",
        sourceLanguage: "en",
        targetLanguage: "zh-Hans",
        engine: .apple,
        endpoint: "",
        model: "",
        configurationRevision: revision
    )
}

private func requireLease(_ acquisition: TranslationWorkCoordinator.Acquisition) throws -> TranslationWorkCoordinator.Lease {
    switch acquisition {
    case let .lease(lease): lease
    case .cached:
        throw RoomTranslationError.invalidResponse
    }
}
