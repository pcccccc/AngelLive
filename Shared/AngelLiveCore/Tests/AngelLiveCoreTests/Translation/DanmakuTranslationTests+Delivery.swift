import Foundation
import Testing
@testable import AngelLiveCore

extension DanmakuTranslationTests {
    @Test @MainActor
    func nativeBurstTranslatesFortyUniqueMessagesWhileCloudBudgetIsOccupied() async throws {
        let timeoutGate = DanmakuSuspendedTimeoutGate()
        let broker = DanmakuTranslationBroker(
            cloudMaximumConcurrent: 1,
            cloudMinimumRequestInterval: .zero,
            timeoutSleep: { duration in
                try await timeoutGate.sleep(for: duration)
            }
        )

        let cloudFixture = DanmakuSettingsFixture()
        cloudFixture.settings.isDanmakuEnabled = true
        try cloudFixture.settings.saveCloudConfiguration(
            baseURL: "https://api.example.invalid/v1",
            model: "fixture-model",
            apiKey: "fixture-secret"
        )
        cloudFixture.settings.engine = .llm
        let cloudProvider = DanmakuControlledProvider(
            behaviors: [
                "Cloud first": .cancellableHold,
                "Cloud second": .value("云端第二条译文")
            ]
        )
        let cloudPipeline = makePipeline(
            fixture: cloudFixture,
            provider: cloudProvider,
            broker: broker
        )
        let cloudLog = DanmakuDeliveryLog()
        cloudPipeline.enqueue(message("Cloud first")) { cloudLog.messages.append($0) }
        cloudPipeline.enqueue(message("Cloud second")) { cloudLog.messages.append($0) }
        await cloudProvider.waitForCallCount(1)

        let nativeFixture = DanmakuSettingsFixture()
        nativeFixture.settings.isDanmakuEnabled = true
        nativeFixture.settings.engine = .apple
        let nativeProvider = DanmakuPrefixProvider()
        let nativePipeline = makePipeline(
            fixture: nativeFixture,
            provider: nativeProvider,
            detector: DanmakuFixedLanguageDetector(language: "ko"),
            broker: broker
        )
        let nativeLog = DanmakuDeliveryLog()
        defer {
            cloudPipeline.reset()
            nativePipeline.reset()
        }
        for index in 0..<40 {
            nativePipeline.enqueue(message("Native message \(index)")) {
                nativeLog.messages.append($0)
            }
        }
        await waitForDeliveryCount(40, in: nativeLog)
        #expect(nativeLog.messages.map(\.text) == (0..<40).map { "译:Native message \($0)" })
        #expect(await nativeProvider.callCount == 40)
        #expect(await cloudProvider.callCount == 1)

        await cloudProvider.resume("Cloud first", returning: "云端第一条译文")
        await waitForDeliveryCount(2, in: cloudLog)
        #expect(cloudLog.messages.map(\.text) == ["云端第一条译文", "Cloud second"])
        #expect(await cloudProvider.callCount == 1)
        cloudPipeline.reset()
        nativePipeline.reset()
        await cloudProvider.finish()
        await timeoutGate.finish()
    }

