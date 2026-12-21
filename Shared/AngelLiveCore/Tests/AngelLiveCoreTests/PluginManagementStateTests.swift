import Foundation
import Testing
@testable import AngelLiveCore

@MainActor
private final class ControlledSleep {
    private var sleepers: [CheckedContinuation<Void, Never>] = []
    private var entered: CheckedContinuation<Void, Never>?
    private var returned: CheckedContinuation<Void, Never>?
    private(set) var durations: [Duration] = []

    func sleep(_ duration: Duration) async {
        durations.append(duration)
        await withCheckedContinuation { continuation in
            sleepers.append(continuation)
            entered?.resume()
            entered = nil
        }
        returned?.resume()
        returned = nil
    }

    func waitForCount(_ count: Int) async {
        while durations.count < count {
            await withCheckedContinuation { entered = $0 }
        }
    }

    func releaseFirst() async {
        await withCheckedContinuation { continuation in
            returned = continuation
            sleepers.removeFirst().resume()
        }
    }
}

@MainActor
@Suite("Deferred plugin uninstall")
struct PluginDeferredUninstallTests {
    @Test("an async replacement and a manual flush share the same removal", .timeLimit(.minutes(1)))
    func asynchronousReplacement() async {
        let clock = ControlledSleep()
        let disk = ControlledSleep()
        var removed: [String] = []
        let state = PluginDeferredUninstall(
            delay: .seconds(6),
            uninstallAsync: { id in
                await disk.sleep(.zero)
                removed.append(id)
            },
            sleep: { await clock.sleep($0) }
        )
        #expect(await state.stageUninstallAsync(pluginId: "source-a"))
        await clock.waitForCount(1)
        let deadline = state.pendingUninstallDeadline
        #expect(await state.stageUninstallAsync(pluginId: "source-a"))
        #expect(!state.commitPendingUninstall())
        #expect(!state.stageUninstall(pluginId: "source-b"))
        #expect(state.pendingUninstallDeadline == deadline)
        let replacement = Task { await state.stageUninstallAsync(pluginId: "source-b") }
        await disk.waitForCount(1)
        #expect(state.pendingUninstallPluginId == "source-a")
        #expect(state.pendingUninstallDeadline == nil)
        #expect(clock.durations == [.seconds(6)])
        let release = Task { await disk.releaseFirst() }
        #expect(await state.commitPendingUninstallAsync())
        await release.value
        #expect(await replacement.value)
        await clock.waitForCount(2)
        await clock.releaseFirst()
        #expect(clock.durations == [.seconds(6), .seconds(6)])
        #expect(state.pendingUninstallPluginId == "source-b")
        #expect(state.pendingUninstallDeadline != nil)
        #expect(removed == ["source-a"])
        await clock.releaseFirst()
        await disk.waitForCount(2)
        await disk.releaseFirst()
        #expect(await state.commitPendingUninstallAsync())
        #expect(state.pendingUninstallPluginId == nil)
        #expect(removed == ["source-a", "source-b"])
    }

    @Test("a replacement that became busy during the prior removal is rejected", .timeLimit(.minutes(1)))
    func rechecksEligibilityAfterAwait() async {
        let clock = ControlledSleep()
        let disk = ControlledSleep()
        let state = PluginDeferredUninstall(
            canUninstall: { id in id == "source-a" || disk.durations.isEmpty },
            uninstallAsync: { _ in await disk.sleep(.zero) },
            sleep: { await clock.sleep($0) }
        )
        #expect(await state.stageUninstallAsync(pluginId: "source-a"))
        await clock.waitForCount(1)
        let replacement = Task { await state.stageUninstallAsync(pluginId: "source-b") }
        await disk.waitForCount(1)
        await disk.releaseFirst()
        #expect(await !replacement.value)
        await clock.releaseFirst()
        #expect(state.pendingUninstallPluginId == nil)
        #expect(clock.durations == [.seconds(5)])
    }

