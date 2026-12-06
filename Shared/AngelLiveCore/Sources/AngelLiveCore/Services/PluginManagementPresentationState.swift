/// Platform-independent precedence for the single management summary surface.
public enum PluginManagementSummaryState: Equatable, Sendable {
    case running
    case failed
    case updates(Int)
    case checking
    case current
    case unchecked

    public static func resolve(
        isRunning: Bool,
        hasFailures: Bool,
        updateCount: Int,
        isChecking: Bool,
        isVerifiedCurrent: Bool
    ) -> Self {
        resolve(
            isRunning: isRunning, hasTaskFailures: hasFailures, updateCount: updateCount,
            isChecking: isChecking, hasSourceFailures: false, isVerifiedCurrent: isVerifiedCurrent
        )
    }

    public static func resolve(
        isRunning: Bool,
        hasTaskFailures: Bool,
        updateCount: Int,
        isChecking: Bool,
        hasSourceFailures: Bool,
        isVerifiedCurrent: Bool
    ) -> Self {
        if isRunning { return .running }
        if hasTaskFailures { return .failed }
        if updateCount > 0 { return .updates(updateCount) }
        if isChecking { return .checking }
        if hasSourceFailures { return .failed }
        return isVerifiedCurrent ? .current : .unchecked
    }

    /// Uses the update IDs that the status card's Retry action actually submits.
    public func showsInstalledHeaderUpdateAll(
        searchIsEmpty: Bool,
        isChecking: Bool,
        updateIDs: [String],
        retryUpdateIDs: [String]
    ) -> Bool {
        guard searchIsEmpty, self != .running, !isChecking, !updateIDs.isEmpty else { return false }
        if self == .updates(updateIDs.count) { return false }
        return self != .failed || !Set(updateIDs).isSubset(of: retryUpdateIDs)
    }
}

/// Resolves ongoing work before stale catalog information or past results.
public enum PluginManagementRowPhase: Equatable, Sendable {
    case idle
    case install
    case update
    case queued
    case progress
    case success
    case failed(String)

    public static func resolve(
        actionState: RemotePluginCatalogActionState,
        isWaiting: Bool,
        isSuccessful: Bool
    ) -> Self {
        if isWaiting { return .queued }
        switch actionState {
        case .installing, .updating: return .progress
        case .failed(let message): return .failed(message)
        case .install, .update, .installed: break
        }
        if isSuccessful { return .success }
        switch actionState {
        case .install: return .install
        case .update: return .update
        case .installed: return .idle
        case .installing, .updating, .failed: return .idle
        }
    }
}