    @Test @MainActor
    func timeoutPreservesArrivalOrderAndRetiredRateLimitFailureDoesNotSuppressNewWork() async throws {
        let fixture = DanmakuSettingsFixture()
        fixture.settings.isDanmakuEnabled = true
        let provider = DanmakuControlledProvider(
            behaviors: [
                "First message": .hold,
                "Second message": .value("第二条译文"),
                "Third message": .value("第三条译文")
            ]
        )
        let timers = AsyncStream.makeStream(of: AsyncStream<Void>.Continuation.self)
        let broker = DanmakuTranslationBroker(
            nativeMaximumConcurrent: 2,
            cloudMinimumRequestInterval: .zero,
            timeoutSleep: { duration in
                #expect(duration > .zero && duration <= .milliseconds(40))
                let timer = AsyncStream.makeStream(of: Void.self)
                timers.continuation.yield(timer.continuation)
                for await _ in timer.stream {}
                try Task.checkCancellation()
            }
        )
        let pipeline = makePipeline(
            fixture: fixture,
            provider: provider,
            broker: broker,
            messageTimeout: .milliseconds(40)
        )
        let log = DanmakuDeliveryLog()
        var failures: [RoomTranslationError] = []
        let first = message("First message")
        let second = message("Second message")
        pipeline.enqueue(first, onNativeTranslationFailure: { failures.append($0) }) { log.messages.append($0) }
        var timerIterator = timers.stream.makeAsyncIterator()
        let firstTimer = try #require(await timerIterator.next())
        pipeline.enqueue(second) { log.messages.append($0) }

        await provider.waitForCallCount(2)
        await pipeline.waitForLatestTranslationForTesting()
        #expect(log.messages.isEmpty)
        firstTimer.finish()
        await waitForDeliveryCount(2, in: log)
        #expect(log.messages == [first, message("第二条译文")])
        #expect(failures.isEmpty)

        await provider.resume("First message", throwing: RoomTranslationError.rateLimited)
        await broker.waitForCurrentProvidersForTesting()
        let third = await deliveredMessage(from: pipeline, message: message("Third message"))
        #expect(third.text == "第三条译文")
        #expect(await provider.callCount == 3)
        #expect(failures.isEmpty)
    }

    @Test @MainActor
    func pendingLimitReleasesOldestOriginalAndResetDropsRemainingResults() async {
        let fixture = DanmakuSettingsFixture()
        fixture.settings.isDanmakuEnabled = true
        let provider = DanmakuControlledProvider(
            behaviors: [
                "One message": .hold,
                "Two message": .hold,
                "Three message": .hold
            ]
        )
        let broker = DanmakuTranslationBroker(
            nativeMaximumConcurrent: 2,
            cloudMinimumRequestInterval: .zero,
            timeoutSleep: DanmakuSuspendedTimeoutGate().sleep
        )
        let pipeline = makePipeline(
            fixture: fixture,
            provider: provider,
            broker: broker,
            maximumPending: 2,
            messageTimeout: .seconds(1)
        )
        let log = DanmakuDeliveryLog()
        let first = message("One message")
        pipeline.enqueue(first) { log.messages.append($0) }
        pipeline.enqueue(message("Two message")) { log.messages.append($0) }
        await provider.waitForCallCount(2)
        pipeline.enqueue(message("Three message")) { log.messages.append($0) }

        #expect(log.messages == [first])
        pipeline.reset()
        await provider.resumeAll(returning: "late")
        await broker.waitForCurrentProvidersForTesting()
        #expect(log.messages == [first])
    }

    @Test @MainActor
    func resetAndConfigurationRevisionRejectLateResultsWithoutLosingPendingMessages() async {
        let fixture = DanmakuSettingsFixture()
        fixture.settings.isDanmakuEnabled = true
        let provider = DanmakuControlledProvider(
            behaviors: ["Delayed message": .hold, "Reset message": .hold]
        )
        let broker = DanmakuTranslationBroker(
            nativeMaximumConcurrent: 2,
            cloudMinimumRequestInterval: .zero,
            timeoutSleep: DanmakuSuspendedTimeoutGate().sleep
        )
        let pipeline = makePipeline(
            fixture: fixture,
            provider: provider,
            broker: broker,
            messageTimeout: .seconds(1)
        )
        let log = DanmakuDeliveryLog()
        var failures: [RoomTranslationError] = []

        let delayed = message("Delayed message")
        pipeline.enqueue(delayed, onNativeTranslationFailure: { failures.append($0) }) { log.messages.append($0) }
        await provider.waitForCallCount(1)
        fixture.settings.targetLanguage = "ja"
        await provider.resume("Delayed message", returning: "古い翻訳")
        await waitForDeliveryCount(1, in: log)
        #expect(log.messages == [delayed])

        pipeline.enqueue(message("Reset message"), onNativeTranslationFailure: { failures.append($0) }) {
            log.messages.append($0)
        }
        await provider.waitForCallCount(2)
        pipeline.reset()
        await provider.resume("Reset message", throwing: RoomTranslationError.languageResourcesRequired)
        await broker.waitForCurrentProvidersForTesting()
        #expect(log.messages == [delayed])
        #expect(failures.isEmpty)
    }

