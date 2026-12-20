import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Support diagnostics", .serialized)
struct SupportDiagnosticsTests {
    @MainActor
    final class Fixture {
        var entries: [PluginConsoleEntry] = []
        var recordedSessionIDs: [UUID?] = []
        var onSnapshot: (@MainActor @Sendable () -> Void)?
    }

    @Test("sanitizer removes credentials from JSON, headers, URLs, and Unicode truncation")
    func sanitizerRedactsCredentials() {
        let json = SupportDiagnosticSanitizer.body(#"{"token":"secret-value","nested":{"password":"abc"},"message":"ok"}"#)
        #expect(!json.contains("secret-value"))
        #expect(!json.contains("\"abc\""))
        #expect(json.contains("\"message\":\"ok\""))

        let headers = SupportDiagnosticSanitizer.headers([
            "Authorization": "Bearer very-secret",
            "X-Trace": "trace-1"
        ])
        #expect(headers["Authorization"] == "<redacted>")
        #expect(headers["X-Trace"] == "trace-1")

        let inlineAuthorization = SupportDiagnosticSanitizer.text("Request failed: Authorization: Basic Zml4dHVyZTpwYXNzd29yZA==")
        #expect(!inlineAuthorization.contains("Zml4dHVyZTpwYXNzd29yZA=="))
        let headerText = SupportDiagnosticSanitizer.text("Cookie: a=b; c=d\nAuthorization: Basic dXNlcjpwYXNz\njwt='a.b.c'")
        #expect(!headerText.contains("a=b"))
        #expect(!headerText.contains("c=d"))
        #expect(!headerText.contains("dXNlcjpwYXNz"))
        #expect(!headerText.contains("a.b.c"))

        let sanitizedURL = SupportDiagnosticSanitizer.url("https://user:password@example.invalid/path?token=secret&room=42#fragment")
        #expect(!sanitizedURL.contains("password"))
        #expect(!sanitizedURL.contains("secret"))
        #expect(sanitizedURL.contains("fragment"))
        #expect(sanitizedURL.contains("token="))
        #expect(sanitizedURL.contains("room=42"))
        #expect(SupportDiagnosticSanitizer.url("https://example.invalid/#token=private&room=room-a") == "https://example.invalid/#token=<redacted>&room=room-a")
        let malformedURL = SupportDiagnosticSanitizer.url("https://user:secret@example.invalid/path with space?token=secret")
        #expect(!malformedURL.contains("secret"))

        let unicode = String(repeating: "诊断", count: 200)
        let truncated = SupportDiagnosticSanitizer.body(unicode, limit: 64)
        #expect(truncated.contains("已截断"))
        #expect(truncated.contains("字节"))
        #expect(String(decoding: Data(truncated.utf8), as: UTF8.self) == truncated)
    }

    @Test("recording freezes one session, preserves its operation ordering, and restores only the latest report")
    @MainActor
    func recordingFreezesAndRestores() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Fixture()
        let service = SupportDiagnosticsService(
            storageDirectory: directory,
            entriesProvider: { fixture.entries },
            sessionSetter: { fixture.recordedSessionIDs.append($0) }
        )

        service.startRecording()
        let sessionID = try #require(fixture.recordedSessionIDs.last ?? nil)
        let firstOperation = try #require(service.recordAction(.openedHome, context: ["query": "token=hidden"]))
        let taskLocalOperation = UUID()
        let secondOperation = SupportDiagnosticContext.$operationID.withValue(taskLocalOperation) {
            service.recordAction(.searched, context: ["keyword": "live"])
        }
        #expect(secondOperation == taskLocalOperation)

        var captured = PluginConsoleEntry(
            tag: "fixture.plugin",
            method: "getRooms",
            status: .error,
            pluginVersion: "1.2.3",
            diagnosticSessionID: sessionID,
            operationID: firstOperation
        )
        captured.requestBody = #"{"cookie":"nope","page":1}"#
        captured.responseBody = #"{"result":"ok","session":"nope"}"#
        captured.errorMessage = "NETWORK timeout token=hidden"
        captured.httpRecords = [PluginConsoleHTTPRecord(
            url: "https://example.invalid/api?auth=hidden",
            method: "GET",
            headers: ["Cookie": "a=b", "X-Request-ID": "trace"],
            responseBody: "Bearer hidden",
            responseBodyKind: .utf8,
            responseBodyByteCount: 13,
            responseBodyWasTruncated: true
        )]
        let unrelated = PluginConsoleEntry(
            tag: "source-b",
            method: "getRooms",
            diagnosticSessionID: UUID()
        )
        fixture.entries = [captured, unrelated]

        service.stopRecording()
        let report = try #require(service.lastReport)
        #expect(!service.isRecording)
        #expect(fixture.recordedSessionIDs.last == .some(nil))
        #expect(report.entries.count == 1)
        #expect(report.entries[0].pluginVersion == "1.2.3")
        #expect(report.entries[0].operationID == firstOperation)
        #expect(report.actions.map(\.operationID) == [firstOperation, taskLocalOperation])
        #expect(!service.reportText.contains("hidden"))
        #expect(service.reportText.contains("已截断"))
        fixture.entries[0].responseBody = "token=later-callback"
        #expect(!service.reportText.contains("later-callback"))

        let restored = SupportDiagnosticsService(
            storageDirectory: directory,
            entriesProvider: { [] },
            sessionSetter: { _ in }
        )
        #expect(restored.lastReport?.sessionID == report.sessionID)
        #expect(restored.errorMessage == nil)
    }

