import Foundation
import os
import Testing
@testable import AngelLiveCore

@Suite("Plugin runtime diagnostics", .serialized)
struct PluginRuntimeDiagnosticsTests {
    @Test("stopping a released request at its headers suppresses body and completion")
    func stopDuringResponseDelivery() async throws {
        let host = "\(UUID().uuidString.lowercased()).runtime-diagnostics.invalid"
        let url = try #require(URL(string: "https://\(host)/fixture"))
        RuntimeDiagnosticsURLProtocol.holdResponses(for: host)
        await confirmation("Received headers exactly once") { headers in
            let client = StopAtHeadersClient { request in
                headers()
                request.stopLoading()
            }
            let request = RuntimeDiagnosticsURLProtocol(request: URLRequest(url: url), cachedResponse: nil, client: client)
            request.startLoading()
            RuntimeDiagnosticsURLProtocol.releaseResponses(for: host)
        }
    }

    @Test("stopping on another thread waits for headers and suppresses body and completion")
    func concurrentStopDuringResponseDelivery() throws {
        let host = "\(UUID().uuidString.lowercased()).runtime-diagnostics.invalid"
        let url = try #require(URL(string: "https://\(host)/fixture"))
        let ready = DispatchSemaphore(value: 0)
        let inHeaders = DispatchSemaphore(value: 0)
        let stopping = DispatchSemaphore(value: 0)
        let stopped = DispatchSemaphore(value: 0)
        let client = StopAtHeadersClient { _ in
            inHeaders.signal()
            #expect(stopping.wait(timeout: .now() + 2) == .success)
            // The other thread must not return from stopLoading while this callback is active.
            if stopped.wait(timeout: .now() + .milliseconds(50)) == .success {
                Issue.record("stopLoading returned during didReceive")
                stopped.signal()
            }
        }

        RuntimeDiagnosticsURLProtocol.holdResponses(for: host)
        Thread.detachNewThread {
            let request = RuntimeDiagnosticsURLProtocol(request: URLRequest(url: url), cachedResponse: nil, client: client)
            request.startLoading()
            ready.signal()
            guard inHeaders.wait(timeout: .now() + 2) == .success else { return }
            stopping.signal()
            request.stopLoading()
            stopped.signal()
        }
        try #require(ready.wait(timeout: .now() + 2) == .success)
        RuntimeDiagnosticsURLProtocol.releaseResponses(for: host)
        #expect(stopped.wait(timeout: .now() + 2) == .success)
    }