    @Test @MainActor
    func disablingFlushesPendingOriginalBeforeSynchronouslyDeliveringNewOriginal() async {
        let fixture = DanmakuSettingsFixture()
        fixture.settings.isDanmakuEnabled = true
        let provider = DanmakuControlledProvider(behaviors: ["Pending message": .hold])
        let broker = DanmakuTranslationBroker(
            cloudMinimumRequestInterval: .zero,
            timeoutSleep: DanmakuSuspendedTimeoutGate().sleep
        )
        let pipeline = makePipeline(
            fixture: fixture,
            provider: provider,
            broker: broker
        )
        let log = DanmakuDeliveryLog()
        let pending = message("Pending message")
        let disabled = message("Disabled message")
        pipeline.enqueue(pending) { log.messages.append($0) }
        await provider.waitForCallCount(1)

        fixture.settings.isDanmakuEnabled = false
        pipeline.enqueue(disabled) { log.messages.append($0) }
        #expect(log.messages == [pending, disabled])

        await provider.resume("Pending message", returning: "late")
        await broker.waitForCurrentProvidersForTesting()
        #expect(log.messages == [pending, disabled])
    }

    @Test @MainActor
    func sharedBrokerDeduplicatesCachesRateLimitsAndCapsProviderConcurrency() async throws {
        let fixture = DanmakuSettingsFixture()
        fixture.settings.isDanmakuEnabled = true
        try fixture.settings.saveCloudConfiguration(
            baseURL: "https://api.example.invalid/v1",
            model: "fixture-model",
            apiKey: "fixture-secret"
        )
        fixture.settings.engine = .llm
        let provider = DanmakuControlledProvider(behaviors: ["Shared message": .hold])
        let instant = ContinuousClock.now
        let broker = DanmakuTranslationBroker(
            cloudMaximumConcurrent: 2,
            cloudMinimumRequestInterval: .seconds(1),
            now: { instant },
            timeoutSleep: DanmakuSuspendedTimeoutGate().sleep
        )
        let pipeline = makePipeline(fixture: fixture, provider: provider, broker: broker)
        let log = DanmakuDeliveryLog()

        pipeline.enqueue(message("Shared message")) { log.messages.append($0) }
        pipeline.enqueue(message("Shared message")) { log.messages.append($0) }
        await provider.waitForCallCount(1)
        await provider.resume("Shared message", returning: "共享译文")
        await waitForDeliveryCount(2, in: log)
        #expect(log.messages.map(\.text) == ["共享译文", "共享译文"])
        #expect(await provider.callCount == 1)

        let cached = await deliveredMessage(from: pipeline, message: message("Shared message"))
        #expect(cached.text == "共享译文")
        #expect(await provider.callCount == 1)
        let rateLimited = await deliveredMessage(from: pipeline, message: message("Different message"))
        #expect(rateLimited.text == "Different message")
        #expect(await provider.callCount == 1)

        let concurrencyProvider = DanmakuControlledProvider(
            behaviors: ["Alpha message": .hold, "Bravo message": .hold, "Charlie message": .value("C译文")]
        )
        let concurrencyPipeline = makePipeline(
            fixture: fixture,
            provider: concurrencyProvider,
            broker: DanmakuTranslationBroker(
                cloudMaximumConcurrent: 2,
                cloudMinimumRequestInterval: .zero,
                timeoutSleep: DanmakuSuspendedTimeoutGate().sleep
            )
        )
        let concurrencyLog = DanmakuDeliveryLog()
        concurrencyPipeline.enqueue(message("Alpha message")) { concurrencyLog.messages.append($0) }
        concurrencyPipeline.enqueue(message("Bravo message")) { concurrencyLog.messages.append($0) }
        await concurrencyProvider.waitForCallCount(2)
        concurrencyPipeline.enqueue(message("Charlie message")) { concurrencyLog.messages.append($0) }
        await concurrencyPipeline.waitForLatestTranslationForTesting()
        #expect(await concurrencyProvider.callCount == 2)
        await concurrencyProvider.resume("Alpha message", returning: "A译文")
        await concurrencyProvider.resume("Bravo message", returning: "B译文")
        await waitForDeliveryCount(3, in: concurrencyLog)
        #expect(concurrencyLog.messages.map(\.text) == ["A译文", "B译文", "Charlie message"])
        #expect(await concurrencyProvider.callCount == 2)
    }

