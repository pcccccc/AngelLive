#if !DEBUG
@testable import AngelLiveCore

extension JSRuntime {
    // The event-driven registration hook is compiled only in Debug. These tests
    // keep promises pending until the caller explicitly releases or cancels them.
    func waitForPendingPromiseCallForTesting(minimumCount: Int = 1) async {
        while await pendingPromiseCallCountForTesting() < minimumCount {
            await Task.yield()
        }
    }
}
#endif