    @Test("raw HTML and JSON retain formatting, ordering, escaped text and ordinary URL parameters")
    func originalBodiesArePreserved() throws {
        let json = "{\n  \"z\": 1e+02,\n  \"rooms\" : [ { \"id\": \"room-a\", \"text\": \"\\u4f60\\u597d\" } ],\n  \"a\": \"https:\\/\\/example.invalid/list?q=live%20music&page=2\"\n}\n"
        let html = "<!doctype html>\r\n<html><head><title>直播</title></head>\r\n<body>  <a href=\"https://example.invalid/list?room=room-a&page=2\">房间</a><script>const result = {\"z\":1, \"a\":2};</script></body></html>\r\n"
        #expect(SupportDiagnosticSanitizer.body(json) == json)
        #expect(SupportDiagnosticSanitizer.body(html) == html)
        let form = "<form>\n<input value='private-csrf' name='csrfToken'>\n<input name=\"room\" value=\"room-a\">\n</form>"
        let sanitizedForm = SupportDiagnosticSanitizer.body(form)
        #expect(!sanitizedForm.contains("private-csrf"))
        #expect(sanitizedForm.contains("<input name=\"room\" value=\"room-a\">"))
        let credentials = "{\n  \"z\": 1,\n  \"t\\u006fken\": {\"nested\":[\"private-value\"]},\n  \"url\": \"https:\\/\\/example.invalid/?room=room-a&token=private-value\",\n  \"a\": 2\n}"
        let sanitized = SupportDiagnosticSanitizer.body(credentials)
        #expect(!sanitized.contains("private-value"))
        #expect(sanitized.contains("\"z\": 1,\n"))
        #expect(sanitized.contains("room=room-a"))
        #expect(sanitized.hasSuffix("\"a\": 2\n}"))
        #expect(try JSONSerialization.jsonObject(with: Data(sanitized.utf8)) is [String: Any])
    }

