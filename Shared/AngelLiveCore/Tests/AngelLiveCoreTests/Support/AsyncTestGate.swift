/// A one-shot signal. A cancelled waiter deliberately stays suspended until
/// signalled so a test can deliver a late result after cancelling its consumer.
actor AsyncTestSignal {
    private var signalled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !signalled else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func signal() {
        signalled = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }
}

/// The controller observes arrival before allowing the operation to finish.
struct AsyncTestGate: Sendable {
    private let entered = AsyncTestSignal()
    private let released = AsyncTestSignal()

    func wait() async {
        await entered.signal()
        await released.wait()
    }

    func waitUntilEntered() async { await entered.wait() }
    func release() async { await released.signal() }
}
