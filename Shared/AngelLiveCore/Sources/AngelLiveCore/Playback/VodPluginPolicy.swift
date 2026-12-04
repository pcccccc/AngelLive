import Foundation

public enum VodProtocol {
    public static let currentSchema = 1
    static let entryPoints: Set<String> = ["getVodWorks", "getVodDetail", "getVodPlayback"]
}

public enum VodPluginPolicy {
    public static func declaresVodContent(_ manifest: LiveParsePluginManifest) -> Bool {
        manifest.hostBehavior?.contentKind == "vod"
    }

    public static func isLongVideoSupported(_ manifest: LiveParsePluginManifest) -> Bool {
        guard let behavior = manifest.hostBehavior, behavior.contentKind == "longVideo" else { return false }
        return behavior.episodeSelection == nil || behavior.episodeSelection == "qualityList"
    }

    public static func isSupported(pluginId: String) -> Bool {
        guard let plugin = try? LiveParsePlugins.shared.resolveManifest(pluginId: pluginId) else { return false }
        return isSupported(plugin)
    }

    public static func isSupported(_ resolved: LiveParseResolvedManifest) -> Bool {
        status(manifest: resolved.manifest, manifestURL: resolved.manifestURL).isSupported
    }

    public static func isSupported(_ plugin: LiveParseLoadedPlugin) -> Bool {
        status(manifest: plugin.manifest, manifestURL: plugin.manifestURL).isSupported
    }

    static func status(manifest: LiveParsePluginManifest, manifestURL: URL?) -> FeatureStatus {
        guard declaresVodContent(manifest), manifest.hostBehavior?.episodeSelection == nil,
              (manifest.hostBehavior?.vodSchema ?? 1) == VodProtocol.currentSchema else { return .unavailable }
        return PlatformCapability.selectedStatus(.vod, manifestURL: manifestURL)
    }
}