    @Test("report and restored export include full HTML transport body and separate plugin JSON result")
    @MainActor
    func reportPreservesTransportAndPluginBodies() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Fixture()
        let service = SupportDiagnosticsService(
            storageDirectory: directory,
            entriesProvider: { fixture.entries },
            sessionSetter: { fixture.recordedSessionIDs.append($0) }
        )
        service.startRecording()
        let sessionID = try #require(fixture.recordedSessionIDs.last ?? nil)
        let operation = service.recordAction(.openedRoom, context: ["pluginID": "fixture.plugin", "roomID": "room-a", "anchorName": "示例主播"])
        let html = "<!DOCTYPE html>\n<html>\n" + String(repeating: "<p>original  HTML &amp; text</p>\n", count: 900) + "</html>\n"
        let payload = "{\n  \"roomId\": \"room-a\",\n  \"page\": 2\n}"
        let response = "{\n  \"z\": \"room-a\",\n  \"a\": [1, 2]\n}"
        var entry = PluginConsoleEntry(tag: "fixture.plugin", method: "getPlayArgs", status: .success, pluginVersion: "1.2.3", diagnosticSessionID: sessionID, operationID: operation)
        entry.requestBody = payload
        entry.responseBody = response
        entry.httpRecords = [PluginConsoleHTTPRecord(
            url: "https://example.invalid/room?room=room-a&page=2&token=private",
            method: "POST",
            headers: ["Content-Type": "application/json", "Cookie": "credential=private"],
            body: payload,
            bodyKind: .utf8,
            bodyByteCount: payload.utf8.count,
            statusCode: 200,
            responseHeaders: ["Content-Type": "text/html; charset=utf-8"],
            responseBody: html,
            responseBodyKind: .utf8,
            responseBodyByteCount: html.utf8.count,
            association: .exact
        )]
        fixture.entries = [entry]
        service.stopRecording()
        let report = try #require(service.lastReport)
        #expect(report.entries[0].httpRecords[0].responseBody == html)
        #expect(report.entries[0].responseBody == response)
        #expect(report.entries[0].requestBody == payload)
        #expect(service.reportText.contains(html))
        #expect(service.reportText.contains(response))
        #expect(service.reportText.contains("房间 ID：room-a"))
        #expect(service.reportText.contains("fixture.plugin @ 1.2.3"))
        #expect(service.reportText.contains("room=room-a&page=2"))
        #expect(!service.reportText.contains("private"))
        let restored = SupportDiagnosticsService(storageDirectory: directory, entriesProvider: { [] }, sessionSetter: { _ in })
        let exported = try String(contentsOf: restored.exportReport(), encoding: .utf8)
        #expect(exported.contains(html))
        #expect(exported.contains(response))
        #expect(restored.lastReport?.environment != nil)
    }

    @Test("schema one report still restores without invented environment or log classification")
    @MainActor
    func oldReportRestores() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = SupportDiagnosticsService(storageDirectory: directory, entriesProvider: { [] }, sessionSetter: { _ in })
        service.makeReportForError(title: "错误快照", message: "fixture failure", detail: nil)
        await service.errorSnapshotTask?.value
        let url = directory.appendingPathComponent("latest.json")
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object["schemaVersion"] = 1
        object.removeValue(forKey: "environment")
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        let restored = SupportDiagnosticsService(storageDirectory: directory, entriesProvider: { [] }, sessionSetter: { _ in })
        #expect(restored.errorMessage == nil)
        #expect(restored.lastReport?.schemaVersion == 1)
        #expect(restored.lastReport?.environment == nil)
        #expect(restored.reportText.contains("此报告未采集设备型号"))
    }

    @Test("an old delayed stop cannot stop a new session, and export has explicit no-report failure")
    @MainActor
    func oldStopDoesNotEndNewSession() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Fixture()
        let service = SupportDiagnosticsService(
            storageDirectory: directory,
            entriesProvider: { fixture.entries },
            sessionSetter: { fixture.recordedSessionIDs.append($0) }
        )

        #expect(throws: SupportDiagnosticsError.self) {
            try service.exportReport()
        }

        service.startRecording()
        let firstSession = try #require(fixture.recordedSessionIDs.last ?? nil)
        service.stopRecording(sessionID: firstSession)
        service.startRecording()
        let secondSession = try #require(fixture.recordedSessionIDs.last ?? nil)
        service.stopRecording(sessionID: firstSession)
        #expect(service.isRecording)
        #expect(fixture.recordedSessionIDs.last == secondSession)
        service.stopRecording(sessionID: secondSession)

        let exportURL = try service.exportReport()
        #expect(FileManager.default.fileExists(atPath: exportURL.path))
        #expect(try String(contentsOf: exportURL, encoding: .utf8).contains("支持诊断报告"))
        service.updateDescription("新的用户补充")
        #expect(!FileManager.default.fileExists(atPath: exportURL.path))
        _ = try service.exportReport()
        service.discardReport()
        #expect(service.lastReport == nil)
        #expect(!FileManager.default.fileExists(atPath: exportURL.path))
    }

    @Test("error snapshot makes absent platform responses explicit")
    @MainActor
    func errorSnapshotStatesCoverage() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = SupportDiagnosticsService(
            storageDirectory: directory,
            entriesProvider: { [] },
            sessionSetter: { _ in }
        )
        service.makeReportForError(title: "播放失败", message: "token=private", detail: "https://example.invalid/?session=private")
        let report = try #require(service.lastReport)
        #expect(report.entries.isEmpty)
        #expect(report.limitations.joined().contains("未采集"))
        #expect(!service.reportText.contains("private"))
        let revision = service.currentReportRevision
        let url = try service.exportReport()
        await service.errorSnapshotTask?.value
        #expect(service.currentReportRevision == revision)
        #expect(try String(contentsOf: url, encoding: .utf8) == service.reportText)
        let reloaded = SupportDiagnosticsService(storageDirectory: directory)
        #expect(reloaded.lastReport?.sessionID == report.sessionID)
        #expect(!reloaded.reportText.contains("private"))
    }

    @Test("delayed restore cannot replace a newly started recording or publish an old read error",
          arguments: [false, true])
    @MainActor
    func asyncRestoreObservesGeneration(corrupt: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let seed = SupportDiagnosticsService(storageDirectory: directory, entriesProvider: { [] }, sessionSetter: { _ in })
        seed.startRecording()
        seed.stopRecording()
        let previous = try #require(seed.lastReport)
        if corrupt { try Data("not-json".utf8).write(to: directory.appendingPathComponent("latest.json")) }

        let reader = SupportDiagnosticsService(storageDirectory: directory, restoreAsynchronously: true)
        #expect(reader.lastReport == nil)
        #expect(reader.errorMessage == nil)
        let read = try #require(reader.restoreTask)
        await read.value
        #expect(reader.lastReport?.sessionID == (corrupt ? nil : previous.sessionID))
        #expect((reader.errorMessage != nil) == corrupt)

        let fixture = Fixture()
        let service = SupportDiagnosticsService(
            storageDirectory: directory, entriesProvider: { [] },
            sessionSetter: { fixture.recordedSessionIDs.append($0) }, restoreAsynchronously: true
        )
        let restore = try #require(service.restoreTask)
        service.startRecording()
        let current = try #require(fixture.recordedSessionIDs.last ?? nil)
        service.recordAction(.openedSettings)
        await restore.value
        #expect(service.isRecording)
        #expect(service.lastReport == nil)
        #expect(service.errorMessage == nil)
        await service.stopRecordingAsync()
        #expect(service.lastReport?.sessionID == current)
        #expect(service.lastReport?.actions.map(\.action) == [.openedSettings])
    }

    @Test("discarding an immediately published error prevents delayed persistence")
    @MainActor
    func discardSupersedesErrorSnapshot() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = SupportDiagnosticsService(storageDirectory: directory)
        service.makeReportForError(title: "错误", message: "fixture failure", detail: nil)
        let write = try #require(service.errorSnapshotTask)
        #expect(service.lastReport != nil)
        service.discardReport()
        await write.value
        #expect(service.lastReport == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("latest.json").path))
    }

    @Test("the five-minute auto-stop path is session guarded and includes a pending failure", .timeLimit(.minutes(1)))
    @MainActor
    func automaticStopIncludesPendingFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Fixture()
        let (stops, continuation) = AsyncStream<Bool>.makeStream()
        defer { continuation.finish() }
        let service = SupportDiagnosticsService(
            storageDirectory: directory,
            entriesProvider: { fixture.onSnapshot?(); return fixture.entries },
            sessionSetter: { sessionID in
                fixture.recordedSessionIDs.append(sessionID)
                if sessionID == nil { continuation.yield(true) }
            },
            automaticStopDelayNanoseconds: 1_000_000
        )
        var didSnapshotAsync = false
        fixture.onSnapshot = {
            didSnapshotAsync = service.isProcessing && !service.isRecording
            fixture.onSnapshot = nil
        }
        service.startRecording()
        let timer = try #require(service.automaticStopTask)
        let sessionID = try #require(fixture.recordedSessionIDs.last ?? nil)
        service.makeReportForError(title: "播放失败", message: "Bearer pending-secret", detail: nil)
        #expect(service.isRecording)
        var iterator = stops.makeAsyncIterator()
        #expect(await iterator.next() == true)
        await timer.value
        #expect(didSnapshotAsync)
        #expect(!service.isProcessing)
        #expect(service.errorMessage == nil)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("latest.json").path))

        let report = try #require(service.lastReport)
        #expect(!service.isRecording)
        #expect(report.sessionID == sessionID)
        #expect(report.failure?.title == "播放失败")
        #expect(!service.reportText.contains("pending-secret"))
        #expect(fixture.recordedSessionIDs.last == .some(nil))
    }

    @Test("a corrupted cache is visible and is never silently replaced during restoration")
    @MainActor
    func corruptCacheReportsRecoveryError() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not-json".utf8).write(to: directory.appendingPathComponent("latest.json"))

        let service = SupportDiagnosticsService(
            storageDirectory: directory,
            entriesProvider: { [] },
            sessionSetter: { _ in }
        )
        #expect(service.lastReport == nil)
        #expect(service.errorMessage?.contains("无法恢复") == true)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("latest.json").path))
    }

    @Test("storage capping keeps the newest failure and a write failure keeps the current preview")
    @MainActor
    func storageCapKeepsNewestFailureAndWriteFailureKeepsPreview() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Fixture()
        let service = SupportDiagnosticsService(
            storageDirectory: directory,
            entriesProvider: { fixture.entries },
            sessionSetter: { fixture.recordedSessionIDs.append($0) }
        )
        service.startRecording()
        let sessionID = try #require(fixture.recordedSessionIDs.last ?? nil)
        fixture.entries = (0..<32).map { index in
            var entry = PluginConsoleEntry(
                tag: "fixture-\(index)", method: "getRooms",
                status: index == 31 ? .error : .success,
                diagnosticSessionID: sessionID
            )
            entry.requestBody = "{\"roomID\":\"room-\(index)\"}"
            entry.responseBody = String(repeating: "x", count: 600_000) + "-\(index)"
            entry.errorMessage = index == 31 ? "latest failure" : nil
            return entry
        }
        service.stopRecording()
        let capped = try #require(service.lastReport)
        #expect(capped.entries.count == 32)
        #expect(capped.entries.contains { $0.pluginID == "fixture-31" && $0.errorMessage == "latest failure" })
        #expect(capped.entries.first?.requestBody == #"{"roomID":"room-0"}"#)
        #expect(capped.limitations.joined().contains("响应正文已缩短"))
        #expect(try Data(contentsOf: directory.appendingPathComponent("latest.json")).count <= 16 * 1_024 * 1_024)

        service.startRecording()
        _ = service.recordAction(.openedHome)
        try FileManager.default.removeItem(at: directory)
        try Data("not-a-directory".utf8).write(to: directory)
        service.stopRecording()
        #expect(service.lastReport != nil)
        #expect(service.errorMessage?.contains("无法保存") == true)
    }

    @Test("JSON redaction preserves unchanged spelling and handles escaped keys and credentials")
    func redactionFastPathsPreserveFormat() throws {
        let ordinary = "{\n  \"items\": [" + String(repeating: #"{"name":"ordinary","number":12},"#, count: 3_000) + #"{"name":"last"}], "url":"https://example.invalid/list?q=one%20two&page=2" }"#
        #expect(SupportDiagnosticSanitizer.body(ordinary) == ordinary)

        let largePrefix = #"{"items":["# + String(repeating: #"{"name":"ordinary"},"#, count: 10_000) + #"{"name":"last"}],"#
        let largeInput = largePrefix + #""t\u006fken":"fixture-secret","url":"https://example.invalid/?room=room-a&page=2","note":"Basic\tfixture-secret","message":"Bearer fixture-secret","header":"Cookie: fixture-secret","plain":"escaped\ntext"}"#
        let largeExpected = largePrefix + #""t\u006fken":"<redacted>","url":"https://example.invalid/?room=room-a&page=2","note":"Basic <redacted>","message":"Bearer <redacted>","header":"Cookie: <redacted>","plain":"escaped\ntext"}"#
        #expect(SupportDiagnosticSanitizer.body(largeInput) == largeExpected)

        let input = #"{"t\u006fken":"fixture-secret","url":"https://example.invalid/?room=room-a&token=fixture-secret","message":"Bearer fixture-secret","cookie":"fixture-secret","plain":"escaped\ntext"}"#
        let result = SupportDiagnosticSanitizer.body(input)
        #expect(!result.contains("fixture-secret"))
        #expect(result.contains(#""t\u006fken":"<redacted>""#))
        #expect(result.contains("room=room-a"))
        #expect(result.contains(#""plain":"escaped\ntext""#))
        #expect(try JSONSerialization.jsonObject(with: Data(result.utf8)) is [String: Any])

        let grapheme = "👨‍👩‍👧‍👦"
        let value = String(repeating: grapheme, count: 100)
        let truncated = SupportDiagnosticSanitizer.body(value, limit: 150)
        let prefix = try #require(truncated.components(separatedBy: "[已截断").first)
        #expect(prefix == String(repeating: grapheme, count: prefix.count))
        #expect(truncated.utf8.count <= 150)
    }

    @Test("async recording, editing and export retain the report on disk and in cache")
    @MainActor
    func asyncRecordingAndExport() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Fixture()
        let service = SupportDiagnosticsService(storageDirectory: directory, entriesProvider: { fixture.entries }, sessionSetter: { fixture.recordedSessionIDs.append($0) })
        service.startRecording()
        let sessionID = try #require(fixture.recordedSessionIDs.last ?? nil)
        var entry = PluginConsoleEntry(tag: "fixture.plugin", method: "getRooms", diagnosticSessionID: sessionID)
        entry.responseBody = #"{"message":"ordinary","token":"fixture-secret"}"#
        fixture.entries = [entry]
        await service.stopRecordingAsync()
        #expect(!service.isRecording)
        #expect(!service.isProcessing)
        #expect(service.lastReport?.sessionID == sessionID)
        #expect(service.errorMessage == nil)
        let restored = SupportDiagnosticsService(storageDirectory: directory, entriesProvider: { [] }, sessionSetter: { _ in })
        #expect(restored.lastReport?.sessionID == sessionID)

        let initial = try #require(await service.preparePreviewAndExport())
        #expect(initial.reportRevision == service.currentReportRevision)
        #expect(initial.fullText == service.reportText)
        #expect(!initial.fullText.contains("fixture-secret"))
        let initialURL = try #require(initial.fileURL)
        #expect(try String(contentsOf: initialURL, encoding: .utf8) == initial.fullText)
        let withoutFile = try #require(await service.preparePreviewAndExport(includeFile: false, maxPreviewBytes: initial.totalByteCount))
        #expect(withoutFile.fileURL == nil)
        #expect(withoutFile.previewText == initial.fullText)
        #expect(!withoutFile.isPreviewTruncated)
        let emptyPreview = try #require(await service.preparePreviewAndExport(includeFile: false, maxPreviewBytes: 0))
        #expect(emptyPreview.previewText.isEmpty)
        #expect(emptyPreview.isPreviewTruncated)
        let negativePreview = try #require(await service.preparePreviewAndExport(includeFile: false, maxPreviewBytes: -1))
        #expect(negativePreview.previewText.isEmpty)
        #expect(negativePreview.isPreviewTruncated)
        await service.updateDescriptionAsync("补充信息 token=fixture-secret")
        #expect(!service.isProcessing)
        #expect(service.lastReport?.userDescription?.contains("fixture-secret") == false)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("support-report.txt").path))
        let synchronousText = service.reportText
        #expect(synchronousText.contains("补充信息"))
        #expect(synchronousText != initial.fullText)
        let updated = try #require(await service.preparePreviewAndExport())
        #expect(updated.reportRevision != initial.reportRevision)
        #expect(updated.fullText.contains("补充信息"))
        #expect(updated.fullText == service.reportText)
        let updatedURL = try #require(updated.fileURL)
        #expect(try String(contentsOf: updatedURL, encoding: .utf8) == updated.fullText)
        let reloaded = SupportDiagnosticsService(storageDirectory: directory, entriesProvider: { [] }, sessionSetter: { _ in })
        #expect(reloaded.lastReport?.userDescription == service.lastReport?.userDescription)
    }

    @Test("a new recording supersedes an async stop before its result is committed")
    @MainActor
    func asyncStopDoesNotOverwriteNewRecording() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Fixture()
        let service = SupportDiagnosticsService(storageDirectory: directory, entriesProvider: {
            let entries = fixture.entries
            fixture.onSnapshot?()
            return entries
        }, sessionSetter: { fixture.recordedSessionIDs.append($0) })
        service.startRecording()
        let oldID = try #require(fixture.recordedSessionIDs.last ?? nil)
        fixture.onSnapshot = {
            fixture.onSnapshot = nil
            #expect(service.isProcessing)
            #expect(!service.isRecording)
            service.startRecording()
            _ = service.recordAction(.openedSettings)
        }
        await service.stopRecordingAsync()
        fixture.onSnapshot = nil
        let newID = try #require(fixture.recordedSessionIDs.last ?? nil)
        #expect(newID != oldID)
        #expect(service.isRecording)
        #expect(service.lastReport?.sessionID != oldID)
        #expect(!service.isProcessing)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("latest.json").path))
        service.stopRecording()
        #expect(service.lastReport?.sessionID == newID)
        #expect(service.lastReport?.actions.map(\.action) == [.openedSettings])
    }

    @Test("async storage failures keep the in-memory report and edited description")
    @MainActor
    func asyncWriteFailureKeepsPreview() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = SupportDiagnosticsService(storageDirectory: directory, entriesProvider: { [] }, sessionSetter: { _ in })
        service.startRecording()
        _ = service.recordAction(.openedHome)
        try FileManager.default.removeItem(at: directory)
        try Data("not-a-directory".utf8).write(to: directory)
        await service.stopRecordingAsync()
        #expect(service.lastReport != nil)
        #expect(service.errorMessage?.contains("无法保存") == true)
        #expect(!service.isProcessing)
        await service.updateDescriptionAsync("仍可预览")
        #expect(service.lastReport?.userDescription == "仍可预览")
        #expect(service.errorMessage?.contains("无法保存") == true)
        let prepared = try #require(await service.preparePreviewAndExport())
        #expect(prepared.fullText.contains("仍可预览"))
        #expect(prepared.fileURL == nil)
        #expect(prepared.exportErrorMessage != nil)
    }

    @Test("cancelled preparation does not publish or write an export")
    @MainActor
    func cancelledPreparationDoesNotWrite() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = SupportDiagnosticsService(storageDirectory: directory, entriesProvider: { [] }, sessionSetter: { _ in })
        service.makeReportForError(title: "错误", message: "fixture", detail: nil)
        let task = Task { @MainActor in await service.preparePreviewAndExport() }
        task.cancel()
        let result = await task.value
        await service.errorSnapshotTask?.value
        #expect(result == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("support-report.txt").path))
    }

    @Test("large single-line JSON stays complete in export while preview is bounded", .timeLimit(.minutes(1)))
    @MainActor
    func largeReportPreviewAndExport() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Fixture()
        let service = SupportDiagnosticsService(storageDirectory: directory, entriesProvider: { fixture.entries }, sessionSetter: { fixture.recordedSessionIDs.append($0) })
        service.startRecording()
        let sessionID = try #require(fixture.recordedSessionIDs.last ?? nil)
        let body = #"{"items":["# + Array(repeating: #"{"name":"ordinary","value":"诊断"}"#, count: 19_000).joined(separator: ",") + #"],"tail":"complete"}"#
        #expect(body.utf8.count < SupportDiagnosticSanitizer.maximumBodyBytes)
        fixture.entries = (0..<2).map { _ in
            var entry = PluginConsoleEntry(tag: "fixture.plugin", method: "getRooms", diagnosticSessionID: sessionID)
            entry.responseBody = body
            return entry
        }
        await service.stopRecordingAsync()
        let prepared = try #require(await service.preparePreviewAndExport(maxPreviewBytes: 96 * 1_024))
        #expect(prepared.totalByteCount > 1_400_000)
        #expect(prepared.isPreviewTruncated)
        #expect(prepared.previewText.utf8.count <= 96 * 1_024)
        #expect(prepared.previewText.hasPrefix("AngelLive 支持诊断报告"))
        #expect(prepared.fullText.hasPrefix(prepared.previewText))
        #expect(prepared.totalByteCount == prepared.fullText.utf8.count)
        #expect(String(data: Data(prepared.previewText.utf8), encoding: .utf8) == prepared.previewText)
        let report = try #require(service.lastReport)
        #expect(report.entries.count == 2)
        #expect(report.entries.allSatisfy { $0.responseBody == body })
        #expect(prepared.fullText.contains(body))
        let fileURL = try #require(prepared.fileURL)
        #expect(try Data(contentsOf: fileURL) == Data(prepared.fullText.utf8))
    }
}
