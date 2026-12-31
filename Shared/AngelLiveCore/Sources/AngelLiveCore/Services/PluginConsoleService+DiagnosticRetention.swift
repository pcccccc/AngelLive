import Foundation

extension PluginConsoleService {
    private static let maxDiagnosticInvocationEntriesPerSession = 200
    private static let maxDiagnosticPlayerLogEntriesPerSession = 50
    private static let maxDiagnosticHighFrequencyEntriesPerSession = 30
    private static let maxDiagnosticHTTPRecordsPerSession = 200
    private static let maxDiagnosticBodyBytesPerSession = 32 * 1_024 * 1_024
    private static let minimumRetainedBodyBytes = 4 * 1_024

    /// Physical slots stay stable during player bursts. Arrival order, including
    /// ties in timestamps, is materialized only for snapshots and priority scans.
    struct DiagnosticBuffer {
        private(set) var entries: [PluginConsoleEntry] = []
        private(set) var bodyBytes = 0
        private var arrival: [UInt64] = []
        private var nextArrival: UInt64 = 0
        private var successes = PlayerSlots()
        private var failures = PlayerSlots()

        private struct PlayerSlots {
            private var slots = Array(repeating: 0, count: maxDiagnosticPlayerLogEntriesPerSession)
            private var head = 0
            private(set) var count = 0

            mutating func append(_ slot: Int) {
                slots[(head + count) % slots.count] = slot
                count += 1
            }

            mutating func removeFirst() -> Int {
                let slot = slots[head]
                head = (head + 1) % slots.count
                count -= 1
                return slot
            }
        }

        func newer(_ lhs: Int, _ rhs: Int) -> Bool { arrival[lhs] > arrival[rhs] }
        var newestFirst: [Int] { entries.indices.sorted(by: newer) }

        subscript(slot: Int) -> PluginConsoleEntry {
            get { entries[slot] }
            _modify {
                let bytes = entryBodyByteCount(entries[slot])
                let player = entries[slot].kind == .playerLog
                let failed = player && isEntryFailure(entries[slot])
                defer {
                    bodyBytes += entryBodyByteCount(entries[slot]) - bytes
                    // A legacy status, exception or HTTP update can change the
                    // priority of an already queued player event.
                    if player, failed != isEntryFailure(entries[slot]) {
                        successes = PlayerSlots()
                        failures = PlayerSlots()
                        for index in newestFirst.reversed() where entries[index].kind == .playerLog {
                            queue(index, failed: isEntryFailure(entries[index]))
                        }
                    }
                }
                yield &entries[slot]
            }
        }

        private mutating func queue(_ slot: Int, failed: Bool) {
            if failed { failures.append(slot) } else { successes.append(slot) }
        }

        /// Returns the omitted player event, which can be the incoming success
        /// when every retained player event is a failure.
        mutating func insert(_ entry: PluginConsoleEntry) -> PluginConsoleEntry? {
            if entries.isEmpty {
                let capacity = maxDiagnosticInvocationEntriesPerSession + maxDiagnosticPlayerLogEntriesPerSession
                    + maxDiagnosticHighFrequencyEntriesPerSession + 1
                entries.reserveCapacity(capacity)
                arrival.reserveCapacity(capacity)
            }
            var slot = entries.count
            if entry.kind == .playerLog {
                let failed = isEntryFailure(entry)
                if successes.count + failures.count == maxDiagnosticPlayerLogEntriesPerSession {
                    if successes.count > 0 {
                        slot = successes.removeFirst()
                    } else if failed {
                        slot = failures.removeFirst()
                    } else {
                        return entry
                    }
                }
                queue(slot, failed: failed)
            }
            var omitted: PluginConsoleEntry?
            if slot == entries.count {
                entries.append(entry)
                arrival.append(nextArrival)
            } else {
                omitted = entries[slot]
                bodyBytes -= entryBodyByteCount(entries[slot])
                entries[slot] = entry
                arrival[slot] = nextArrival
            }
            nextArrival &+= 1
            bodyBytes += entryBodyByteCount(entry)
            return omitted
        }

        mutating func removeNonPlayer(at slot: Int) -> PluginConsoleEntry {
            // The last slot is the same-kind append that caused this eviction.
            // Swapping just those slots leaves both player queues valid.
            entries.swapAt(slot, entries.count - 1)
            arrival.swapAt(slot, arrival.count - 1)
            arrival.removeLast()
            let removed = entries.removeLast()
            bodyBytes -= entryBodyByteCount(removed)
            return removed
        }
    }

