import Observation

/// The ring measures bytes received. Once the archive has arrived, it stays
/// filled while the installer verifies, extracts, and activates the plugin.
public enum PluginInstallationProgress: Equatable, Sendable {
    case downloading(Double?)
    case verifyingAndExtracting
    case activating

    public var fractionCompleted: Double? {
        switch self {
        case .downloading(let fraction): fraction
        case .verifyingAndExtracting, .activating: 1
        }
    }
}

typealias PluginInstallationProgressHandler = @MainActor @Sendable (PluginInstallationProgress) -> Void

@MainActor
@Observable
final class PluginInstallationProgressStore {
    private(set) var values: [String: PluginInstallationProgress] = [:]

    func report(_ progress: PluginInstallationProgress, for pluginId: String) {
        let next: PluginInstallationProgress
        if case .downloading(let fraction?) = progress {
            let steps = max(0, fraction) * 50
            let nearest = steps.rounded() / 50
            // A value already quantized by the downloader can round just below its original step.
            next = .downloading(fraction >= 1 ? 1 : fraction == nearest ? nearest : steps.rounded(.down) / 50)
        } else {
            next = progress
        }
        let previous = values[pluginId]
        guard previous != next else { return }
        if let previousFraction = previous?.fractionCompleted,
           let nextFraction = next.fractionCompleted,
           nextFraction < previousFraction { return }
        values[pluginId] = next
    }

    func clear(for pluginId: String) {
        values.removeValue(forKey: pluginId)
    }
}
