import Foundation
import Testing
@testable import AngelLiveCore

@Suite @MainActor
struct PluginSilentStartupUpdaterTests {
    @Test(arguments: ["unchecked", "no-plugins", "no-sources", "busy", "busy-after-refresh", "ineligible"])
    func silentChecksRespectAvailabilityAndManagementState(_ reason: String) async {
        let fixture = Fixture()
        switch reason {
        case "unchecked": fixture.hasCheckedAvailability = false
        case "no-plugins": fixture.hasAvailablePlugins = false
        case "no-sources": fixture.sourceURLs = []
        case "busy": fixture.isManagementBusy = true
        case "busy-after-refresh": fixture.busyAfterRefresh = true
        default: fixture.eligible = []
        }
        await fixture.run()
        #expect(fixture.updateRequests.isEmpty)
        #expect(fixture.events.isEmpty)
        #expect(fixture.checks == (["busy-after-refresh", "ineligible"].contains(reason) ? 1 : 0))
    }

    @Test(arguments: [true, false])
    func cancellationDuringDelayOrRefreshSkipsInstallation(duringDelay: Bool) async {
        let fixture = Fixture()
        fixture.cancelDuringRefresh = !duringDelay
        let task = Task {
            await fixture.run {
                if duringDelay { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await task.value
        #expect(fixture.checks == (duringDelay ? 0 : 1))
        #expect(fixture.updateRequests.isEmpty)
        #expect(fixture.events.isEmpty)
    }

    @Test
    func partialSuccessRefreshesOnlyUpdatedPluginsAndRetainsFailures() async {
        let fixture = Fixture()
        fixture.failed = ["source-b"]
        await fixture.run()
        #expect(fixture.updateRequests == [["source-a", "source-b"]])
        #expect(fixture.consentFlags == [false])
        #expect(fixture.refreshed == [["source-a"]])
        #expect(fixture.events == ["start-2", "refresh", "success-1"])
        #expect(fixture.updateBatch.failedPluginIds == ["source-b"])
    }

    @Test(arguments: [true, false])
    func aHostCallbackCanCancelOrStartManagementBeforeInstallation(cancel: Bool) async {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        let task = Task {
            await PluginSilentStartupUpdater.run(
                availability: fixture, manager: fixture, waitForStartup: {},
                defaults: fixture.defaults,
                onStart: { _ in
                    if cancel {
                        withUnsafeCurrentTask { $0?.cancel() }
                    } else {
                        fixture.isManagementBusy = true
                    }
                }
            )
        }
        await task.value
        #expect(fixture.checks == 1)
        #expect(fixture.updateRequests.isEmpty)
    }

    @Test(arguments: [true, false])
    func successfulBatchesClearResultsEvenIfCancelledAfterInstall(cancelAfterCommit: Bool) async {
        let fixture = Fixture()
        let task = Task {
            fixture.cancelAfterCommit = cancelAfterCommit
            await fixture.run()
        }
        await task.value
        #expect(fixture.updateBatch.pluginIds.isEmpty)
        #expect(fixture.refreshed == [["source-a", "source-b"]])
        let expected = cancelAfterCommit ? ["start-2", "refresh"] : ["start-2", "refresh", "success-2"]
        #expect(fixture.events == expected)
    }

    @Test
    func completeFailureReportsWithoutRefreshing() async {
        let fixture = Fixture()
        fixture.failed = fixture.eligible
        await fixture.run()
        #expect(fixture.refreshed.isEmpty)
        #expect(fixture.events == ["start-2", "failure"])
        #expect(fixture.updateBatch.failedPluginIds == ["source-a", "source-b"])
    }

    @Test
    func persistent24HourCooldownSkipsRepeatStartupCheckUntilElapsed() async {
        let fixture = Fixture()
        defer { fixture.cleanUp() }
        var currentDate = Date(timeIntervalSince1970: 1_800_000_000)

        await fixture.run(now: { currentDate })
        #expect(fixture.checks == 1)

        // Within 24 hours: skip completely across launches sharing the same defaults.
        currentDate.addTimeInterval(86_399)
        await fixture.run(now: { currentDate })
        #expect(fixture.checks == 1)

        // At 24 hours: runs again.
        currentDate.addTimeInterval(1)
        await fixture.run(now: { currentDate })
        #expect(fixture.checks == 2)
    }

    @MainActor
    private final class Fixture: StartupPluginAvailability, StartupPluginManager {
        let suiteName = "PluginSilentStartupUpdaterTests.\(UUID().uuidString)"
        let defaults: UserDefaults
        var hasCheckedAvailability = true
        var hasAvailablePlugins = true
        var installedPluginIds = ["source-a", "fixture.plugin", "source-b"]
        var sourceURLs = ["https://example.invalid/index"]
        var isManagementBusy = false
        var busyAfterRefresh = false
        var cancelDuringRefresh = false
        var cancelAfterCommit = false
        var eligible: Set<String> = ["source-a", "source-b"]
        var failed: Set<String> = []
        var checks = 0
        var updateRequests: [[String]] = []
        var consentFlags: [Bool] = []
        var refreshed: [[String]] = []
        var events: [String] = []
        let updateBatch = PluginUpdateBatch()

        init() {
            self.defaults = UserDefaults(suiteName: suiteName)!
        }

        deinit {
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: suiteName)
        }

        func refreshAvailableUpdates(force: Bool) async {
            checks += 1
            isManagementBusy = busyAfterRefresh
            if cancelDuringRefresh { withUnsafeCurrentTask { $0?.cancel() } }
        }

        func canAttemptSilentUpdate(for pluginId: String) -> Bool { eligible.contains(pluginId) }

        func updateAllPlugins(pluginIds: [String], allowInteractiveConsent: Bool) async -> Int {
            updateRequests.append(pluginIds)
            consentFlags.append(allowInteractiveConsent)
            let count = await updateBatch.run(pluginIds: pluginIds) { [failed] id in
                failed.contains(id) ? .failed("fixture") : .updated
            }
            if cancelAfterCommit { withUnsafeCurrentTask { $0?.cancel() } }
            return count
        }

        func refreshAfterPluginUpdates(updatedPluginIds: [String]) async {
            refreshed.append(updatedPluginIds)
        }

        func run(
            wait: @MainActor () async throws -> Void = {},
            now: @escaping @MainActor () -> Date = Date.init
        ) async {
            await PluginSilentStartupUpdater.run(
                availability: self, manager: self, waitForStartup: wait,
                defaults: defaults, now: now,
                onStart: { self.events.append("start-\($0)") },
                onRefresh: { self.events.append("refresh") },
                onSuccess: { self.events.append("success-\($0)") },
                onFailure: { self.events.append("failure") }
            )
        }
    }
}
