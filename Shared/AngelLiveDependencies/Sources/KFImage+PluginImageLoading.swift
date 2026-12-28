import AngelLiveCore
import Foundation
import Kingfisher

/// Unified Kingfisher source and options builder for plugin-declared `hostBehavior.imageLoading`.
/// Works identically across SwiftUI (`KFImage`/`KFAnimatedImage`), UIKit (`.kf.setImage`),
/// `KingfisherManager.retrieveImage`, and `ImagePrefetcher(sources:)`.
public enum PluginImageLoading {
    public static func cacheKey(
        for url: URL,
        baseCacheKey: String? = nil,
        policy: ResolvedPluginImageLoadingPolicy?
    ) -> String {
        let base = baseCacheKey ?? url.cacheKey
        guard let rule = policy?.matchingRule(for: url) else {
            return base
        }
        return "\(rule.cacheKeyFingerprint).\(base)"
    }

    public static func cacheKey(
        for url: URL,
        baseCacheKey: String? = nil,
        liveType: LiveType?
    ) -> String {
        cacheKey(
            for: url,
            baseCacheKey: baseCacheKey,
            policy: liveType.flatMap(PlatformHostBehavior.imageLoadingPolicy(for:))
        )
    }

    public static func cacheKey(
        for url: URL,
        baseCacheKey: String? = nil,
        pluginId: String?
    ) -> String {
        cacheKey(
            for: url,
            baseCacheKey: baseCacheKey,
            policy: pluginId.flatMap(PlatformHostBehavior.imageLoadingPolicy(forPluginId:))
        )
    }

    public static func source(
        for url: URL?,
        baseCacheKey: String? = nil,
        policy: ResolvedPluginImageLoadingPolicy?
    ) -> Source? {
        guard let url else { return nil }
        #if DEBUG
        if let file = PosterDemoPage.localArtwork(for: url) {
            return .provider(LocalFileImageDataProvider(fileURL: file))
        }
        #endif
        let resolvedKey = cacheKey(for: url, baseCacheKey: baseCacheKey, policy: policy)
        return .network(KF.ImageResource(downloadURL: url, cacheKey: resolvedKey))
    }

    public static func source(
        for url: URL?,
        baseCacheKey: String? = nil,
        liveType: LiveType?
    ) -> Source? {
        source(
            for: url,
            baseCacheKey: baseCacheKey,
            policy: liveType.flatMap(PlatformHostBehavior.imageLoadingPolicy(for:))
        )
    }

    public static func source(
        for url: URL?,
        baseCacheKey: String? = nil,
        pluginId: String?
    ) -> Source? {
        source(
            for: url,
            baseCacheKey: baseCacheKey,
            policy: pluginId.flatMap(PlatformHostBehavior.imageLoadingPolicy(forPluginId:))
        )
    }

    public static func options(
        for policy: ResolvedPluginImageLoadingPolicy?,
        downloaderPool: PluginImageDownloaderPool = .shared
    ) -> KingfisherOptionsInfo {
        guard let policy, !policy.isEmpty else { return [] }
        return [
            .downloader(downloaderPool.downloader(for: policy)),
            .requestModifier(PluginImageRequestModifier(policy: policy)),
            .redirectHandler(PluginImageRedirectHandler(policy: policy))
        ]
    }

    public static func options(
        for liveType: LiveType?,
        downloaderPool: PluginImageDownloaderPool = .shared
    ) -> KingfisherOptionsInfo {
        options(
            for: liveType.flatMap(PlatformHostBehavior.imageLoadingPolicy(for:)),
            downloaderPool: downloaderPool
        )
    }

    public static func options(
        forPluginId pluginId: String?,
        downloaderPool: PluginImageDownloaderPool = .shared
    ) -> KingfisherOptionsInfo {
        options(
            for: pluginId.flatMap(PlatformHostBehavior.imageLoadingPolicy(forPluginId:)),
            downloaderPool: downloaderPool
        )
    }

    /// Groups URLs by policy fingerprint so `ImagePrefetcher(sources:options:)` runs each group
    /// with its matching isolated downloader, headers, redirect handler, and cache keys.
    public static func prefetchGroups(
        _ items: [(url: URL, liveType: LiveType?, baseCacheKey: String?)],
        downloaderPool: PluginImageDownloaderPool = .shared
    ) -> [(sources: [Source], options: KingfisherOptionsInfo)] {
        struct Bucket {
            let policy: ResolvedPluginImageLoadingPolicy?
            var sources: [Source]
        }

        var buckets: [String: Bucket] = [:]
        var order: [String] = []

        for item in items {
            let policy = item.liveType.flatMap(PlatformHostBehavior.imageLoadingPolicy(for:))
            guard let source = source(for: item.url, baseCacheKey: item.baseCacheKey, policy: policy) else {
                continue
            }
            let bucketKey = policy?.fingerprint ?? ""
            if buckets[bucketKey] == nil {
                buckets[bucketKey] = Bucket(policy: policy, sources: [])
                order.append(bucketKey)
            }
            buckets[bucketKey]?.sources.append(source)
        }

        return order.compactMap { key in
            guard let bucket = buckets[key], !bucket.sources.isEmpty else { return nil }
            return (bucket.sources, options(for: bucket.policy, downloaderPool: downloaderPool))
        }
    }
}

public extension KFImageProtocol {
    static func pluginURL(
        _ url: URL?,
        cacheKey: String? = nil,
        liveType: LiveType?,
        downloaderPool: PluginImageDownloaderPool = .shared
    ) -> Self {
        let policy = liveType.flatMap(PlatformHostBehavior.imageLoadingPolicy(for:))
        return pluginURL(url, cacheKey: cacheKey, policy: policy, downloaderPool: downloaderPool)
    }

    static func pluginURL(
        _ url: URL?,
        cacheKey: String? = nil,
        pluginId: String?,
        downloaderPool: PluginImageDownloaderPool = .shared
    ) -> Self {
        let policy = pluginId.flatMap(PlatformHostBehavior.imageLoadingPolicy(forPluginId:))
        return pluginURL(url, cacheKey: cacheKey, policy: policy, downloaderPool: downloaderPool)
    }

    static func pluginURL(
        _ url: URL?,
        cacheKey: String? = nil,
        policy: ResolvedPluginImageLoadingPolicy?,
        downloaderPool: PluginImageDownloaderPool = .shared
    ) -> Self {
        let source = PluginImageLoading.source(for: url, baseCacheKey: cacheKey, policy: policy)
        return Self(source: source).pluginImagePolicy(policy, downloaderPool: downloaderPool)
    }

    func pluginImagePolicy(
        _ policy: ResolvedPluginImageLoadingPolicy?,
        downloaderPool: PluginImageDownloaderPool = .shared
    ) -> Self {
        guard let policy, !policy.isEmpty else { return self }
        return downloader(downloaderPool.downloader(for: policy))
            .requestModifier(PluginImageRequestModifier(policy: policy))
            .redirectHandler(PluginImageRedirectHandler(policy: policy))
    }

    func pluginAlternativeSources(
        _ urls: [URL],
        liveType: LiveType?
    ) -> Self {
        let policy = liveType.flatMap(PlatformHostBehavior.imageLoadingPolicy(for:))
        return pluginAlternativeSources(urls, policy: policy)
    }

    func pluginAlternativeSources(
        _ urls: [URL],
        policy: ResolvedPluginImageLoadingPolicy?
    ) -> Self {
        let sources = urls.compactMap { PluginImageLoading.source(for: $0, policy: policy) }
        return alternativeSources(sources.isEmpty ? nil : sources)
    }
}