    @MainActor
    func recordLateOmittedContent(
        consoleEntryAt index: Int,
        sessionID: UUID,
        httpRecordCount: Int = 0
    ) {
        let omittedBodyBytes = Self.entryBodyByteCount(consoleBuffer[index])
        var summary = omissionSummaries[sessionID] ?? PluginConsoleOmissionSummary()
        summary.httpRecordCount += httpRecordCount
        if omittedBodyBytes > 0 {
            summary.bodyTruncationCount += 1
            summary.bodyOmittedByteCount += omittedBodyBytes
            compactConsoleEntry(id: consoleBuffer[index].id)
        }
        omissionSummaries[sessionID] = summary
    }

    @MainActor
    func enforceDiagnosticEntryLimit(
        kind: PluginConsoleEntryKind,
        sessionID: UUID
    ) {
        let limit: Int
        switch kind {
        case .invocation:
            limit = Self.maxDiagnosticInvocationEntriesPerSession
        case .playerLog:
            return // DiagnosticBuffer enforces the player partition during insertion.
        case .highFrequency:
            limit = Self.maxDiagnosticHighFrequencyEntriesPerSession
        }

        let matchingIndices = diagnosticBuffer.entries.indices.filter {
            diagnosticBuffer[$0].diagnosticSessionID == sessionID
                && diagnosticBuffer[$0].kind == kind
        }
        // insert(_:) adds one record to one partition at a time.
        if matchingIndices.count > limit {
            let removalIndex = diagnosticEntryEvictionIndex(
                kind: kind,
                matchingIndices: matchingIndices.sorted(by: diagnosticBuffer.newer)
            )
            let removed = diagnosticBuffer.removeNonPlayer(at: removalIndex)
            recordDiagnosticOmission(removed)
        }
    }

    @MainActor
    private func diagnosticEntryEvictionIndex(
        kind: PluginConsoleEntryKind,
        matchingIndices: [Int]
    ) -> Int {
        let preferredIndices: ArraySlice<Int>
        if kind == .invocation, matchingIndices.count > 40 {
            // Entries are newest first. Reserve evidence from both ends of the
            // invocation timeline, then evict non-errors from the middle first.
            preferredIndices = matchingIndices.dropFirst(20).dropLast(20)
        } else {
            preferredIndices = matchingIndices[...]
        }
        if let index = preferredIndices.last(where: {
            !Self.isEntryFailure(diagnosticBuffer[$0])
        }) {
            return index
        }
        if let index = matchingIndices.last(where: {
            !Self.isEntryFailure(diagnosticBuffer[$0])
        }) {
            return index
        }
        return preferredIndices.last ?? matchingIndices.last!
    }

    private static func isEntryFailure(_ entry: PluginConsoleEntry) -> Bool {
        entry.status == .error
            || entry.errorMessage != nil
            || entry.exception != nil
            || entry.httpRecords.contains(where: isHTTPError)
    }

    @MainActor
    func enforceDiagnosticHTTPRecordLimit(sessionID: UUID) {
        var recordCount = diagnosticBuffer.entries.lazy
            .filter { $0.diagnosticSessionID == sessionID }
            .reduce(0) { $0 + $1.httpRecords.count }
        while recordCount > Self.maxDiagnosticHTTPRecordsPerSession {
            guard let location = diagnosticHTTPRecordEvictionLocation(sessionID: sessionID) else {
                break
            }
            let removed = diagnosticBuffer[location.entry]
                .httpRecords.remove(at: location.record)
            diagnosticBuffer[location.entry].omittedHTTPRecordCount += 1
            removeConsoleHTTPRecord(id: removed.id)
            var summary = omissionSummaries[sessionID] ?? PluginConsoleOmissionSummary()
            summary.httpRecordCount += 1
            omissionSummaries[sessionID] = summary
            recordCount -= 1
        }
    }

    @MainActor
    private func diagnosticHTTPRecordEvictionLocation(
        sessionID: UUID
    ) -> (entry: Int, record: Int)? {
        struct RecordLocation {
            let entry: Int
            let record: Int
            let value: PluginConsoleHTTPRecord
        }
        var records: [RecordLocation] = []
        for entryIndex in diagnosticBuffer.newestFirst {
            let entry = diagnosticBuffer[entryIndex]
            guard entry.diagnosticSessionID == sessionID else { continue }
            for recordIndex in entry.httpRecords.indices {
                records.append(RecordLocation(
                    entry: entryIndex,
                    record: recordIndex,
                    value: entry.httpRecords[recordIndex]
                ))
            }
        }
        records.sort { $0.value.startedAt < $1.value.startedAt }
        guard !records.isEmpty else { return nil }
        let protectedIDs = Set(
            records.prefix(20).map { $0.value.id }
                + records.suffix(20).map { $0.value.id }
        )
        let middle = records.filter { !protectedIDs.contains($0.value.id) }
        let middleSuccess = middle.first { !Self.isHTTPError($0.value) }
        let anySuccess = records.first { !Self.isHTTPError($0.value) }
        guard let candidate = middleSuccess ?? anySuccess ?? middle.first ?? records.first else {
            return nil
        }
        return (candidate.entry, candidate.record)
    }

