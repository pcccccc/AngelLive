import AngelLiveCore
import AngelLiveDependencies
import Kingfisher
import MediaPlayer
import SwiftUI
import UIKit

/// 只有挂载播放器时才能接管系统媒体中心。进度、封面和退出回调都不能抢回所有权。
@MainActor
enum TVNowPlayingManager {
    nonisolated struct Item: Equatable {
        enum Source: Equatable {
            case live(String, host: String)
            case episode(UUID, show: String)
        }

        let source: Source
        let liveType: LiveType
        let title: String
        let artworkURL: URL?
        let duration: TimeInterval?
        let elapsed: TimeInterval?
        let rate: Double

        static func live(room: LiveModel, isPlaying: Bool) -> Self {
            Self(source: .live(room.id, host: room.userName), liveType: room.liveType, title: room.roomTitle,
                 artworkURL: URL(string: room.roomCover), duration: nil, elapsed: nil,
                 rate: isPlaying ? 1 : 0)
        }

        static func episode(id: UUID, title: String, episode: String, liveType: LiveType,
                            artworkURL: URL?, duration: TimeInterval, elapsed: TimeInterval, rate: Double) -> Self {
            let name = title == episode ? title : [title, episode].filter { !$0.isEmpty }.joined(separator: " · ")
            let length = duration.isFinite && duration > 0 ? duration : nil
            let position = elapsed.isFinite ? max(0, elapsed) : 0
            return Self(source: .episode(id, show: title), liveType: liveType, title: name,
                        artworkURL: artworkURL, duration: length, elapsed: min(position, length ?? position),
                        rate: rate.isFinite ? max(0, rate) : 0)
        }
    }

    private static var owner: PlaybackSurfaceID?
    private static var current: Item?
    private static var anchor: (time: ContinuousClock.Instant, position: TimeInterval)?
    private static var artworkTask: Task<Void, Never>?
    private static let cache: NSCache<NSString, MPMediaItemArtwork> = {
        let cache = NSCache<NSString, MPMediaItemArtwork>()
        cache.countLimit = 20
        return cache
    }()

    private static func cacheKey(for url: URL, liveType: LiveType) -> NSString {
        PluginImageLoading.cacheKey(for: url, liveType: liveType) as NSString
    }

    fileprivate static func activate(_ surfaceID: PlaybackSurfaceID, item: Item?) {
        if owner != surfaceID {
            artworkTask?.cancel()
            artworkTask = nil
            current = nil
            owner = surfaceID
        }
        update(item, surfaceID: surfaceID)
    }

    fileprivate static func update(_ item: Item?, surfaceID: PlaybackSurfaceID) {
        guard owner == surfaceID else { return }
        let previous = current
        current = item
        let changedArtwork = previous?.source != item?.source || previous?.artworkURL != item?.artworkURL
        if changedArtwork {
            artworkTask?.cancel()
            artworkTask = nil
            if let item, let url = item.artworkURL, url.isFileURL {
                // Revalidate a replaced local image through the thumbnail loader.
                cache.removeObject(forKey: cacheKey(for: url, liveType: item.liveType))
            }
        }
        guard let item else {
            anchor = nil
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }

        // 系统按速率推算进度。相对上次发布的时间检查偏差，避免每个采样都同步插件和媒体中心。
        if let previous, !changedArtwork, previous.title == item.title, previous.liveType == item.liveType,
           previous.duration == item.duration, previous.rate == item.rate, item.rate > 0,
           let elapsed = item.elapsed, let anchor, MPNowPlayingInfoCenter.default().nowPlayingInfo != nil {
            let delta = anchor.time.duration(to: .now).components
            let seconds = Double(delta.seconds) + Double(delta.attoseconds) / 1e18
            if abs(elapsed - (anchor.position + seconds * item.rate)) < 1 { return }
        }
        publish(item)
        guard changedArtwork, let url = item.artworkURL else { return }
        let artworkCacheKey = cacheKey(for: url, liveType: item.liveType)
        guard cache.object(forKey: artworkCacheKey) == nil else { return }
        let liveType = item.liveType
        artworkTask = Task {
            guard await canLoadArtwork(url), !Task.isCancelled else { return }
            let image: UIImage
            if url.isFileURL {
                guard let thumbnail = await LocalArtworkImageLoader.shared.thumbnail(for: url, maxPixelSize: 512) else { return }
                image = UIImage(cgImage: thumbnail)
            } else {
                guard let source = PluginImageLoading.source(for: url, liveType: liveType) else { return }
                let processor = DownsamplingImageProcessor(size: CGSize(width: 512, height: 512))
                let options: KingfisherOptionsInfo = [
                    .processor(processor), .scaleFactor(1), .onlyLoadFirstFrame, .cacheMemoryOnly
                ] + PluginImageLoading.options(for: liveType)
                guard let result = try? await KingfisherManager.shared.retrieveImage(with: source, options: options) else { return }
                image = result.image
            }
            guard !Task.isCancelled, owner == surfaceID, let latest = current,
                  latest.source == item.source, latest.artworkURL == url else { return }
            cache.setObject(makeArtwork(from: image), forKey: artworkCacheKey)
            publish(latest)
        }
    }