    @Test("a failed asynchronous commit stops replacement without calling the synchronous path")
    func asynchronousReplacementFailure() async {
        let clock = ControlledSleep()
        var attempts: [String] = []
        let state = PluginDeferredUninstall(
            canUninstall: { _ in true },
            uninstall: { _ in Issue.record("Unexpected synchronous removal"); return true },
            uninstallAsync: { attempts.append($0); return false },
            sleep: { await clock.sleep($0) }
        )
        #expect(await state.stageUninstallAsync(pluginId: "source-a"))
        await clock.waitForCount(1)
        #expect(await !state.stageUninstallAsync(pluginId: "source-b"))
        await clock.releaseFirst()
        #expect(attempts == ["source-a"])
        #expect(state.pendingUninstallPluginId == nil)
    }

    @Test("timer awaits the asynchronous uninstall before clearing the pending ID", .timeLimit(.minutes(1)))
    func asynchronousDelayedCommit() async {
        let clock = ControlledSleep()
        let disk = ControlledSleep()
        var removed: [String] = []
        let state = PluginDeferredUninstall(
            canUninstall: { _ in true },
            uninstall: { _ in Issue.record("Unexpected synchronous removal"); return false },
            uninstallAsync: { id in
                await disk.sleep(.zero)
                removed.append(id)
                return true
            },
            sleep: { await clock.sleep($0) }
        )
        #expect(state.stageUninstall(pluginId: "source-a"))
        await clock.waitForCount(1)
        await clock.releaseFirst()
        await disk.waitForCount(1)
        #expect(state.pendingUninstallPluginId == "source-a")
        #expect(!state.stageUninstall(pluginId: "source-b"))
        #expect(!state.commitPendingUninstall())
        await disk.releaseFirst()
        #expect(await state.commitPendingUninstallAsync())
        #expect(state.pendingUninstallPluginId == nil)
        #expect(removed == ["source-a"])
    }

    @Test("commits only when the delay completes")
    func delayedCommit() async {
        let clock = ControlledSleep()
        var removed: [String] = []
        let state = PluginDeferredUninstall(canUninstall: { _ in true }, uninstall: { removed.append($0); return true }, sleep: { await clock.sleep($0) })
        #expect(state.stageUninstall(pluginId: "source-a"))
        await clock.waitForCount(1)
        #expect(clock.durations == [.seconds(5)])
        #expect(removed.isEmpty)
        #expect(state.pendingUninstallPluginId == "source-a")
        #expect(state.pendingUninstallDeadline != nil)
        await clock.releaseFirst()
        #expect(removed == ["source-a"])
        #expect(state.pendingUninstallPluginId == nil)
        #expect(state.pendingUninstallDeadline == nil)
    }

    @Test("undo cancels without removing")
    func undo() async {
        let clock = ControlledSleep()
        var removed: [String] = []
        let state = PluginDeferredUninstall(canUninstall: { _ in true }, uninstall: { removed.append($0); return true }, sleep: { await clock.sleep($0) })
        #expect(state.stageUninstall(pluginId: "source-a"))
        await clock.waitForCount(1)
        state.undoPendingUninstall()
        await clock.releaseFirst()
        #expect(removed.isEmpty)
        #expect(state.pendingUninstallPluginId == nil)
        #expect(state.pendingUninstallDeadline == nil)
    }

    @Test("a new intent commits the old one and ignores its resumed timer")
    func replacePending() async {
        let clock = ControlledSleep()
        var removed: [String] = []
        let state = PluginDeferredUninstall(canUninstall: { _ in true }, uninstall: { removed.append($0); return true }, sleep: { await clock.sleep($0) })
        #expect(state.stageUninstall(pluginId: "source-a"))
        await clock.waitForCount(1)
        let deadline = state.pendingUninstallDeadline
        #expect(state.stageUninstall(pluginId: "source-a"))
        #expect(state.pendingUninstallDeadline == deadline)
        #expect(clock.durations.count == 1)
        #expect(state.stageUninstall(pluginId: "source-b"))
        #expect(removed == ["source-a"])
        await clock.waitForCount(2)
        await clock.releaseFirst()
        #expect(removed == ["source-a"])
        #expect(state.pendingUninstallPluginId == "source-b")
        await clock.releaseFirst()
        #expect(removed == ["source-a", "source-b"])
    }