    @Test @MainActor
    func explicitTitleTestClearsMatchingDanmakuFailureSuppression() async throws {
        let fixture = DanmakuSettingsFixture()
        fixture.settings.isDanmakuEnabled = true
        let provider = DanmakuSequenceProvider(
            outcomes: [
                .failure(.rateLimited),
                .success("标题测试成功"),
                .success("弹幕重试成功")
            ]
        )
        let broker = DanmakuTranslationBroker(cloudMinimumRequestInterval: .zero)
        let firstKey = danmakuKey(text: "First message", revision: fixture.settings.revision)
        let firstRequest = danmakuRequest(text: "First message")
        await #expect(throws: RoomTranslationError.rateLimited) {
            try await broker.translate(
                key: firstKey,
                request: firstRequest,
                provider: provider,
                timeout: .seconds(1)
            )
        }
        await #expect(throws: RoomTranslationError.rateLimited) {
            try await broker.translate(
                key: danmakuKey(text: "Blocked message", revision: fixture.settings.revision),
                request: danmakuRequest(text: "Blocked message"),
                provider: provider,
                timeout: .seconds(1)
            )
        }
        #expect(await provider.callCount == 1)

        let titleService = RoomTitleTranslationService(
            settings: fixture.settings,
            languageDetector: DanmakuFixedLanguageDetector(language: "en"),
            appleProvider: provider,
            llmProvider: provider,
            danmakuBroker: broker
        )
        #expect(try await titleService.testTranslation() == "标题测试成功")
        #expect(
            try await broker.translate(
                key: danmakuKey(text: "Retry message", revision: fixture.settings.revision),
                request: danmakuRequest(text: "Retry message"),
                provider: provider,
                timeout: .seconds(1)
            ) == "弹幕重试成功"
        )
        #expect(await provider.callCount == 3)
    }
}

private actor DanmakuSequenceProvider: RoomTranslationProvider {
    enum Outcome: Sendable {
        case success(String)
        case failure(RoomTranslationError)
    }

    private var outcomes: [Outcome]
    private(set) var callCount = 0

    init(outcomes: [Outcome]) {
        self.outcomes = outcomes
    }

    func translate(_ request: RoomTranslationRequest) async throws -> String {
        callCount += 1
        guard !outcomes.isEmpty else { throw RoomTranslationError.invalidResponse }
        switch outcomes.removeFirst() {
        case .success(let value): return value
        case .failure(let error): throw error
        }
    }
}

private func danmakuKey(text: String, revision: Int) -> RoomTranslationCacheKey {
    RoomTranslationCacheKey(
        original: text,
        sourceLanguage: "en",
        targetLanguage: "zh-Hans",
        engine: .apple,
        endpoint: "",
        model: "",
        configurationRevision: revision,
        contentKind: .danmaku
    )
}

private func danmakuRequest(text: String) -> RoomTranslationRequest {
    RoomTranslationRequest(
        text: text,
        sourceLanguage: "en",
        targetLanguage: "zh-Hans",
        baseURL: nil,
        model: nil,
        apiKey: nil,
        contentKind: .danmaku
    )
}
