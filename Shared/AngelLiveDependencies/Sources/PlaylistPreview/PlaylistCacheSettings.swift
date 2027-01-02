import AngelLiveCore
import Kingfisher
import SwiftUI

@MainActor @Observable
public final class PlaylistCacheSettings {
    public static let label = "频道预览快照与节目单缓存"
    public static let explanation = "将清除本地保存的观看快照、海报缩略图与节目单缓存；你的播放列表、节目源地址与手动频道绑定关系不会被删除。"

    public private(set) var playlist: Int64?
    public private(set) var total: Int64?
    public private(set) var clearing = false
    public private(set) var error: String?
    public var presenting = false
    private var operation = UUID()
    private let settings: PlaylistPreviewSettingsStore?
    private let afterAll: @MainActor () async -> Void
    fileprivate var success = 0

    public init(afterAll: @escaping @MainActor () async -> Void = {}) {
        settings = .shared
        self.afterAll = afterAll
    }

    #if DEBUG
    public init(samplePlaylist: Int64, total: Int64) {
        playlist = samplePlaylist
        self.total = total
        settings = nil
        afterAll = {}
    }
    #endif

    static func size(_ bytes: Int64?) -> String {
        guard let bytes else { return "计算中…" }
        return String(format: "%.1f MB", Double(bytes) / 1_000_000)
    }

    public var sizeLabel: String { clearing ? "清理中…" : Self.size(playlist) }
    var totalLabel: String { clearing ? "清理中…" : Self.size(total) }
    public var available: Bool { !clearing && playlist != nil && total != nil }
    fileprivate var revision: UUID? { settings?.cacheChange }

    fileprivate func watch() async {
        guard settings != nil else { return }
        let changes = await GuideRepository.shared.changes()
        for await event in changes {
            if case .status = event { continue }
            await measure()
        }
    }

    public func measure() async {
        guard settings != nil, !clearing else { return }
        let stamp = UUID()
        operation = stamp
        do {
            let size = try await Self.playlistCaches.sizes().total
            let all = await CacheMaintenanceService.currentTotalSize(imageCache: Self.kingfisherBridge,
                                                                      playlistCaches: Self.playlistCaches)
            guard stamp == operation, !Task.isCancelled else { return }
            playlist = size
            total = all
        } catch {
            guard stamp == operation, !Task.isCancelled else { return }
            self.error = "未能读取缓存大小，请重试。"
        }
    }

    func clear(all: Bool) async {
        guard available else { return }
        clearing = true
        operation = UUID()
        error = nil
        defer { clearing = false }
        #if DEBUG
        if settings == nil {
            total = all ? 0 : max(0, (total ?? 0) - (playlist ?? 0))
            playlist = 0
            success += 1
            return
        }
        #endif
        do {
            PlaylistCoverController.flush()
            if all {
                total = await CacheMaintenanceService.purgeAllAndAwaitSettled(imageCache: Self.kingfisherBridge,
                                                                               playlistCaches: Self.playlistCaches)
                await afterAll()
                playlist = try await Self.playlistCaches.sizes().total
            } else {
                playlist = try await Self.playlistCaches.purgeAndMeasure().total
                total = await CacheMaintenanceService.currentTotalSize(imageCache: Self.kingfisherBridge,
                                                                        playlistCaches: Self.playlistCaches)
            }
            success += 1
        } catch {
            self.error = "未能完成缓存清理，请重试。"
        }
    }

    func closeError() { error = nil }

    private static let playlistCaches = CacheMaintenanceService.PlaylistCaches(
        artwork: PlaylistArtworkProvider.shared.cacheBridge
    )

    private static let kingfisherBridge = CacheMaintenanceService.ImageCacheBridge(
        measureBytes: {
            await withCheckedContinuation { (cont: CheckedContinuation<Int64, Never>) in
                ImageCache.default.calculateDiskStorageSize { result in
                    cont.resume(returning: (try? result.get()).map(Int64.init) ?? 0)
                }
            }
        },
        clearDisk: {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                ImageCache.default.clearDiskCache { cont.resume() }
            }
        },
        clearMemory: {
            ImageCache.default.clearMemoryCache()
        }
    )
}

public extension View {
    func playlistCacheDialog(_ cache: PlaylistCacheSettings) -> some View {
        modifier(PlaylistCacheDialog(cache: cache))
    }
}

private struct PlaylistCacheDialog: ViewModifier {
    @Bindable var cache: PlaylistCacheSettings

    func body(content: Content) -> some View {
        content
            .task(id: cache.revision) { await cache.measure() }
            .task { await cache.watch() }
            #if os(tvOS) || os(macOS)
            .alert("清理缓存", isPresented: $cache.presenting) { actions } message: {
                Text(PlaylistCacheSettings.explanation)
            }
            #else
            .confirmationDialog("清理缓存", isPresented: $cache.presenting, titleVisibility: .visible) {
                actions
            } message: {
                Text(PlaylistCacheSettings.explanation)
            }
            .sensoryFeedback(.success, trigger: cache.success)
            #endif
            .alert("缓存操作未完成", isPresented: Binding(get: { cache.error != nil },
                set: { if !$0 { cache.closeError() } })) {
                Button("重试") { Task { await cache.measure() } }
                Button("取消", role: .cancel) {}
            } message: { Text(cache.error ?? "") }
    }

    @ViewBuilder private var actions: some View {
        Button("清理预览与节目单缓存（\(PlaylistCacheSettings.size(cache.playlist))）", role: .destructive) {
            Task { await cache.clear(all: false) }
        }
        Button("清理全部本地缓存（\(PlaylistCacheSettings.size(cache.total))）", role: .destructive) {
            Task { await cache.clear(all: true) }
        }
        Button("取消", role: .cancel) {}
    }
}

#if !os(tvOS)
public struct PlaylistCacheRow: View {
    private let cache: PlaylistCacheSettings
    private let all: Bool
    @State private var confirmingAll = false

    public init(cache: PlaylistCacheSettings, all: Bool = false) {
        self.cache = cache
        self.all = all
    }

    public var body: some View {
        if all {
            row.confirmationDialog("清除全部本地缓存", isPresented: $confirmingAll, titleVisibility: .visible) {
                Button("清理全部本地缓存（\(cache.totalLabel)）", role: .destructive) {
                    Task { await cache.clear(all: true) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("同时清除图片、插件旧版本和网络临时文件。" + PlaylistCacheSettings.explanation)
            }
        } else {
            row.playlistCacheDialog(cache)
        }
    }

    private var row: some View {
        Button {
            if all { confirmingAll = true } else { cache.presenting = true }
        } label: {
            LabeledContent {
                Text(all ? cache.totalLabel : cache.sizeLabel)
                    .monospacedDigit().font(.subheadline).foregroundStyle(.secondary)
            } label: {
                #if os(iOS)
                IOSSettingRowMetrics.label(all ? "清除全部本地缓存" : PlaylistCacheSettings.label,
                                           symbol: all ? "trash" : "rectangle.stack", color: all ? .red : .blue)
                #else
                HStack(spacing: 12) {
                    Image(systemName: "trash").font(.system(size: 19, weight: .medium)).foregroundStyle(.red)
                        .frame(width: 24, height: 24).accessibilityHidden(true)
                    Text(all ? "清除全部本地缓存" : PlaylistCacheSettings.label)
                }
                #endif
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!cache.available)
    }
}
#endif
