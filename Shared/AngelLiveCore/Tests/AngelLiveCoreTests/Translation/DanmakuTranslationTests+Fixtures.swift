import Foundation
import Testing
@testable import AngelLiveCore

extension DanmakuTranslationTests {
    @MainActor
    final class DanmakuSettingsFixture {
        let defaults: UserDefaults
        let secrets = DanmakuMemorySecretStorage()
        let settings: RoomTranslationSettings

        init() {
            let suite = "DanmakuTranslationTests.\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: suite)!
            defaults.removePersistentDomain(forName: suite)
            settings = RoomTranslationSettings(defaults: defaults, secretStorage: secrets)
        }
    }

    final class DanmakuMemorySecretStorage: RoomTranslationSecretStorage {
        var data: Data?
        func read() throws -> Data? { data }
        func write(_ data: Data) throws { self.data = data }
        func delete() throws { data = nil }
    }

    struct DanmakuFixedLanguageDetector: RoomTitleLanguageDetecting {
        let language: String?
        func sourceLanguage(for text: String) -> String? { language }
    }

    actor DanmakuPrefixProvider: RoomTranslationProvider {
        private(set) var requests: [RoomTranslationRequest] = []
        var callCount: Int { requests.count }

        func translate(_ request: RoomTranslationRequest) async throws -> String {
            requests.append(request)
            return "译:\(request.text)"
        }
    }