    @Test("overlapping HTTP completions remain attached to their initiating calls")
    @MainActor
    func overlappingHTTPKeepsExactParent() async throws {
        let fixture = RuntimeDiagnosticFixture(holdResponses: true)
        defer { fixture.close() }
        try await fixture.runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              first() {
                return Host.http.request({ url: "https://\(fixture.host)/first" });
              },
              second() {
                return Host.http.request({ url: "https://\(fixture.host)/second" });
              }
            };
            """)

        let firstContext = fixture.makeContext(method: "first")
        let secondContext = fixture.makeContext(method: "second")
        async let first: Void = invoke(
            fixture.runtime,
            name: "first",
            context: firstContext
        )
        async let second: Void = invoke(
            fixture.runtime,
            name: "second",
            context: secondContext
        )
        await fixture.runtime.waitForPendingPromiseCallForTesting(minimumCount: 2)
        fixture.releaseResponses()
        try await first
        try await second
        try await fixture.waitForHTTPRecords(2)

        let entries = fixture.console.snapshot(sessionID: fixture.sessionID)
        let firstEntry = try #require(entries.first { $0.id == firstContext.entryID })
        let secondEntry = try #require(entries.first { $0.id == secondContext.entryID })
        #expect(firstEntry.httpRecords.count == 1)
        #expect(secondEntry.httpRecords.count == 1)
        let firstRecord = try #require(firstEntry.httpRecords.first)
        let secondRecord = try #require(secondEntry.httpRecords.first)
        #expect(firstRecord.url.hasSuffix("/first"))
        #expect(secondRecord.url.hasSuffix("/second"))
        #expect(firstRecord.association == .exact)
        #expect(secondRecord.association == .exact)
    }

    @Test("a cancelled call cannot redirect its late HTTP response to a newer call")
    @MainActor
    func cancelledCallKeepsFrozenHTTPParent() async throws {
        let fixture = RuntimeDiagnosticFixture(holdResponses: true)
        defer { fixture.close() }
        try await fixture.runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              first() {
                return Host.http.request({ url: "https://\(fixture.host)/first" });
              },
              second() {
                return Host.http.request({ url: "https://\(fixture.host)/second" });
              }
            };
            """)

        let cancelledContext = fixture.makeContext(method: "first")
        let cancelledTask = Task {
            try await invoke(fixture.runtime, name: "first", context: cancelledContext)
        }
        await fixture.runtime.waitForPendingPromiseCallForTesting()
        cancelledTask.cancel()
        await #expect(throws: CancellationError.self) { try await cancelledTask.value }

        let newerContext = fixture.makeContext(method: "second")
        async let newer: Void = invoke(fixture.runtime, name: "second", context: newerContext)
        await fixture.runtime.waitForPendingPromiseCallForTesting()
        fixture.releaseResponses()
        try await newer
        try await fixture.waitForHTTPRecords(2)

        let entries = fixture.console.snapshot(sessionID: fixture.sessionID)
        let cancelledEntry = try #require(entries.first { $0.id == cancelledContext.entryID })
        let newerEntry = try #require(entries.first { $0.id == newerContext.entryID })
        #expect(cancelledEntry.httpRecords.count == 1)
        #expect(newerEntry.httpRecords.count == 1)
        let cancelledRecord = try #require(cancelledEntry.httpRecords.first)
        let newerRecord = try #require(newerEntry.httpRecords.first)
        #expect(cancelledRecord.url.hasSuffix("/first"))
        #expect(newerRecord.url.hasSuffix("/second"))
    }

    @Test("HTTP started after a Promise suspension is retained without guessed attribution")
    @MainActor
    func delayedHTTPUsesStandaloneUncertainEntry() async throws {
        let fixture = RuntimeDiagnosticFixture(holdResponses: true)
        defer { fixture.close() }
        try await fixture.runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              delayedFirst() {
                return Host.http.request({ url: "https://\(fixture.host)/gate-first" }).then(function () {
                  return Host.http.request({ url: "https://runtime-diagnostics.invalid/delayed-first" });
                });
              },
              delayedSecond() {
                return Host.http.request({ url: "https://\(fixture.host)/gate-second" }).then(function () {
                  return Host.http.request({ url: "https://runtime-diagnostics.invalid/delayed-second" });
                });
              }
            };
            """)

        let firstContext = fixture.makeContext(method: "delayedFirst")
        let secondContext = fixture.makeContext(method: "delayedSecond")
        async let first: Void = invoke(
            fixture.runtime,
            name: "delayedFirst",
            context: firstContext
        )
        async let second: Void = invoke(
            fixture.runtime,
            name: "delayedSecond",
            context: secondContext
        )
        await fixture.runtime.waitForPendingPromiseCallForTesting(minimumCount: 2)
        fixture.releaseResponses()
        try await first
        try await second
        try await fixture.waitForHTTPRecords(4)

        let entries = fixture.console.snapshot(sessionID: fixture.sessionID)
        let parents = entries.filter { [firstContext.entryID, secondContext.entryID].contains($0.id) }
        let standalone = entries.filter { $0.method == "Host.http" }
        #expect(parents.allSatisfy { $0.httpRecords.count == 1 })
        #expect(parents.count == 2)
        #expect(parents.allSatisfy { $0.httpRecords.first?.association == .exact })
        #expect(standalone.count == 2)
        #expect(standalone.allSatisfy { $0.httpRecords.first?.association == .uncertain })
        #expect(standalone.allSatisfy { $0.httpRecords.first?.candidateEntryIDs.isEmpty == false })
    }

    @Test("mixed diagnostic sessions never fall back to the newer session")
    @MainActor
    func mixedSessionsRemainUnassigned() async throws {
        let fixture = RuntimeDiagnosticFixture()
        defer { fixture.close() }
        try await fixture.runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              never() { return new Promise(function () {}); },
              http() {
                return Host.http.request({
                  url: "https://runtime-diagnostics.invalid/mixed?token=fixture-secret"
                });
              }
            };
            """)

        let oldContext = fixture.makeContext(method: "oldNever")
        let oldTask = Task {
            try await invoke(fixture.runtime, name: "never", context: oldContext)
        }
        await fixture.runtime.waitForPendingPromiseCallForTesting()

        let newSessionID = UUID()
        fixture.console.setDiagnosticSessionID(newSessionID)
        let newContext = fixture.makeContext(method: "newNever")
        let newTask = Task {
            try await invoke(fixture.runtime, name: "never", context: newContext)
        }
        await fixture.runtime.waitForPendingPromiseCallForTesting(minimumCount: 2)

        _ = try await fixture.runtime.callPluginFunction(name: "http")

        oldTask.cancel()
        newTask.cancel()
        _ = try? await oldTask.value
        _ = try? await newTask.value

        try await fixture.waitForHTTPRecords(1)
        let standalone = try #require(
            fixture.console.entries.first { $0.method == "Host.http" }
        )
        let record = try #require(standalone.httpRecords.first)
        #expect(standalone.diagnosticSessionID == nil)
        #expect(record.association == .uncertain)
        #expect(Set(record.candidateEntryIDs) == Set([oldContext.entryID, newContext.entryID]))
        #expect(!record.url.contains("fixture-secret"))
        #expect(
            fixture.console.omissionSummary(sessionID: fixture.sessionID)
                .unassignedHTTPRecordCount == 1
        )
        #expect(
            fixture.console.omissionSummary(sessionID: newSessionID)
                .unassignedHTTPRecordCount == 1
        )
    }

    @Test("standalone requests use the active session of their own console")
    @MainActor
    func standaloneRequestsKeepTheirRecordingScope() async throws {
        let first = RuntimeDiagnosticFixture()
        let second = RuntimeDiagnosticFixture()
        defer {
            first.close()
            second.close()
        }
        let script = """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              http() { return Host.http.request({ url: "https://runtime-diagnostics.invalid/standalone" }); }
            };
            """
        for fixture in [first, second] {
            try await fixture.runtime.evaluate(script: script)
            _ = try await fixture.runtime.callPluginFunction(name: "http")
        }
        for fixture in [first, second] {
            try await fixture.waitForHTTPRecords(1)
            try #require(fixture.console.entries.count == 1)
            let entry = try #require(fixture.console.entries.first)
            #expect(entry.diagnosticSessionID == fixture.sessionID)
            #expect(entry.httpRecords.first?.association == .unassociated)
            #expect(fixture.console.omissionSummary(sessionID: fixture.sessionID).unassignedHTTPRecordCount == 0)
        }
    }

    @Test("synchronous and Promise errors retain safe JavaScript stacks")
    @MainActor
    func exceptionsRetainSnapshots() async throws {
        let fixture = RuntimeDiagnosticFixture()
        defer { fixture.close() }
        try await fixture.runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              syncFailure() {
                const error = new TypeError("sync failure marker");
                error.sourceURL = "https://login.example.invalid/plugin.js?token=fixture-secret";
                error.line = 41;
                error.column = 9;
                throw error;
              },
              promiseFailure() {
                return Promise.resolve().then(function promiseStep() {
                  throw new Error("promise failure marker");
                });
              }
            };
            """)

        let syncContext = fixture.makeContext(method: "syncFailure")
        await #expect(throws: LiveParsePluginError.self) {
            _ = try await fixture.runtime.callPluginFunction(
                name: "syncFailure",
                consoleContext: syncContext
            )
        }
        let promiseContext = fixture.makeContext(method: "promiseFailure")
        await #expect(throws: LiveParsePluginError.self) {
            _ = try await fixture.runtime.callPluginFunction(
                name: "promiseFailure",
                consoleContext: promiseContext
            )
        }

        let entries = fixture.console.snapshot(sessionID: fixture.sessionID)
        let syncException = try #require(entries.first { $0.id == syncContext.entryID }?.exception)
        let promiseException = try #require(entries.first { $0.id == promiseContext.entryID }?.exception)
        #expect(syncException.name == "TypeError")
        #expect(syncException.message.contains("sync failure marker"))
        #expect(syncException.stack?.contains("syncFailure") == true)
        #expect(syncException.sourceURL?.contains("fixture-secret") == false)
        #expect(syncException.line == 41)
        #expect(syncException.column == 9)
        #expect(promiseException.message.contains("promise failure marker"))
        #expect(promiseException.stack?.contains("promiseStep") == true)
    }

    @Test("HTTP bodies report truncation and sensitive calls retain omission")
    @MainActor
    func bodyMetadataAndSensitiveProtection() async throws {
        let fixture = RuntimeDiagnosticFixture()
        defer { fixture.close() }
        try await fixture.runtime.evaluate(script: """
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              longBody() {
                return Host.http.request({ url: "https://runtime-diagnostics.invalid/long" });
              },
              sensitive() {
                return Host.http.request({
                  url: "https://runtime-diagnostics.invalid/sensitive?token=fixture-secret",
                  method: "POST",
                  headers: { Authorization: "Bearer fixture-secret" },
                  body: "fixture-secret"
                });
              }
            };
            """)

        let longContext = fixture.makeContext(method: "longBody")
        _ = try await fixture.runtime.callPluginFunction(
            name: "longBody",
            consoleContext: longContext
        )

        let sensitiveContext = fixture.makeContext(method: "sensitive")
        await fixture.runtime.beginSensitiveLoggingSuppression()
        _ = try await fixture.runtime.callPluginFunction(
            name: "sensitive",
            consoleContext: sensitiveContext
        )
        await fixture.runtime.endSensitiveLoggingSuppression()
        try await fixture.waitForHTTPRecords(2)

        let entries = fixture.console.snapshot(sessionID: fixture.sessionID)
        let longRecord = try #require(entries.first { $0.id == longContext.entryID }?.httpRecords.first)
        #expect(longRecord.responseBodyKind == .utf8)
        #expect(
            longRecord.responseBodyByteCount
                == SupportDiagnosticSanitizer.maximumBodyBytes + 1_024
        )
        #expect(longRecord.responseBodyWasTruncated)
        #expect(
            (longRecord.responseBody?.utf8.count ?? 0)
                <= SupportDiagnosticSanitizer.maximumBodyBytes
        )

        let sensitiveRecord = try #require(entries.first { $0.id == sensitiveContext.entryID }?.httpRecords.first)
        #expect(sensitiveRecord.headers.isEmpty)
        #expect(sensitiveRecord.body == nil)
        #expect(sensitiveRecord.bodyKind == .omittedSensitive)
        let encoded = try JSONEncoder().encode(sensitiveRecord)
        let text = String(decoding: encoded, as: UTF8.self)
        #expect(!text.contains("fixture-secret"))
    }
}

@MainActor
private final class RuntimeDiagnosticFixture {
    let sessionID = UUID()
    let console = PluginConsoleService()
    let runtime: JSRuntime
    let host = "\(UUID().uuidString.lowercased()).runtime-diagnostics.invalid"
    private let session: URLSession

    init(holdResponses: Bool = false) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RuntimeDiagnosticsURLProtocol.self]
        session = URLSession(configuration: configuration)
        runtime = JSRuntime(
            pluginId: "fixture.plugin", session: session, nativeStream: nil,
            loginTransactionStore: .shared, credentialDomains: [], platformSessionOverride: nil,
            logHandler: nil, console: console
        )
        console.setDiagnosticSessionID(sessionID)
        if holdResponses { RuntimeDiagnosticsURLProtocol.holdResponses(for: host) }
    }

    func makeContext(method: String) -> PluginConsoleInvocationContext {
        let entryID = console.log(
            tag: "fixture.plugin",
            method: method,
            pluginVersion: "1.2.3",
            operationID: UUID()
        )
        return console.invocationContext(for: entryID)!
    }

    func releaseResponses() {
        RuntimeDiagnosticsURLProtocol.releaseResponses(for: host)
    }

    func close() {
        releaseResponses()
        session.invalidateAndCancel()
    }

    func waitForHTTPRecords(_ expected: Int) async throws {
        // HTTP logging is delivered to the main actor independently of Promise completion.
        let deadline = ContinuousClock.now + .milliseconds(500)
        func count() -> Int { console.entries.reduce(0) { $0 + $1.httpRecords.count } }
        while count() < expected, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(count() == expected)
    }
}

private final class StopAtHeadersClient: NSObject, URLProtocolClient, Sendable {
    let receivedHeaders: @Sendable (URLProtocol) -> Void
    init(receivedHeaders: @escaping @Sendable (URLProtocol) -> Void) { self.receivedHeaders = receivedHeaders }

    func urlProtocol(_ request: URLProtocol, didReceive response: URLResponse, cacheStoragePolicy policy: URLCache.StoragePolicy) {
        receivedHeaders(request)
    }

    func urlProtocol(_ request: URLProtocol, didLoad data: Data) { Issue.record("Received data after stop") }
    func urlProtocolDidFinishLoading(_ request: URLProtocol) { Issue.record("Finished after stop") }
    func urlProtocol(_ request: URLProtocol, didFailWithError error: Error) { Issue.record(error) }
    func urlProtocol(_ request: URLProtocol, wasRedirectedTo other: URLRequest, redirectResponse: URLResponse) {
        Issue.record("Unexpected redirect")
    }
    func urlProtocol(_ request: URLProtocol, cachedResponseIsValid cachedResponse: CachedURLResponse) {
        Issue.record("Unexpected cached response")
    }
    func urlProtocol(_ request: URLProtocol, didReceive challenge: URLAuthenticationChallenge) {
        Issue.record("Unexpected challenge")
    }
    func urlProtocol(_ request: URLProtocol, didCancel challenge: URLAuthenticationChallenge) {
        Issue.record("Unexpected challenge cancellation")
    }
}

private final class RuntimeDiagnosticsURLProtocol: URLProtocol {
    // Hold only the responses, never URLSession's callback thread. A request
    // arriving after release observes no queue and delivers immediately.
    private static let responses = OSAllocatedUnfairLock(initialState: [String: [FixtureHTTPResponse]]())
    private let delivery = FixtureHTTPResponse.Delivery()

    static func holdResponses(for host: String) {
        responses.withLock { $0[host] = [] }
    }

    static func releaseResponses(for host: String) {
        let pending = responses.withLock { $0.removeValue(forKey: host) }
        for response in pending ?? [] { response.deliver() }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return host == "runtime-diagnostics.invalid" || host.hasSuffix(".runtime-diagnostics.invalid")
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/octet-stream"]
              ) else {
            delivery.perform { client?.urlProtocol(self, didFailWithError: URLError(.badURL)) }
            return
        }
        let data: Data
        if url.path == "/long" {
            data = Data(
                repeating: 0x61,
                count: SupportDiagnosticSanitizer.maximumBodyBytes + 1_024
            )
        } else {
            data = Data("{\"ok\":true}".utf8)
        }
        guard let client, let host = url.host else { return }
        let pending = FixtureHTTPResponse(
            protocolInstance: self, client: client, response: response, data: data, delivery: delivery
        )
        let held = Self.responses.withLock { queues in
            guard queues[host] != nil else { return false }
            queues[host]?.append(pending)
            return true
        }
        if !held { pending.deliver() }
    }

    override func stopLoading() {
        if let host = request.url?.host {
            Self.responses.withLock { [delivery] queues in
                queues[host]?.removeAll { $0.delivery === delivery }
            }
        }
        delivery.stop()
    }
}

private func invoke(
    _ runtime: JSRuntime,
    name: String,
    context: PluginConsoleInvocationContext
) async throws {
    _ = try await runtime.callPluginFunction(name: name, consoleContext: context)
}
