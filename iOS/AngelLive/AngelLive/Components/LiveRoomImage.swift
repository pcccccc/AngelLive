import AngelLiveCore
import AngelLiveDependencies
import SwiftUI

/// 让加载任务跟随复用和离屏取消，主线程只展示当前请求对应的最终图片。
struct LiveRoomImage<Placeholder: View>: View {
    let url: URL
    let liveType: LiveType
    let processor: any ImageProcessor
    let mode: SwiftUI.ContentMode
    @ViewBuilder var placeholder: () -> Placeholder
    @Environment(\.displayScale) private var scale
    @State private var loaded: (request: LiveRoomImageRequest, image: UIImage)?

    var body: some View {
        let request = LiveRoomImageRequest(url: url, liveType: liveType, scale: scale, processorID: processor.identifier)
        Group {
            if let loaded, loaded.request == request {
                SwiftUI.Image(uiImage: loaded.image).resizable().aspectRatio(contentMode: mode)
            } else {
                placeholder()
            }
        }
        .task(id: request) {
            guard loaded?.request != request else { return }
            loaded = nil
            guard let image = try? await request.image(processor: processor), !Task.isCancelled else { return }
            loaded = (request, image)
        }
    }
}

private nonisolated struct LiveRoomImageRequest: Equatable, Sendable {
    let url: URL
    let liveType: LiveType
    let scale: CGFloat
    let processorID: String

    // 启动 Kingfisher 前的策略解析、内存未命中后的磁盘元数据查询均离开主执行器。
    @concurrent func image(processor: any ImageProcessor) async throws -> UIImage {
        try Task.checkCancellation()
        let policy = PlatformHostBehavior.imageLoadingPolicy(for: liveType)
        guard let source = PluginImageLoading.source(for: url, policy: policy) else {
            throw URLError(.badURL)
        }
        var options = PluginImageLoading.options(for: policy)
        options += [.processor(processor), .scaleFactor(scale), .backgroundDecode, .callbackQueue(.untouch)]
        if processor is LiveRoomCoverProcessor {
            options.append(.cacheSerializer(FormatIndicatedCacheSerializer.jpeg(compressionQuality: 0.92)))
        }
        return try await KingfisherManager.shared.retrieveImage(with: source, options: options).image
    }
}