    actor DanmakuControlledProvider: RoomTranslationProvider {
        enum Behavior: Sendable {
            case hold
            case cancellableHold
            case value(String)
            case failure(RoomTranslationError)
        }

        private var behaviors: [String: Behavior]
        private struct PendingRequest {
            let text: String
            let continuation: CheckedContinuation<String, any Error>
        }

        private struct CallWaiter {
            let expected: Int
            let continuation: CheckedContinuation<Void, Never>
        }

        private var continuations: [UUID: PendingRequest] = [:]
        private var callWaiters: [UUID: CallWaiter] = [:]
        private(set) var callCount = 0

        init(behaviors: [String: Behavior]) {
            self.behaviors = behaviors
        }

        func translate(_ request: RoomTranslationRequest) async throws -> String {
            callCount += 1
            resumeSatisfiedCallWaiters()
            switch behaviors[request.text] ?? .value("译:\(request.text)") {
            case .hold:
                return try await withCheckedThrowingContinuation { continuation in
                    continuations[UUID()] = PendingRequest(
                        text: request.text,
                        continuation: continuation
                    )
                }
            case .cancellableHold:
                let requestID = UUID()
                return try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in
                        if Task.isCancelled {
                            continuation.resume(throwing: CancellationError())
                        } else {
                            continuations[requestID] = PendingRequest(
                                text: request.text,
                                continuation: continuation
                            )
                        }
                    }
                } onCancel: {
                    Task { await self.cancelRequest(requestID) }
                }
            case .value(let value):
                return value
            case .failure(let error):
                throw error
            }
        }

        func waitForCallCount(_ expected: Int) async {
            guard callCount < expected, !Task.isCancelled else {
                #expect(callCount >= expected)
                return
            }
            let waiterID = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if callCount >= expected || Task.isCancelled {
                        continuation.resume()
                    } else {
                        callWaiters[waiterID] = CallWaiter(
                            expected: expected,
                            continuation: continuation
                        )
                    }
                }
            } onCancel: {
                Task { await self.cancelCallWaiter(waiterID) }
            }
            #expect(callCount >= expected)
        }

        func resume(_ text: String, returning value: String) {
            removeContinuation(for: text)?.resume(returning: value)
        }

        func resume(_ text: String, throwing error: any Error) {
            removeContinuation(for: text)?.resume(throwing: error)
        }

        func resumeAll(returning value: String) {
            let pending = continuations.values.map(\.continuation)
            continuations.removeAll()
            for continuation in pending { continuation.resume(returning: value) }
        }

        func finish() {
            let pending = continuations.values.map(\.continuation)
            continuations.removeAll()
            for continuation in pending {
                continuation.resume(throwing: CancellationError())
            }
            let waiters = callWaiters.values.map(\.continuation)
            callWaiters.removeAll()
            for continuation in waiters { continuation.resume() }
        }

        private func removeContinuation(
            for text: String
        ) -> CheckedContinuation<String, any Error>? {
            guard let entry = continuations.first(where: { $0.value.text == text }) else {
                return nil
            }
            return continuations.removeValue(forKey: entry.key)?.continuation
        }

        private func cancelRequest(_ requestID: UUID) {
            continuations.removeValue(forKey: requestID)?.continuation.resume(
                throwing: CancellationError()
            )
        }

        private func resumeSatisfiedCallWaiters() {
            let satisfied = callWaiters.filter { $0.value.expected <= callCount }
            for (id, waiter) in satisfied {
                callWaiters.removeValue(forKey: id)
                waiter.continuation.resume()
            }
        }

        private func cancelCallWaiter(_ waiterID: UUID) {
            callWaiters.removeValue(forKey: waiterID)?.continuation.resume()
        }
    }

    actor DanmakuSuspendedTimeoutGate {
        private var continuations: [UUID: CheckedContinuation<Void, any Error>] = [:]

        func sleep(for _: Duration) async throws {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<Void, any Error>) in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        continuations[id] = continuation
                    }
                }
            } onCancel: {
                Task { await self.cancel(id) }
            }
        }

        func finish() {
            let pending = continuations.values
            continuations.removeAll()
            for continuation in pending {
                continuation.resume(throwing: CancellationError())
            }
        }

        private func cancel(_ id: UUID) {
            continuations.removeValue(forKey: id)?.resume(throwing: CancellationError())
        }
    }

    @MainActor
    final class DanmakuDeliveryLog {
        var messages: [DanmakuDisplayMessage] = [] {
            didSet {
                guard let waiter, messages.count >= waiter.count else { return }
                self.waiter = nil
                waiter.continuation.resume()
            }
        }

        // Each log is awaited sequentially by its owning test.
        private var waiter: (count: Int, continuation: CheckedContinuation<Void, Never>)?

        func waitForCount(_ count: Int) async {
            guard messages.count < count, !Task.isCancelled else { return }
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if Task.isCancelled {
                        continuation.resume()
                    } else {
                        waiter = (count, continuation)
                    }
                }
            } onCancel: {
                Task { @MainActor in
                    let waiter = self.waiter
                    self.waiter = nil
                    waiter?.continuation.resume()
                }
            }
        }
    }

    @MainActor
    func makePipeline(
        fixture: DanmakuSettingsFixture,
        provider: any RoomTranslationProvider,
        detector: any RoomTitleLanguageDetecting = DanmakuFixedLanguageDetector(language: "en"),
        broker: DanmakuTranslationBroker = DanmakuTranslationBroker(cloudMinimumRequestInterval: .zero),
        maximumPending: Int? = nil,
        messageTimeout: Duration = .seconds(1)
    ) -> DanmakuTranslationPipeline {
        if let maximumPending {
            return DanmakuTranslationPipeline(
                settings: fixture.settings,
                languageDetector: detector,
                appleProvider: provider,
                llmProvider: provider,
                broker: broker,
                maximumPending: maximumPending,
                messageTimeout: messageTimeout
            )
        }
        return DanmakuTranslationPipeline(
            settings: fixture.settings,
            languageDetector: detector,
            appleProvider: provider,
            llmProvider: provider,
            broker: broker,
            messageTimeout: messageTimeout
        )
    }

    @MainActor
    func deliveredMessage(
        from pipeline: DanmakuTranslationPipeline,
        message: DanmakuDisplayMessage,
        onNativeTranslationFailure: (@MainActor (RoomTranslationError) -> Void)? = nil
    ) async -> DanmakuDisplayMessage {
        await withCheckedContinuation { continuation in
            pipeline.enqueue(message, onNativeTranslationFailure: onNativeTranslationFailure) {
                continuation.resume(returning: $0)
            }
        }
    }

    @MainActor
    func waitForDeliveryCount(_ count: Int, in log: DanmakuDeliveryLog) async {
        await log.waitForCount(count)
        #expect(log.messages.count == count)
    }

    func message(_ text: String) -> DanmakuDisplayMessage {
        DanmakuDisplayMessage(text: text, nickname: "viewer", color: 0xFFFFFF)
    }
}
