import AngelLiveCore
import SharedAssets
import SwiftUI
import UIKit

enum FullUITabBarIconKind: Hashable {
    case home
    case favorites(CloudSyncStatus)
    case bookmark
    case allPlatforms
    case settings
    case search
    #if DEBUG
    case film
    #endif

    fileprivate func artwork(isIPad: Bool) -> TabIconArtwork {
        let size: CGFloat = isIPad ? 22.5 : 25
        switch self {
        case .home:
            return .init(name: .home, size: size, scaleX: 1.05, scaleY: 0.95)
        case .bookmark:
            return .init(name: .bookmark, size: size)
        #if DEBUG
        case .film:
            return .init(name: .film, size: size)
        #endif
        case .allPlatforms:
            return .init(name: .layoutGrid, size: isIPad ? 22.5 : 27.5)
        case .search:
            return .init(name: .search, size: isIPad ? 22.5 : 28)
        case .settings:
            return .init(name: .settings, size: isIPad ? 22 : 26, offsetY: isIPad ? -0.5 : -1)
        case .favorites(.syncing):
            return .init(name: .cloudUpload, size: size, scaleY: 0.88, offsetY: -1)
        case .favorites(.success):
            return .init(name: .cloudCheck, size: size, offsetY: -1)
        case .favorites(.error):
            return .init(name: .cloudLightning, size: size, scaleX: 1.18, scaleY: 0.9, offsetY: -1)
        case .favorites(.notLoggedIn):
            return .init(name: .cloud, size: size, offsetY: -1)
        }
    }
}

private struct TabIconArtwork {
    let name: KubaiLineName
    let size: CGFloat
    var scaleX: CGFloat = 1
    var scaleY: CGFloat = 1
    var offsetY: CGFloat = 0
}

@MainActor
final class FullUITabBarKubaiIcons {
    static let shared = FullUITabBarKubaiIcons()

    private struct CacheKey: Hashable {
        let item: FullUITabBarIconKind
        let isSelected: Bool
        let scaleBucket: Int
        let isIPad: Bool
    }

    private var images: [CacheKey: UIImage] = [:]

    private init() {}

    func image(
        for kind: FullUITabBarIconKind,
        isSelected: Bool,
        colorScheme _: ColorScheme,
        displayScale: CGFloat,
        isIPad: Bool
    ) -> Image {
        let scale = max(1, displayScale)
        let side: CGFloat = isIPad ? 25 : 28
        let key = CacheKey(
            item: kind, isSelected: isSelected,
            scaleBucket: Int((scale * 100).rounded()), isIPad: isIPad
        )
        let bitmap: UIImage
        if let cached = images[key] {
            bitmap = cached
        } else {
            let art = kind.artwork(isIPad: isIPad)
            let strokeWidth: Double
            if kind == .search && isSelected {
                strokeWidth = isIPad ? 2.3 : 2.45
            } else {
                strokeWidth = isIPad ? 2.0 : 2.1
            }
            let canvas = KubaiLineIcon(
                art.name, progress: 0, size: art.size, strokeWidth: strokeWidth,
                variant: isSelected && kind != .search ? .fill : .outline, color: .black
            )
                .scaleEffect(x: art.scaleX, y: art.scaleY)
                .offset(y: art.offsetY)
                .frame(width: side, height: side)
            let renderer = ImageRenderer(content: canvas)
            renderer.scale = scale
            guard let rendered = renderer.uiImage else {
                return Image(uiImage: UIImage().withRenderingMode(.alwaysTemplate))
            }
            bitmap = rendered.withRenderingMode(.alwaysTemplate)
            images[key] = bitmap
        }
        return Image(uiImage: bitmap)
    }
}

@MainActor
final class FullUIKubaiLineTemplateImages {
    static let shared = FullUIKubaiLineTemplateImages()

    private struct CacheKey: Hashable {
        let name: KubaiLineName
        let sizeBucket: Int
        let canvasBucket: Int
        let strokeBucket: Int
        let variant: KubaiLineVariant
        let scaleBucket: Int
    }

    private var images: [CacheKey: UIImage] = [:]

    private init() {}

    func uiImage(
        _ name: KubaiLineName,
        size: CGFloat = 20,
        canvasSide: CGFloat = 24,
        strokeWidth: Double = 2.1,
        variant: KubaiLineVariant = .outline,
        scale: CGFloat? = nil
    ) -> UIImage {
        let traitScale = UITraitCollection.current.displayScale
        let displayScale = max(1, scale ?? (traitScale > 0 ? traitScale : UIGraphicsImageRendererFormat.default().scale))
        let key = CacheKey(
            name: name,
            sizeBucket: Int((size * 100).rounded()),
            canvasBucket: Int((canvasSide * 100).rounded()),
            strokeBucket: Int((strokeWidth * 100).rounded()),
            variant: variant,
            scaleBucket: Int((displayScale * 100).rounded())
        )
        if let cached = images[key] {
            return cached
        }

        let canvas = KubaiLineIcon(name, progress: 0, size: size, strokeWidth: strokeWidth,
                                   variant: variant, color: .black)
            .frame(width: canvasSide, height: canvasSide)
        let renderer = ImageRenderer(content: canvas)
        renderer.scale = displayScale
        guard let rendered = renderer.uiImage else {
            return UIImage().withRenderingMode(.alwaysTemplate)
        }
        let image = rendered.withRenderingMode(.alwaysTemplate)
        images[key] = image
        return image
    }

    func image(
        _ name: KubaiLineName,
        size: CGFloat = 20,
        canvasSide: CGFloat = 24,
        strokeWidth: Double = 2.1,
        variant: KubaiLineVariant = .outline,
        displayScale: CGFloat
    ) -> Image {
        Image(uiImage: uiImage(name, size: size, canvasSide: canvasSide, strokeWidth: strokeWidth,
                               variant: variant, scale: displayScale))
            .renderingMode(.template)
    }
}