    private static func isHTTPError(_ record: PluginConsoleHTTPRecord) -> Bool {
        record.error != nil
            || (record.statusCode.map { !(200...399).contains($0) } ?? false)
    }

    @MainActor
    private func removeConsoleHTTPRecord(id: UUID) {
        for entryIndex in consoleBuffer.indices {
            guard let recordIndex = consoleBuffer[entryIndex].httpRecords.firstIndex(where: {
                $0.id == id
            }) else { continue }
            consoleBuffer[entryIndex].httpRecords.remove(at: recordIndex)
            consoleBuffer[entryIndex].omittedHTTPRecordCount += 1
            return
        }
    }

    private enum DiagnosticBodyLocation {
        case entryRequest(Int)
        case entryResponse(Int)
        case httpRequest(entry: Int, record: Int)
        case httpResponse(entry: Int, record: Int)
    }

    private struct DiagnosticBodyCandidate {
        let priority: Int
        let byteCount: Int
        let location: DiagnosticBodyLocation
    }

    @MainActor
    func enforceDiagnosticBodyLimit(sessionID: UUID) {
        while diagnosticBuffer.bodyBytes > Self.maxDiagnosticBodyBytesPerSession {
            let overage = diagnosticBuffer.bodyBytes - Self.maxDiagnosticBodyBytesPerSession
            guard let candidate = diagnosticBodyCandidates(sessionID: sessionID)
                .filter({ $0.byteCount > Self.minimumRetainedBodyBytes })
                .min(by: { lhs, rhs in
                    lhs.priority == rhs.priority
                        ? lhs.byteCount > rhs.byteCount
                        : lhs.priority < rhs.priority
                }) else { break }
            let byteLimit = max(
                Self.minimumRetainedBodyBytes,
                candidate.byteCount - overage
            )
            let omitted = truncateDiagnosticBody(
                at: candidate.location,
                byteLimit: byteLimit
            )
            guard omitted > 0 else { break }
            var summary = omissionSummaries[sessionID] ?? PluginConsoleOmissionSummary()
            summary.bodyTruncationCount += 1
            summary.bodyOmittedByteCount += omitted
            omissionSummaries[sessionID] = summary
        }
    }

    @MainActor
    private func diagnosticBodyCandidates(
        sessionID: UUID
    ) -> [DiagnosticBodyCandidate] {
        var candidates: [DiagnosticBodyCandidate] = []
        for entryIndex in diagnosticBuffer.newestFirst {
            let entry = diagnosticBuffer[entryIndex]
            guard entry.diagnosticSessionID == sessionID else { continue }
            let nonInvocationPriority = entry.kind == .invocation ? 1 : 0
            if let request = entry.requestBody {
                candidates.append(.init(
                    priority: entry.kind == .invocation ? 2 : nonInvocationPriority,
                    byteCount: request.utf8.count,
                    location: .entryRequest(entryIndex)
                ))
            }
            if let response = entry.responseBody {
                candidates.append(.init(
                    priority: nonInvocationPriority,
                    byteCount: response.utf8.count,
                    location: .entryResponse(entryIndex)
                ))
            }
            for recordIndex in entry.httpRecords.indices {
                let record = entry.httpRecords[recordIndex]
                if let body = record.body {
                    candidates.append(.init(
                        priority: entry.kind == .invocation ? 2 : nonInvocationPriority,
                        byteCount: body.utf8.count,
                        location: .httpRequest(entry: entryIndex, record: recordIndex)
                    ))
                }
                if let response = record.responseBody {
                    candidates.append(.init(
                        priority: nonInvocationPriority,
                        byteCount: response.utf8.count,
                        location: .httpResponse(entry: entryIndex, record: recordIndex)
                    ))
                }
            }
        }
        return candidates
    }

