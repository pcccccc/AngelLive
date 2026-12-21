import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Room source session")
@MainActor
struct RoomSourceSessionTests {
    private func room(_ id: String, type: LiveType = "fixture.plugin") -> LiveModel {
        LiveModel(userName: "", roomTitle: id, roomCover: "", userHeadImg: "", liveType: type,
                  liveState: nil, userId: id, roomId: id, liveWatchedCount: nil)
    }

    private func args(_ id: String, lock: LivePlaybackAuthLimit? = nil) -> [LiveQualityModel] {
        let type: LiveType = "fixture.plugin"
        func quality(_ title: String, _ hints: LivePlaybackHints? = nil) -> LiveQualityDetail {
            LiveQualityDetail(roomId: id, title: title, qn: 0, url: "file:///\(id)/\(title)",
                              liveCodeType: .flv, liveType: type, playbackHints: hints)
        }
        return [LiveQualityModel(cdn: "source-a", qualitys: [
            quality("quality-a"), quality("quality-b", lock.map { LivePlaybackHints(authLimit: $0) })
        ])]
    }

    @Test("Initial load and refresh preserve a selected quality")
    func loadAndRefresh() async {
        let source = room("room-a")
        let session = RoomSourceSession(room: source, configuration: .init(defaultPlaybackQuality: .highest),
                                        resolvePlayArgs: { _ in self.args("room-a") })
        await session.beginInitialLoad()?.value
        #expect(session.currentRoom == source)
        #expect(session.currentQualityIndex == 0)
        #expect(session.currentPlayURL?.lastPathComponent == "quality-a")
        #expect(session.beginInitialLoad() == nil)
        await session.selectQuality(cdnIndex: 0, qualityIndex: 1)?.value
        let fence = session.callbackFence
        await session.refreshCurrentRoom()?.value
        #expect(session.currentQualityIndex == 1)
        #expect(session.currentPlayURL?.lastPathComponent == "quality-b")
        #expect(!session.accepts(fence))
    }

    @Test("Reopening the same URL calls the host and fences old callbacks")
    func sameURLReopen() async {
        var assigned: [(URL, RoomSourceSession.LiveReconnectPolicy)] = []
        let session = RoomSourceSession(room: room("room-a"),
            configuration: .init(liveReconnectPolicy: .applicationManaged, defaultPlaybackQuality: .highest,
                                 onSourceAssigned: { _, url, policy in assigned.append((url, policy)) }),
            resolvePlayArgs: { _ in self.args("room-a") })
        await session.beginInitialLoad()?.value
        let oldFence = session.callbackFence
        await session.refreshCurrentRoom()?.value
        #expect(assigned.count == 2)
        #expect(assigned.first?.0 == assigned.last?.0)
        #expect(assigned.allSatisfy { $0.1 == .applicationManaged })
        session.reportPlaybackFailure(FixtureError.failed, for: oldFence)
        #expect(session.playbackError == nil)
        session.reportPlaybackFailure(FixtureError.failed, for: session.callbackFence)
        #expect(session.playbackError != nil)
    }

    @Test("Selecting another line changes only the selection generation")
    func selectionGeneration() async {
        var values = args("room-a")
        var second = values[0]
        second.cdn = "source-b"
        values.append(second)
        let session = RoomSourceSession(room: room("room-a"), configuration: .init(defaultPlaybackQuality: .highest),
                                        resolvePlayArgs: { _ in values })
        await session.beginInitialLoad()?.value
        let request = session.requestGeneration, selection = session.selectionGeneration
        let fence = session.callbackFence
        await session.selectQuality(cdnIndex: 1, qualityIndex: 1)?.value
        #expect(session.currentCDNIndex == 1 && session.currentQualityIndex == 1)
        #expect(session.requestGeneration == request && session.selectionGeneration != selection)
        #expect(!session.accepts(fence))
    }

