import Foundation
import Synchronization
@testable import AngelLiveCore

@MainActor
final class SubtitleTranslationSettingsFixture {
    let defaults: UserDefaults
    let secrets = SubtitleMemorySecretStorage()
    let settings: RoomTranslationSettings

    init() {
        let suite = "LiveSubtitleTranslationTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        settings = RoomTranslationSettings(defaults: defaults, secretStorage: secrets)
    }
}

final class SubtitleMemorySecretStorage: RoomTranslationSecretStorage {
    var data: Data?
    func read() throws -> Data? { data }
    func write(_ data: Data) throws { self.data = data }
    func delete() throws { data = nil }
}

actor SubtitleImmediateProvider: RoomTranslationProvider {
    let result: String
    private(set) var requests: [RoomTranslationRequest] = []

    init(result: String) {
        self.result = result
    }

    func translate(_ request: RoomTranslationRequest) async throws -> String {
        requests.append(request)
        return result
    }
}

@MainActor
final class SubtitleControlledProvider: RoomTranslationProvider {
    private(set) var requests: [RoomTranslationRequest] = []
    private(set) var arrivalInstants: [ContinuousClock.Instant] = []
    private var continuations: [Int: CheckedContinuation<String, any Error>] = [:]
    private let callEvents: AsyncStream<Int>
    private let callEventContinuation: AsyncStream<Int>.Continuation

    var callCount: Int { requests.count }

    init() {
        (callEvents, callEventContinuation) = AsyncStream.makeStream(
            of: Int.self,
            bufferingPolicy: .bufferingNewest(1)
        )
    }

    func translate(_ request: RoomTranslationRequest) async throws -> String {
        let call = requests.count
        requests.append(request)
        arrivalInstants.append(.now)
        callEventContinuation.yield(requests.count)
        return try await withCheckedThrowingContinuation { continuation in
            continuations[call] = continuation
        }
    }

    func waitForCallCount(_ expected: Int) async throws {
        guard requests.count < expected else { return }
        // Each provider has exactly one sequential event consumer per test.
        for await count in callEvents {
            try Task.checkCancellation()
            if count >= expected { return }
        }
        try Task.checkCancellation()
        throw SubtitleTestError.callEventsFinished
    }

    func resolve(call: Int, returning value: String) {
        continuations.removeValue(forKey: call)?.resume(returning: value)
    }

    func finish() {
        callEventContinuation.finish()
        let pending = Array(continuations.values)
        continuations.removeAll()
        for continuation in pending {
            continuation.resume(throwing: CancellationError())
        }
    }
}

actor SubtitleFailingProvider: RoomTranslationProvider {
    let error: RoomTranslationError
    private(set) var callCount = 0
    private(set) var lastRequest: RoomTranslationRequest?

    init(error: RoomTranslationError) {
        self.error = error
    }

    func translate(_ request: RoomTranslationRequest) async throws -> String {
        callCount += 1
        lastRequest = request
        throw error
    }
}

actor SubtitleScriptedProvider: RoomTranslationProvider {
    private var outcomes: [SubtitleProviderOutcome]
    private(set) var requests: [RoomTranslationRequest] = []

    init(outcomes: [SubtitleProviderOutcome]) {
        self.outcomes = outcomes
    }

    func translate(_ request: RoomTranslationRequest) async throws -> String {
        requests.append(request)
        guard !outcomes.isEmpty else { throw RoomTranslationError.invalidResponse }
        switch outcomes.removeFirst() {
        case .success(let text):
            return text
        case .failure(let error):
            throw error
        }
    }
}

final class SubtitleTranslationURLProtocol: URLProtocol {
    enum Outcome: Sendable {
        case success(String)
        case failure(URLError.Code)
    }

    private struct State: Sendable {
        var outcomes: [Outcome] = []
        var requestCount = 0
    }

    // URLSession can invoke URLProtocol callbacks concurrently. This mutex
    // protects the fixture state; a dedicated hostname keeps it isolated to
    // this one transport test even when the test runner executes in parallel.
    private static let state = Mutex(State())

    static var requestCount: Int {
        state.withLock { $0.requestCount }
    }

    static func reset(outcomes: [Outcome]) {
        state.withLock {
            $0.outcomes = outcomes
            $0.requestCount = 0
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "subtitle-translation.example.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let outcome = Self.state.withLock { state -> Outcome in
            state.requestCount += 1
            guard !state.outcomes.isEmpty else { return .failure(.badServerResponse) }
            return state.outcomes.removeFirst()
        }

        switch outcome {
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .success(let body):
            guard let url = request.url,
                  let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                  ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

enum SubtitleTestError: Error {
    case callEventsFinished
    case observationEnded
}
