import Kingfisher

public extension KFImageProtocol {
    /// Applies to both KFImage and KFAnimatedImage before SwiftUI view modifiers.
    func visibleContentLoadingPolicy() -> Self {
        loadDiskFileSynchronously(false)
            .backgroundDecode()
            .cancelOnDisappear(true)
    }
}
