import Foundation
import Observation

/// Coordinates manual refresh triggers shared between toolbar buttons, keyboard
/// shortcuts (⌘R), and SwiftUI `.refreshable` pull/trackpad gestures.
///
/// The actual refresh work runs in an unstructured `@MainActor` task owned by
/// the coordinator so that:
/// - Concurrent triggers (e.g. `.refreshable` + ⌘R or toolbar click) coalesce
///   onto the single in-flight request without firing duplicate network calls.
/// - Transient SwiftUI `.refreshable` task cancellations triggered by view
///   redraws do not abort the active refresh or dismiss the refresh indicator
///   prematurely.
/// - Observable `isRefreshing` stays synchronized across all triggers.
@MainActor
@Observable
public final class ManualRefreshCoordinator {
    public private(set) var isRefreshing = false

    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0

    public init() {}

    isolated deinit {
        activeTask?.cancel()
    }

    /// Starts a manual refresh if idle, or returns the already running task.
    @discardableResult
    public func trigger(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        if let activeTask {
            return activeTask
        }
        generation &+= 1
        let currentGeneration = generation
        isRefreshing = true
        let task = Task { @MainActor [weak self] in
            defer {
                if let self, self.generation == currentGeneration {
                    self.activeTask = nil
                    self.isRefreshing = false
                }
            }
            await operation()
        }
        activeTask = task
        return task
    }

    /// Starts or joins the current manual refresh and awaits its completion.
    public func refresh(_ operation: @escaping @MainActor () async -> Void) async {
        await trigger(operation).value
    }

    /// Cancels any active manual refresh and resets state immediately.
    public func cancel() {
        generation &+= 1
        activeTask?.cancel()
        activeTask = nil
        isRefreshing = false
    }
}
