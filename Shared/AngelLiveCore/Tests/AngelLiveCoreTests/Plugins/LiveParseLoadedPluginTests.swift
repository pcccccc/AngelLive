import Foundation
import Testing

@testable import AngelLiveCore

@Suite("Loaded plugin initialization")
struct LiveParseLoadedPluginTests {
    @Test("concurrent loads evaluate each script once")
    func concurrentLoadsEvaluateEachScriptOnce() async throws {
        let fixture = try LoadedPluginFixture(preloadScript: """
            const fixturePreloadDeclaration = 1;
            globalThis.fixturePreloadCount = (globalThis.fixturePreloadCount || 0) + 1;
            """)
        defer { fixture.remove() }
        let gate = AsyncTestGate()
        let starts = AsyncStream<Void>.makeStream()
        var startIterator = starts.stream.makeAsyncIterator()

        let loads = Task {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<20 {
                    group.addTask {
                        try await fixture.plugin.loadReportingStart(to: starts.continuation, gate: gate)
                    }
                }
                try await group.waitForAll()
            }
        }
        for _ in 0..<20 { await startIterator.next() }
        await gate.waitUntilEntered()
        await gate.release()

        try await loads.value

        let counts = try await fixture.loadCounts()
        #expect(counts == [1, 1])
    }

    @Test("loads after initialization are no-ops")
    func laterLoadsAreNoOps() async throws {
        let fixture = try LoadedPluginFixture()
        defer { fixture.remove() }

        try await fixture.plugin.load()
        try await fixture.plugin.load()

        let counts = try await fixture.loadCounts()
        #expect(counts == [1, 1])
    }

    @Test("failed initialization can be retried")
    func failedInitializationCanRetry() async throws {
        let fixture = try LoadedPluginFixture(createPreload: false)
        defer { fixture.remove() }

        await #expect(throws: LiveParsePluginError.self) {
            try await fixture.plugin.load()
        }
        try fixture.writePreload("globalThis.fixturePreloadCount = 1;")

        try await fixture.plugin.load()
        let counts = try await fixture.loadCounts()
        #expect(counts == [1, 1])
    }

    @Test("all waiters see the same missing entry and the next load retries both scripts")
    func failedConcurrentLoadsCanRetry() async throws {
        let fixture = try LoadedPluginFixture(createEntry: false)
        defer { fixture.remove() }
        let gate = AsyncTestGate()
        let starts = AsyncStream<Void>.makeStream()
        var iterator = starts.stream.makeAsyncIterator()
        let waiters = (0..<2).map { _ in
            Task { try await fixture.plugin.loadReportingStart(to: starts.continuation, gate: gate) }
        }
        for _ in waiters { await iterator.next() }
        await gate.waitUntilEntered()
        await gate.release()

        for waiter in waiters {
            do {
                try await waiter.value
                Issue.record("Loading succeeded without the entry script")
            } catch LiveParsePluginError.missingEntryFile(let name) {
                #expect(name == "index.js")
            }
        }
        try fixture.writeEntry()
        try await fixture.plugin.load()
        #expect(try await fixture.loadCounts() == [2, 1])
    }

    @Test("cancelling one waiter does not cancel shared initialization")
    func cancelledWaiterDoesNotCancelSharedInitialization() async throws {
        let fixture = try LoadedPluginFixture(preloadScript: """
            globalThis.fixturePreloadCount = (globalThis.fixturePreloadCount || 0) + 1;
            """)
        defer { fixture.remove() }
        let gate = AsyncTestGate()
        let starts = AsyncStream<Void>.makeStream()
        var startIterator = starts.stream.makeAsyncIterator()

        let cancelledWaiter = Task {
            try await fixture.plugin.loadReportingStart(to: starts.continuation, gate: gate)
        }
        await startIterator.next()
        await gate.waitUntilEntered()
        let survivingWaiter = Task {
            try await fixture.plugin.loadReportingStart(to: starts.continuation, gate: gate)
        }
        await startIterator.next()
        cancelledWaiter.cancel()
        await gate.release()

        try await survivingWaiter.value
        _ = try? await cancelledWaiter.value
        let counts = try await fixture.loadCounts()
        #expect(counts == [1, 1])
    }
}

private extension LiveParseLoadedPlugin {
    func loadReportingStart(to starts: AsyncStream<Void>.Continuation, gate: AsyncTestGate) async throws {
        // Yield while isolated to the loader, then enter load without leaving
        // this actor. The test can hold entry script evaluation until all calls enter.
        starts.yield(())
        try await load(afterPreload: { await gate.wait() })
    }
}

private struct LoadedPluginFixture {
    let root: URL
    let plugin: LiveParseLoadedPlugin
    private let preloadURL: URL

    init(
        preloadScript: String = "globalThis.fixturePreloadCount = (globalThis.fixturePreloadCount || 0) + 1;",
        createPreload: Bool = true,
        createEntry: Bool = true
    ) throws {
        let root = try makeTemporaryDirectory()
        self.root = root
        preloadURL = root.appendingPathComponent("preload.js")
        if createPreload {
            try Data(preloadScript.utf8).write(to: preloadURL)
        }
        let manifest = TestFixture.pluginManifest(preloadScripts: ["preload.js"])
        plugin = LiveParseLoadedPlugin(
            manifest: manifest,
            rootDirectory: root,
            location: .sandbox,
            runtime: JSRuntime(pluginId: manifest.pluginId)
        )
        if createEntry { try writeEntry() }
    }

    func writeEntry() throws {
        try Data("""
            globalThis.fixtureEntryCount = (globalThis.fixtureEntryCount || 0) + 1;
            globalThis.LiveParsePlugin = {
              apiVersion: 1,
              loadCounts() {
                return [globalThis.fixturePreloadCount || 0, globalThis.fixtureEntryCount || 0];
              }
            };
            """.utf8).write(to: root.appendingPathComponent("index.js"))
    }

    func writePreload(_ script: String) throws {
        try Data(script.utf8).write(to: preloadURL)
    }

    func loadCounts() async throws -> [Int] {
        let value = try await plugin.runtime.callPluginFunction(name: "loadCounts")
        return (value as? [NSNumber])?.map(\.intValue) ?? []
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}