    @concurrent
    private nonisolated static func canLoadArtwork(_ url: URL) async -> Bool {
        #if DEBUG
        // 本地点播演示的剧照由宿主生成，只允许读取该次演示的目录。
        if url.isFileURL, VodDemoWork.isEnabled,
           let files = try? await VodDemoMedia.shared.prepare() {
            return url.resolvingSymlinksInPath().deletingLastPathComponent().path == files.directory.resolvingSymlinksInPath().path
        }
        #endif
        let scheme = url.scheme?.lowercased()
        return scheme == "https" || scheme == "http"
    }

    fileprivate static func clear(surfaceID: PlaybackSurfaceID) {
        guard owner == surfaceID else {
            // KSComplexPlayerLayer.stop() 也会清空媒体信息。等本轮视图拆卸结束后只恢复仍在使用的新层。
            guard let active = owner else { return }
            Task { @MainActor in
                guard owner == active, let current, MPNowPlayingInfoCenter.default().nowPlayingInfo == nil else { return }
                publish(current)
            }
            return
        }
        update(nil, surfaceID: surfaceID)
        owner = nil
    }

    private static func publish(_ item: Item) {
        let platform = LiveParseTools.getLivePlatformName(item.liveType)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.title,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: item.rate
        ]
        switch item.source {
        case .live(_, let host):
            info[MPNowPlayingInfoPropertyIsLiveStream] = true
            info[MPMediaItemPropertyArtist] = host
            info[MPMediaItemPropertyAlbumTitle] = platform
        case .episode(_, let show):
            info[MPNowPlayingInfoPropertyIsLiveStream] = false
            info[MPMediaItemPropertyArtist] = platform
            info[MPMediaItemPropertyAlbumTitle] = show
        }
        info[MPMediaItemPropertyPlaybackDuration] = item.duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = item.elapsed
        if let url = item.artworkURL {
            info[MPMediaItemPropertyArtwork] = cache.object(forKey: cacheKey(for: url, liveType: item.liveType))
        }
        anchor = item.elapsed.map { (.now, $0) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // MediaPlayer 可从任意队列请求图片，闭包只捕获不可变图片，不访问主 actor 状态。
    nonisolated private static func makeArtwork(from image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { @Sendable [image] _ in image }
    }
}

private struct TVNowPlayingModifier: ViewModifier {
    @State private var surfaceID = PlaybackSurfaceID()
    let item: TVNowPlayingManager.Item?

    func body(content: Content) -> some View {
        content
            .onAppear {
                TVNowPlayingManager.activate(surfaceID, item: item)
            }
            .onChange(of: item) { _, value in
                TVNowPlayingManager.update(value, surfaceID: surfaceID)
            }
            .onDisappear {
                TVNowPlayingManager.clear(surfaceID: surfaceID)
            }
    }
}

extension View {
    func tvNowPlaying(_ item: TVNowPlayingManager.Item?) -> some View {
        modifier(TVNowPlayingModifier(item: item))
    }
}