    @Test("Switch preserves or clears the old media until the new room resolves", arguments: [false, true])
    func switchPolicy(immediate: Bool) async throws {
        let gate = Gate()
        let a = room("room-a"), b = room("room-b")
        let session = RoomSourceSession(
            room: a, configuration: .init(clearsMediaImmediatelyOnSwitch: immediate, defaultPlaybackQuality: .highest),
            resolvePlayArgs: { requested in
                if requested == b { await gate.wait() }
                return self.args(requested.roomId)
            }
        )
        await session.beginInitialLoad()?.value
        let oldFence = session.callbackFence
        let task = try #require(session.switchRoom(b))
        await gate.waitUntilEntered()
        #expect(session.currentRoom == (immediate ? b : a))
        #expect((session.currentPlayURL == nil) == immediate)
        #expect(!session.accepts(oldFence))
        gate.release()
        await task.value
        #expect(session.currentRoom == b)
        #expect(session.currentPlayURL?.path.contains("room-b") == true)
    }

    @Test("Cancelled late results cannot replace the committed room")
    func staleResult() async throws {
        let gate = Gate()
        let a = room("room-a"), b = room("room-b"), c = room("room-c")
        let session = RoomSourceSession(room: a, configuration: .init(defaultPlaybackQuality: .highest),
            resolvePlayArgs: { requested in
                if requested == b { await gate.wait() }
                return self.args(requested.roomId)
            })
        await session.beginInitialLoad()?.value
        let stale = try #require(session.switchRoom(b))
        await gate.waitUntilEntered()
        let staleFence = session.callbackFence
        await session.switchRoom(c)?.value
        gate.release()
        await stale.value
        #expect(session.currentRoom == c)
        #expect(session.currentPlayURL?.path.contains("room-c") == true)
        #expect(!session.accepts(staleFence))
        session.reportPlaybackFailure(FixtureError.failed, for: staleFence)
        #expect(session.playbackError == nil)
    }

    @Test("Locked or invalid selections keep the current media and fence")
    func lockedSelection() async {
        let session = RoomSourceSession(room: room("room-a"), configuration: .init(defaultPlaybackQuality: .highest),
            resolvePlayArgs: { _ in self.args("room-a", lock: .init(reason: LivePlaybackAuthLimitReason.membershipRequired, message: "locked")) })
        await session.beginInitialLoad()?.value
        let fence = session.callbackFence
        let url = session.currentPlayURL
        #expect(session.selectQuality(cdnIndex: 0, qualityIndex: 1) == nil)
        #expect(session.lockedQualityNotice == "locked")
        #expect(session.selectQuality(cdnIndex: 5, qualityIndex: 0) == nil)
        #expect(session.accepts(fence))
        #expect(session.currentPlayURL == url)
    }

    @Test("Login-locked quality requests authentication without changing the source")
    func loginLockedSelection() async {
        let type: LiveType = "fixture.plugin"
        let platform = LiveParseJSPlatform(pluginId: "fixture.plugin", liveTypes: [type])
        let session = RoomSourceSession(room: room("room-a"), configuration: .init(defaultPlaybackQuality: .highest),
            platformForLiveType: { _ in platform },
            resolvePlayArgs: { _ in self.args("room-a", lock: .init(reason: LivePlaybackAuthLimitReason.loginRequired, message: "login")) })
        await session.beginInitialLoad()?.value
        let fence = session.callbackFence
        let url = session.currentPlayURL
        session.selectQuality(cdnIndex: 0, qualityIndex: 1)
        #expect(session.authenticationRecovery?.pluginIDs == ["fixture.plugin"])
        #expect(session.accepts(fence))
        #expect(session.currentPlayURL == url)
    }

    @Test("Authentication failure exposes the plugin recovery request")
    func authenticationFailure() async {
        let session = RoomSourceSession(room: room("room-a"), configuration: .init(defaultPlaybackQuality: .highest),
            resolvePlayArgs: { _ in throw PluginAuthenticationRequiredError(pluginIDs: ["fixture.plugin"]) })
        await session.beginInitialLoad()?.value
        #expect(session.authenticationRecovery?.pluginIDs == ["fixture.plugin"])
        #expect(session.currentPlayURL == nil)
    }

