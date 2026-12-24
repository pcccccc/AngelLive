import os.lock

/// Registered by a host only after its image loading pipeline is wired.
/// Core alone cannot promise the capability because embedders may not wire the pipeline.
public enum LiveParseHostImageCapabilities {
    private static let registry = LiveParseHostImageCapabilityRegistry()

    public static func enableImageLoadingV1() {
        registry.enableImageLoadingV1()
    }

    public static var imageLoadingVersion: Int {
        registry.imageLoadingVersion
    }
}

/// A synchronous JS bridge reads while host startup may register on another thread.
/// All mutable state is inside this lock; registration only enables capabilities. Keeping
/// the registry independently constructible also isolates tests from global startup.
struct LiveParseHostImageCapabilityRegistry: Sendable {
    private struct State {
        var imageLoadingVersion = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func enableImageLoadingV1() {
        state.withLock { $0.imageLoadingVersion = 1 }
    }

    var imageLoadingVersion: Int {
        state.withLock { $0.imageLoadingVersion }
    }
}
