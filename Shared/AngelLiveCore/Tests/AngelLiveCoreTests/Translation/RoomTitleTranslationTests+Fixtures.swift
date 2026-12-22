import Foundation
import Synchronization
@testable import AngelLiveCore

extension RoomTitleTranslationTests {
    @MainActor
    final class SettingsFixture {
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

    final class MemoryTranslationSecretStorage: RoomTranslationSecretStorage, Sendable {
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

    struct FixedLanguageDetector: RoomTitleLanguageDetecting {
        let language: String?
        func sourceLanguage(for text: String) -> String? { language }
    }

    actor RecordingTranslationProvider: RoomTranslationProvider {
        let result: String
        private(set) var requests: [RoomTranslationRequest] = []
        var callCount: Int { requests.count }

        init(result: String) { self.result = result }
        func translate(_ request: RoomTranslationRequest) async throws -> String {
            requests.append(request)
            return result
        }
    }
}