    @Test("busy plugins are rejected without disturbing a pending intent")
    func busyRejected() async {
        let clock = ControlledSleep()
        var removed: [String] = []
        let state = PluginDeferredUninstall(canUninstall: { $0 != "source-b" }, uninstall: { removed.append($0); return true }, sleep: { await clock.sleep($0) })
        #expect(state.stageUninstall(pluginId: "source-a"))
        await clock.waitForCount(1)
        #expect(!state.stageUninstall(pluginId: "source-b"))
        #expect(state.pendingUninstallPluginId == "source-a")
        #expect(removed.isEmpty)
        state.undoPendingUninstall()
        await clock.releaseFirst()
    }

    @Test("uninstalled plugins are rejected")
    func missingRejected() {
        var removed: [String] = []
        let installed: Set<String> = ["source-a"]
        let state = PluginDeferredUninstall(canUninstall: { installed.contains($0) }, uninstall: { removed.append($0); return true })
        #expect(!state.stageUninstall(pluginId: "source-b"))
        #expect(state.pendingUninstallPluginId == nil)
        #expect(state.pendingUninstallDeadline == nil)
        #expect(removed.isEmpty)
    }

    @Test("failed removal clears intent and permits another attempt")
    func failedRemoval() async {
        let clock = ControlledSleep()
        var attempts = 0
        let state = PluginDeferredUninstall(canUninstall: { _ in true }, uninstall: { _ in attempts += 1; return false }, sleep: { await clock.sleep($0) })
        #expect(state.stageUninstall(pluginId: "source-a"))
        await clock.waitForCount(1)
        #expect(!state.commitPendingUninstall())
        #expect(state.pendingUninstallPluginId == nil)
        #expect(state.pendingUninstallDeadline == nil)
        #expect(state.commitPendingUninstall())
        #expect(state.stageUninstall(pluginId: "source-a"))
        await clock.waitForCount(2)
        await clock.releaseFirst()
        #expect(attempts == 1)
        #expect(state.pendingUninstallPluginId == "source-a")
        state.undoPendingUninstall()
        await clock.releaseFirst()
    }

    @Test("manual commit cancels the timer without a duplicate removal")
    func manualCommit() async {
        let clock = ControlledSleep()
        var removed: [String] = []
        let state = PluginDeferredUninstall(canUninstall: { _ in true }, uninstall: { removed.append($0); return true }, sleep: { await clock.sleep($0) })
        #expect(state.stageUninstall(pluginId: "source-a"))
        await clock.waitForCount(1)
        #expect(state.commitPendingUninstall())
        await clock.releaseFirst()
        #expect(removed == ["source-a"])
        #expect(state.pendingUninstallPluginId == nil)
    }
}

