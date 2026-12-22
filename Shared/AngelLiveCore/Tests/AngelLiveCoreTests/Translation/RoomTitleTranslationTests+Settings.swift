import Foundation
import Testing
@testable import AngelLiveCore

extension RoomTitleTranslationTests {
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
}

private struct BackgroundLanguageDetector: RoomTitleLanguageDetecting {
    func sourceLanguage(for text: String) -> String? {
        #expect(!Thread.isMainThread)
        return "en"
    }
}