    @MainActor
    private func truncateDiagnosticBody(
        at location: DiagnosticBodyLocation,
        byteLimit: Int
    ) -> Int {
        func truncated(_ text: String) -> (value: String, omitted: Int) {
            // Diagnostic bodies were redacted before insertion. Shrinking the
            // buffer must not rerun the redactor over the retained megabytes.
            let value = SupportDiagnosticSanitizer.truncate(text, limit: byteLimit)
            return (value, max(0, text.utf8.count - value.utf8.count))
        }

        switch location {
        case .entryRequest(let entryIndex):
            guard let text = diagnosticBuffer[entryIndex].requestBody else { return 0 }
            let result = truncated(text)
            diagnosticBuffer[entryIndex].requestBody = result.value
            mirrorEntryBody(
                id: diagnosticBuffer[entryIndex].id,
                requestBody: result.value
            )
            return result.omitted
        case .entryResponse(let entryIndex):
            guard let text = diagnosticBuffer[entryIndex].responseBody else { return 0 }
            let result = truncated(text)
            diagnosticBuffer[entryIndex].responseBody = result.value
            mirrorEntryBody(
                id: diagnosticBuffer[entryIndex].id,
                responseBody: result.value
            )
            return result.omitted
        case .httpRequest(let entryIndex, let recordIndex):
            guard let text = diagnosticBuffer[entryIndex].httpRecords[recordIndex].body else {
                return 0
            }
            let result = truncated(text)
            let recordID = diagnosticBuffer[entryIndex].httpRecords[recordIndex].id
            diagnosticBuffer[entryIndex].httpRecords[recordIndex].body = result.value
            diagnosticBuffer[entryIndex].httpRecords[recordIndex].bodyWasTruncated = true
            mirrorHTTPBody(id: recordID, requestBody: result.value)
            return result.omitted
        case .httpResponse(let entryIndex, let recordIndex):
            guard let text = diagnosticBuffer[entryIndex].httpRecords[recordIndex].responseBody else {
                return 0
            }
            let result = truncated(text)
            let recordID = diagnosticBuffer[entryIndex].httpRecords[recordIndex].id
            diagnosticBuffer[entryIndex].httpRecords[recordIndex].responseBody = result.value
            diagnosticBuffer[entryIndex].httpRecords[recordIndex].responseBodyWasTruncated = true
            mirrorHTTPBody(id: recordID, responseBody: result.value)
            return result.omitted
        }
    }

    @MainActor
    private func mirrorEntryBody(
        id: UUID,
        requestBody: String? = nil,
        responseBody: String? = nil
    ) {
        guard let index = consoleSlots[id] else { return }
        if let requestBody { consoleBuffer[index].requestBody = requestBody }
        if let responseBody { consoleBuffer[index].responseBody = responseBody }
    }

    @MainActor
    private func mirrorHTTPBody(
        id: UUID,
        requestBody: String? = nil,
        responseBody: String? = nil
    ) {
        for entryIndex in consoleBuffer.indices {
            guard let recordIndex = consoleBuffer[entryIndex].httpRecords.firstIndex(where: {
                $0.id == id
            }) else { continue }
            if let requestBody {
                consoleBuffer[entryIndex].httpRecords[recordIndex].body = requestBody
                consoleBuffer[entryIndex].httpRecords[recordIndex].bodyWasTruncated = true
            }
            if let responseBody {
                consoleBuffer[entryIndex].httpRecords[recordIndex].responseBody = responseBody
                consoleBuffer[entryIndex].httpRecords[recordIndex].responseBodyWasTruncated = true
            }
            return
        }
    }

    @MainActor
    func recordDiagnosticOmission(_ entry: PluginConsoleEntry) {
        guard let sessionID = entry.diagnosticSessionID else { return }
        var summary = omissionSummaries[sessionID] ?? PluginConsoleOmissionSummary()
        switch entry.kind {
        case .invocation:
            summary.entryCount += 1
        case .playerLog:
            summary.playerLogEntryCount += 1
        case .highFrequency:
            summary.highFrequencyEntryCount += 1
        }
        let omittedBodyBytes = Self.entryBodyByteCount(entry)
        if omittedBodyBytes > 0 {
            summary.bodyTruncationCount += 1
            summary.bodyOmittedByteCount += omittedBodyBytes
            compactConsoleEntry(id: entry.id)
        }
        summary.httpRecordCount += entry.httpRecords.count
        omissionSummaries[sessionID] = summary
    }

    private static func entryBodyByteCount(_ entry: PluginConsoleEntry) -> Int {
        (entry.requestBody?.utf8.count ?? 0)
            + (entry.responseBody?.utf8.count ?? 0)
            + entry.httpRecords.reduce(0) { total, record in
                total
                    + (record.body?.utf8.count ?? 0)
                    + (record.responseBody?.utf8.count ?? 0)
            }
    }

    @MainActor
    private func compactConsoleEntry(id: UUID) {
        guard let index = consoleSlots[id] else { return }
        consoleBuffer[index].requestBody = nil
        consoleBuffer[index].responseBody = nil
        for recordIndex in consoleBuffer[index].httpRecords.indices {
            consoleBuffer[index].httpRecords[recordIndex].body = nil
            consoleBuffer[index].httpRecords[recordIndex].bodyWasTruncated = true
            consoleBuffer[index].httpRecords[recordIndex].responseBody = nil
            consoleBuffer[index].httpRecords[recordIndex].responseBodyWasTruncated = true
        }
    }
}