@Suite("Plugin management presentation precedence")
struct PluginManagementPresentationStateTests {
    @Test("manifest capabilities distinguish supported, unavailable and unknown entries")
    func manifestCapabilities() {
        let manifest = Data(#"""
        {"capabilities":{
          "categories":"available",
          "rooms":{"status":"partial","reason":"limited"},
          "playback":"unavailable",
          "search":"unknown",
          "unknownFeature":"available"
        }}
        """#.utf8)
        #expect(PlatformCapability.declaredFeatures(from: manifest) == [.categories, .rooms])
        #expect(PlatformCapability.declaredFeatures(from: Data(#"{"capabilities":{"rooms":"unavailable"}}"#.utf8)) == [])
        #expect(PlatformCapability.declaredFeatures(from: Data(#"{"capabilities":{"rooms":"unknown"}}"#.utf8)) == nil)
        #expect(PlatformCapability.declaredFeatures(from: Data(#"{"capabilities":{}}"#.utf8)) == nil)
        #expect(PlatformCapability.declaredFeatures(from: Data(#"{"apiVersion":1}"#.utf8)) == nil)
    }

    @Test("summary prioritizes running, failure, updates, checking and verification")
    func summary() {
        func resolve(_ running: Bool, _ failed: Bool, _ count: Int, _ checking: Bool, _ current: Bool) -> PluginManagementSummaryState {
            .resolve(isRunning: running, hasFailures: failed, updateCount: count, isChecking: checking, isVerifiedCurrent: current)
        }
        #expect(resolve(true, true, 2, true, true) == .running)
        #expect(resolve(false, true, 2, true, true) == .failed)
        #expect(resolve(false, false, 2, true, true) == .updates(2))
        #expect(resolve(false, false, 0, true, true) == .checking)
        #expect(resolve(false, false, 0, false, true) == .current)
        #expect(resolve(false, false, 0, false, false) == .unchecked)
    }

    @Test("source failures leave known updates and in-progress checks visible")
    func summaryWithSourceFailures() {
        func resolve(running: Bool = false, taskFailed: Bool = false, updates: Int = 0, checking: Bool = false) -> PluginManagementSummaryState {
            .resolve(isRunning: running, hasTaskFailures: taskFailed, updateCount: updates,
                     isChecking: checking, hasSourceFailures: true, isVerifiedCurrent: false)
        }
        #expect(resolve(updates: 1) == .updates(1))
        #expect(resolve(updates: 2, checking: true) == .updates(2))
        #expect(resolve(checking: true) == .checking)
        #expect(resolve() == .failed)
        #expect(resolve(taskFailed: true, updates: 1, checking: true) == .failed)
        #expect(resolve(running: true, taskFailed: true, updates: 1, checking: true) == .running)
    }

    @Test("installed header offers a single update when the summary retries another operation")
    func installedHeaderOffersSingleUpdate() {
        let updateIDs = ["fixture.plugin"]
        #expect(PluginManagementSummaryState.failed.showsInstalledHeaderUpdateAll(
            searchIsEmpty: true, isChecking: false, updateIDs: updateIDs, retryUpdateIDs: []
        ))
        #expect(!PluginManagementSummaryState.updates(1).showsInstalledHeaderUpdateAll(
            searchIsEmpty: true, isChecking: false, updateIDs: updateIDs, retryUpdateIDs: []
        ))
    }

    @Test("only retry coverage of all pending updates suppresses the header action")
    func installedHeaderChecksRetryCoverage() {
        let updateIDs = ["fixture.plugin", "fixture.plugin-b"]
        let failed = PluginManagementSummaryState.failed
        #expect(failed.showsInstalledHeaderUpdateAll(
            searchIsEmpty: true, isChecking: false, updateIDs: updateIDs, retryUpdateIDs: ["fixture.plugin"]
        ))
        #expect(!failed.showsInstalledHeaderUpdateAll(
            searchIsEmpty: true, isChecking: false, updateIDs: updateIDs,
            retryUpdateIDs: ["fixture.plugin-b", "fixture.plugin-c", "fixture.plugin"]
        ))
    }

    @Test("installed header hides the action while searching, running, checking or without pending updates")
    func installedHeaderHidesUnavailableAction() {
        let updateIDs = ["fixture.plugin"]
        let failed = PluginManagementSummaryState.failed
        #expect(!failed.showsInstalledHeaderUpdateAll(
            searchIsEmpty: false, isChecking: false, updateIDs: updateIDs, retryUpdateIDs: []
        ))
        #expect(!PluginManagementSummaryState.running.showsInstalledHeaderUpdateAll(
            searchIsEmpty: true, isChecking: false, updateIDs: updateIDs, retryUpdateIDs: []
        ))
        #expect(!failed.showsInstalledHeaderUpdateAll(
            searchIsEmpty: true, isChecking: true, updateIDs: updateIDs, retryUpdateIDs: []
        ))
        #expect(!failed.showsInstalledHeaderUpdateAll(
            searchIsEmpty: true, isChecking: false, updateIDs: [], retryUpdateIDs: []
        ))
    }

    @Test("row prioritizes waiting, progress, failure, success and catalog action")
    func row() {
        func resolve(_ action: RemotePluginCatalogActionState, _ waiting: Bool = false, _ success: Bool = false) -> PluginManagementRowPhase {
            .resolve(actionState: action, isWaiting: waiting, isSuccessful: success)
        }
        #expect(resolve(.installing, true, true) == .queued)
        #expect(resolve(.updating, false, true) == .progress)
        #expect(resolve(.failed("error"), false, true) == .failed("error"))
        #expect(resolve(.update, false, true) == .success)
        #expect(resolve(.install) == .install)
        #expect(resolve(.update) == .update)
        #expect(resolve(.installed) == .idle)
    }

    @Test("isVerifiedCurrent completes once active sources are healthy even when local plugins are absent from feeds")
    @MainActor
    func verifiedCurrentIgnoresUntrackedLocalPlugins() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }

        let sourceA = root.appendingPathComponent("source-a.json")
        let sourceB = root.appendingPathComponent("source-b.json")
        let item = LiveParseRemotePluginItem(
            pluginId: "fixture.plugin", version: "1.0.0",
            zipURL: "https://source-a.example.invalid/a.zip", sha256: String(repeating: "a", count: 64)
        )
        try JSONEncoder().encode(LiveParseRemotePluginIndex(apiVersion: 1, generatedAt: nil, plugins: [item]))
            .write(to: sourceA, options: .atomic)
        try JSONEncoder().encode(LiveParseRemotePluginIndex(apiVersion: 1, generatedAt: nil, plugins: []))
            .write(to: sourceB, options: .atomic)

        defaults.set([sourceA.absoluteString, sourceB.absoluteString], forKey: "AngelLive.PluginSource.URLs")
        let storage = try LiveParsePluginStorage(baseDirectory: root.appendingPathComponent("store"))
        let runtime = LiveParsePluginManager(storage: storage, session: URLSession(configuration: .ephemeral))
        defer { runtime.session.invalidateAndCancel() }
        let manager = PluginSourceManager(pluginManager: runtime, defaults: defaults, syncSourceChanges: false)

        let installed = ["fixture.plugin", "fixture.local-orphan"]
        // Before fetching, sources are .unknown -> not verified current.
        #expect(!manager.isVerifiedCurrent(installedPluginIds: installed))
        #expect(!manager.isVerifiedCurrent(installedPluginIds: []))

        await manager.fetchAllSourceIndexes()
        // Both subscribed sources are .healthy; local orphan plugin must not lock status in .unchecked.
        #expect(manager.isVerifiedCurrent(installedPluginIds: installed))
        #expect(manager.isVerifiedCurrent(installedPluginIds: installed, scopeSourceURLs: [sourceB.absoluteString]))
        #expect(!manager.isVerifiedCurrent(installedPluginIds: [], scopeSourceURLs: [sourceA.absoluteString]))
        #expect(!manager.isVerifiedCurrent(installedPluginIds: installed, scopeSourceURLs: []))

        // If one source fails, verification for all sources is no longer current, while healthy scoped source still is.
        try FileManager.default.removeItem(at: sourceB)
        await manager.fetchAllSourceIndexes()
        #expect(!manager.isVerifiedCurrent(installedPluginIds: installed))
        #expect(manager.isVerifiedCurrent(installedPluginIds: installed, scopeSourceURLs: [sourceA.absoluteString]))
    }
}
