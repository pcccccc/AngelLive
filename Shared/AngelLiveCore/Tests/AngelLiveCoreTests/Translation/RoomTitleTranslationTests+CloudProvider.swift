import Foundation
import Synchronization
import Testing
@testable import AngelLiveCore

extension RoomTitleTranslationTests {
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
        let baseURL: URL = try #require(URL(string: "https://api.example.invalid/custom/base"))
        let request = RoomTranslationRequest(
            text: "A neutral room title",
            sourceLanguage: "en",
            targetLanguage: "zh-Hans",
            baseURL: baseURL,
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