    @Test("A quality prepared after a newer selection cannot overwrite it")
    func stalePreparedQuality() async throws {
        let gate = Gate()
        var values = args("room-a")
        values[0].qualitys[1].playbackHints = LivePlaybackHints(selectionBehavior: .refreshOnSelect)
        let session = RoomSourceSession(room: room("room-a"), configuration: .init(defaultPlaybackQuality: .highest),
            resolvePlayArgs: { _ in values }, prepareQuality: { _, _, quality in
                await gate.wait()
                return quality
            })
        await session.beginInitialLoad()?.value
        let stale = try #require(session.selectQuality(cdnIndex: 0, qualityIndex: 1))
        await gate.waitUntilEntered()
        await session.selectQuality(cdnIndex: 0, qualityIndex: 0)?.value
        gate.release()
        await stale.value
        #expect(session.currentQualityIndex == 0)
        #expect(session.currentPlayURL?.lastPathComponent == "quality-a")
    }

    @Test("Manual retry clears terminal error and keeps the preferred quality")
    func manualRetry() async throws {
        let gate = Gate()
        var count = 0
        let session = RoomSourceSession(room: room("room-a"), configuration: .init(defaultPlaybackQuality: .highest),
            resolvePlayArgs: { _ in
                count += 1
                if count == 2 { await gate.wait() }
                return self.args("room-a")
            })
        await session.beginInitialLoad()?.value
        await session.selectQuality(cdnIndex: 0, qualityIndex: 1)?.value
        session.reportPlaybackFailure(FixtureError.failed, for: session.callbackFence)
        #expect(session.playbackError != nil)
        let retry = try #require(session.beginManualRetry())
        await gate.waitUntilEntered()
        #expect(session.playbackError == nil)
        #expect(session.currentPlayURL == nil)
        gate.release()
        await retry.value
        #expect(session.currentQualityIndex == 1)
        #expect(session.currentPlayURL?.lastPathComponent == "quality-b")
    }

    @Test("A failed manual retry does not discard the selected quality for the next retry")
    func repeatedManualRetry() async {
        var calls = 0
        let session = RoomSourceSession(room: room("room-a"), configuration: .init(defaultPlaybackQuality: .highest),
            resolvePlayArgs: { _ in
                calls += 1
                if calls == 2 { throw FixtureError.failed }
                return self.args("room-a")
            })
        await session.beginInitialLoad()?.value
        await session.selectQuality(cdnIndex: 0, qualityIndex: 1)?.value
        await session.beginManualRetry()?.value
        #expect(session.playbackError != nil)
        await session.beginManualRetry()?.value
        #expect(session.playbackError == nil)
        #expect(session.currentQualityIndex == 1)
        #expect(session.currentPlayURL?.lastPathComponent == "quality-b")
    }

    @Test("Automatic refresh preserves recovery budget and manual retry rearms it")
    func recoveryBudget() async {
        let coordinator = PlaybackRecoveryCoordinator(
            config: RecoveryConfig(startupTimeout: 2, stallMonitoringEnabled: false),
            actions: RecoveryActions(refreshSameURL: {}, switchCDN: {}, reloadPlayArgs: {}, reportFailed: { _ in }),
            sample: { nil }
        )
        let session = RoomSourceSession(room: room("room-a"), configuration: .init(defaultPlaybackQuality: .highest),
            recoveryCoordinator: coordinator, resolvePlayArgs: { _ in self.args("room-a") })
        await session.beginInitialLoad()?.value
        coordinator.finished(error: FixtureError.failed)
        #expect(coordinator.phase == .recovering(action: .reloadPlayArgs, attempt: 1, max: 3))
        await session.refreshCurrentRoom()?.value
        #expect(coordinator.phase == .recovering(action: .reloadPlayArgs, attempt: 1, max: 3))
        let stalled = PlaybackSample(bytesRead: 0, playhead: 0, buffered: 0, isPlaying: false)
        for _ in 0..<3 { coordinator.advance(.tick(sample: stalled, delta: 2)) }
        if case .failed = coordinator.phase {} else { Issue.record("Recovery budget should be exhausted") }
        await session.beginManualRetry()?.value
        #expect(coordinator.phase == .healthy)
        coordinator.finished(error: FixtureError.failed)
        #expect(coordinator.phase == .recovering(action: .reloadPlayArgs, attempt: 1, max: 3))
    }

