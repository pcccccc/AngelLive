import Foundation
import os

/// Bundled resources are immutable. Keep decoding failures so the runtime can
/// report a malformed built-in manifest while discovery can skip that record.
enum BuiltInPluginIndex {
    struct Entry: Sendable {
        let url: URL
        let manifest: Result<LiveParsePluginManifest, Error>
    }

    // The lock protects published snapshots only. All filesystem access and
    // decoding happen before publication, never while holding the lock.
    private static let cache = OSAllocatedUnfairLock(initialState: [URL: [Entry]]())

    static func entries(in bundle: Bundle) -> [Entry] {
        let key = bundle.bundleURL
        if let existing = cache.withLock({ $0[key] }) { return existing }
        let entries = scan(bundle.resourceURL)
        return cache.withLock {
            if let existing = $0[key] { return existing }
            $0[key] = entries
            return entries
        }
    }

    private static func scan(_ resourceURL: URL?) -> [Entry] {
        guard let resources = resourceURL?.resolvingSymlinksInPath().standardizedFileURL,
              let children = try? FileManager.default.contentsOfDirectory(
                at: resources, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
              ) else { return [] }
        let manifests: [URL]
        if let root = children.first(where: { $0.lastPathComponent == "Plugins" }) {
            // Preserve folder precedence. Only that subtree may contain nested plugins.
            guard root.resolvingSymlinksInPath().path == root.standardizedFileURL.path,
                  let files = FileManager.default.enumerator(
                    at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
                  ) else { return [] }
            manifests = files.compactMap {
                guard let url = $0 as? URL, url.lastPathComponent == "manifest.json" else { return nil }
                return url
            }
        } else {
            manifests = children.filter {
                let name = $0.lastPathComponent
                return name.hasPrefix("lp_plugin_") && name.hasSuffix("_manifest.json")
            }
        }
        return manifests.compactMap { url in
            // Only real files inside the host may authorize legacy defaults reads.
            guard url.resolvingSymlinksInPath().path == url.standardizedFileURL.path,
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
            return Entry(url: url, manifest: Result { try LiveParsePluginManifest.load(from: url) })
        }
    }
}
