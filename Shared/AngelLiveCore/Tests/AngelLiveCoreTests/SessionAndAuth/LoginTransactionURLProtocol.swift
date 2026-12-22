import Foundation

final class LoginTransactionURLProtocol: URLProtocol {
    private static let countLock = NSLock()
    private nonisolated(unsafe) static var cacheableCounts: [String: Int] = [:]
    private nonisolated(unsafe) static var capturedHeaders: [String: [String: String]] = [:]
    private nonisolated(unsafe) static var capturedURLs: [String: String] = [:]
    private nonisolated(unsafe) static var cleartextRedirectHits = 0
    private nonisolated(unsafe) static var stalledStarts = 0
    private nonisolated(unsafe) static var stalledStops = 0
    private nonisolated(unsafe) static var observedStalledTimeout: TimeInterval = 0

    static func resetCacheableRequestCount(for path: String) {
        countLock.withLock { cacheableCounts[path] = 0 }
    }

    static func cacheableRequestCount(for path: String) -> Int {
        countLock.withLock { cacheableCounts[path] ?? 0 }
    }

    static func resetCapturedHeaders(for path: String) {
        countLock.withLock {
            capturedHeaders.removeValue(forKey: path)
            capturedURLs.removeValue(forKey: path)
        }
    }

    static func capturedHeader(named name: String, for path: String) -> String? {
        countLock.withLock {
            capturedHeaders[path]?.first {
                $0.key.caseInsensitiveCompare(name) == .orderedSame
            }?.value
        }
    }

    static func capturedURL(for path: String) -> String? {
        countLock.withLock { capturedURLs[path] }
    }

    static func resetCleartextRedirectHitCount() {
        countLock.withLock { cleartextRedirectHits = 0 }
    }

    static var cleartextRedirectHitCount: Int {
        countLock.withLock { cleartextRedirectHits }
    }

    static func resetStalledRequestState() {
        countLock.withLock {
            stalledStarts = 0
            stalledStops = 0
            observedStalledTimeout = 0
        }
    }

    static var stalledStartCount: Int {
        countLock.withLock { stalledStarts }
    }

    static var stalledStopCount: Int {
        countLock.withLock { stalledStops }
    }

    static var stalledTimeout: TimeInterval {
        countLock.withLock { observedStalledTimeout }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "login-transaction.invalid"
            || request.url?.host == "login-transaction-other.invalid"
            || request.url?.host == "login-destination.invalid"
            || request.url?.host == "allowed-destination.invalid"
            || request.url?.host == "registration-source.invalid"
            || request.url?.host == "unlisted-destination.invalid"
            || request.url?.host == "127.0.0.1"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        Self.countLock.withLock {
            Self.capturedHeaders[url.path] = request.allHTTPHeaderFields ?? [:]
            Self.capturedURLs[url.path] = url.absoluteString
        }
        if url.path.hasPrefix("/device-redirect-"), url.path.hasSuffix("-start") {
            let destination = URL(string: url.absoluteString.replacingOccurrences(of: "-start", with: "-final"))!
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                headerFields: ["Location": destination.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: destination), redirectResponse: response)
            return
        }

        if url.path == "/stalled" {
            Self.countLock.withLock {
                Self.stalledStarts += 1
                Self.observedStalledTimeout = request.timeoutInterval
            }
            return
        }

        if url.path == "/loopback-redirect" {
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": "http://login-transaction.invalid/cleartext-final"]
            ), let redirectURL = URL(string: "http://login-transaction.invalid/cleartext-final") else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(
                self,
                wasRedirectedTo: URLRequest(url: redirectURL),
                redirectResponse: response
            )
            return
        }

        if url.path == "/cleartext-final" {
            Self.countLock.withLock { Self.cleartextRedirectHits += 1 }
        }

        if url.path == "/redirect-start" {
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Location": "https://login-transaction.invalid/redirect-final",
                    "Set-Cookie": "hop=middle; Path=/"
                ]
            ), let redirectURL = URL(string: "https://login-transaction.invalid/redirect-final") else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            var redirectedRequest = URLRequest(url: redirectURL)
            redirectedRequest.httpMethod = request.httpMethod
            for (name, value) in request.allHTTPHeaderFields ?? [:] {
                redirectedRequest.setValue(value, forHTTPHeaderField: name)
            }
            client?.urlProtocol(
                self,
                wasRedirectedTo: redirectedRequest,
                redirectResponse: response
            )
            return
        }

        if url.path == "/cross-start" {
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: 307,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Location": "https://login-transaction-other.invalid/cross-final",
                    "Set-Cookie": "initialHostOnly=one; Path=/"
                ]
            ), let redirectURL = URL(string: "https://login-transaction-other.invalid/cross-final") else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            var redirectedRequest = URLRequest(url: redirectURL)
            redirectedRequest.httpMethod = request.httpMethod
            for (name, value) in request.allHTTPHeaderFields ?? [:] {
                redirectedRequest.setValue(value, forHTTPHeaderField: name)
            }
            client?.urlProtocol(
                self,
                wasRedirectedTo: redirectedRequest,
                redirectResponse: response
            )
            return
        }

        if url.path == "/manual-redirect" {
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Location": "https://login-transaction.invalid/redirect-final",
                    "Set-Cookie": "hop=middle; Path=/"
                ]
            ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        if url.path == "/unique" {
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/plain"]
            ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(UUID().uuidString.utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        if url.path.hasPrefix("/policy-") {
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/plain"]
            ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            let body = """
            handlesCookies=\(request.httpShouldHandleCookies);\
            reloadIgnoringCache=\(request.cachePolicy == .reloadIgnoringLocalCacheData);\
            cookie=\(request.value(forHTTPHeaderField: "Cookie") ?? "");\
            injected=\(request.value(forHTTPHeaderField: "X-Vault") ?? "")
            """
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        if url.path.hasPrefix("/cacheable-") {
            let hit = Self.countLock.withLock {
                let next = (Self.cacheableCounts[url.path] ?? 0) + 1
                Self.cacheableCounts[url.path] = next
                return next
            }
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "text/plain",
                    "Cache-Control": "public, max-age=3600"
                ]
            ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            let body = "hit=\(hit);cookie=\(request.value(forHTTPHeaderField: "Cookie") ?? "")"
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .allowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        let setCookie: String
        if url.path == "/redirect-final" || url.path == "/cross-final" {
            setCookie = "final=ready; Path=/"
        } else if url.path == "/register-anonymous-cookie" {
            setCookie = "anonymous_device=transaction-value; Path=/; Secure"
        } else {
            setCookie = "server=three; Path=/, callback=four; Path=/callback"
        }
        guard
              let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "text/plain; charset=utf-8",
                    "Set-Cookie": setCookie
                ]
              ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let responseBody: String
        if url.path.hasPrefix("/capture-") || url.path == "/redirect-final" {
            responseBody = "ok"
        } else {
            let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
            responseBody = [
                cookie,
                request.value(forHTTPHeaderField: "X-Token") ?? "",
                request.value(forHTTPHeaderField: "X-CSRF") ?? "",
                request.value(forHTTPHeaderField: "X-Auth") ?? "",
                request.value(forHTTPHeaderField: "Credential") ?? ""
            ].joined(separator: "|")
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(responseBody.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        guard request.url?.path == "/stalled" else { return }
        Self.countLock.withLock { Self.stalledStops += 1 }
    }
}