    @Test("Retry clears ended state and invalidates both generations")
    func retryEndedRoom() async {
        let session = RoomSourceSession(room: room("room-a"), configuration: .init(defaultPlaybackQuality: .highest),
                                        resolvePlayArgs: { _ in self.args("room-a") })
        await session.beginInitialLoad()?.value
        session.reportPlaybackFailure(LiveParsePluginError.standardized(.init(code: .notLive, message: "ended")),
                                      for: session.callbackFence)
        #expect(session.isLiveEnded)
        let request = session.requestGeneration, selection = session.selectionGeneration
        let retry = session.beginManualRetry()
        #expect(!session.isLiveEnded && session.playbackError == nil)
        #expect(session.requestGeneration != request && session.selectionGeneration != selection)
        await retry?.value
        #expect(session.currentPlayURL != nil)
    }

    @Test("Cancelling or tearing down rejects a late completion", arguments: [false, true])
    func cancelOrTeardown(teardown: Bool) async throws {
        let gate = Gate()
        let session = RoomSourceSession(room: room("room-a"), configuration: .init(defaultPlaybackQuality: .highest),
            resolvePlayArgs: { _ in await gate.wait(); return self.args("room-a") })
        let task = try #require(session.beginInitialLoad())
        await gate.waitUntilEntered()
        let fence = session.callbackFence
        if teardown { session.teardown() } else { session.cancelActiveRequests() }
        gate.release()
        await task.value
        #expect(!session.accepts(fence))
        #expect(!session.isLoading && session.currentPlayURL == nil && session.playbackError == nil)
        if teardown { #expect(session.beginInitialLoad() == nil) }
    }

    @Test("Applying resolved choices clamps indices and rejects an empty list")
    func applyResolvedChoices() async {
        let session = RoomSourceSession(room: room("room-a"), configuration: .init(defaultPlaybackQuality: .highest))
        await session.applyResolvedPlayArgs(args("room-a"), preferredSelection: (cdn: 9, quality: 9))?.value
        #expect(session.currentCDNIndex == 0 && session.currentQualityIndex == 1)
        #expect(session.currentPlayURL?.lastPathComponent == "quality-b")
        session.applyResolvedPlayArgs([])
        #expect(session.playbackError != nil)
    }

    @Test("A failed smooth switch retains the committed room and source")
    func failedSmoothSwitch() async {
        let a = room("room-a"), b = room("room-b")
        var failures = 0
        let session = RoomSourceSession(room: a,
            configuration: .init(defaultPlaybackQuality: .highest, onSourceFailure: { _, _ in failures += 1 }),
            resolvePlayArgs: { requested in
                if requested == b { throw FixtureError.failed }
                return self.args(requested.roomId)
            })
        await session.beginInitialLoad()?.value
        let oldURL = session.currentPlayURL
        await session.switchRoom(b)?.value
        #expect(session.currentRoom == a && session.currentPlayURL == oldURL)
        #expect(session.playbackError == nil && failures == 1)
    }

    @Test("Direct stream playback is marked once per room visit")
    func playbackMarking() async {
        var marked: [String] = []
        let a = room("room-a", type: DirectStreamPlatformIdentity.liveType)
        let b = room("room-b", type: DirectStreamPlatformIdentity.liveType)
        let session = RoomSourceSession(room: a, configuration: .init(defaultPlaybackQuality: .highest),
            resolvePlayArgs: { self.args($0.roomId) }, markPlaybackStarted: { marked.append($0) })
        await session.markPlaybackStartedIfNeeded()
        #expect(marked.isEmpty)
        await session.beginInitialLoad()?.value
        await session.markPlaybackStartedIfNeeded()
        await session.refreshCurrentRoom()?.value
        await session.markPlaybackStartedIfNeeded()
        await session.switchRoom(b)?.value
        await session.markPlaybackStartedIfNeeded()
        #expect(marked == ["room-a", "room-b"])
    }
}

private enum FixtureError: Error { case failed }

@MainActor
private final class Gate {
    private var entered = false
    private var enteredWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func wait() async {
        entered = true
        enteredWaiter?.resume()
        enteredWaiter = nil
        await withCheckedContinuation { releaseWaiter = $0 }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { enteredWaiter = $0 }
    }

    func release() {
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}
