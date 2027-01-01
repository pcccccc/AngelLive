import KubaiIcons
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// 系统菜单读取原生图片，先把 Kubai 的 Canvas 渲染成可随菜单状态着色的模板。
@MainActor
public final class KubaiMenuTemplateImages {
    public static let shared = KubaiMenuTemplateImages()

    #if canImport(UIKit)
    private typealias Bitmap = UIImage
    #elseif canImport(AppKit)
    private typealias Bitmap = NSImage
    #endif

    private struct CacheKey: Hashable {
        let name: KubaiLineName
        let size: CGFloat
        let canvasSide: CGFloat
        let strokeWidth: Double
        let variant: KubaiLineVariant
        let scale: CGFloat
    }

    private var images: [CacheKey: Bitmap] = [:]

    private init() {}

    /// 两段圆弧关于画布中心对称，外层按请求进度旋转同一张静态模板。
    public func refreshToolbarImage(displayScale: CGFloat) -> Image {
        image(.sync, size: 20, canvasSide: 24, displayScale: displayScale)
    }

    public func image(
        _ name: KubaiLineName,
        size: CGFloat? = nil,
        canvasSide: CGFloat? = nil,
        strokeWidth: Double = 2.1,
        variant: KubaiLineVariant = .outline,
        displayScale: CGFloat? = nil
    ) -> Image {
        let bitmap = template(name, size: size, canvasSide: canvasSide, strokeWidth: strokeWidth,
                              variant: variant, displayScale: displayScale)
        #if canImport(UIKit)
        return Image(uiImage: bitmap).renderingMode(.template)
        #elseif canImport(AppKit)
        return Image(nsImage: bitmap).renderingMode(.template)
        #endif
    }

    #if canImport(UIKit)
    public func uiImage(
        _ name: KubaiLineName,
        size: CGFloat? = nil,
        canvasSide: CGFloat? = nil,
        strokeWidth: Double = 2.1,
        variant: KubaiLineVariant = .outline,
        scale: CGFloat? = nil
    ) -> UIImage {
        template(name, size: size, canvasSide: canvasSide, strokeWidth: strokeWidth,
                 variant: variant, displayScale: scale)
    }
    #endif

    private func template(
        _ name: KubaiLineName, size: CGFloat?, canvasSide: CGFloat?, strokeWidth: Double,
        variant: KubaiLineVariant, displayScale: CGFloat?
    ) -> Bitmap {
        #if os(tvOS)
        let side = canvasSide ?? 30
        let iconSize = size ?? 24
        let scale = max(2, displayScale ?? UIGraphicsImageRendererFormat.preferred().scale)
        #elseif canImport(UIKit)
        let side = canvasSide ?? 24
        let iconSize = size ?? 20
        let scale = max(1, displayScale ?? UIGraphicsImageRendererFormat.preferred().scale)
        #elseif canImport(AppKit)
        let side = canvasSide ?? 16
        let iconSize = size ?? 16
        let scale = max(1, displayScale ?? NSScreen.main?.backingScaleFactor ?? 2)
        #endif
        let key = CacheKey(name: name, size: iconSize, canvasSide: side, strokeWidth: strokeWidth,
                           variant: variant, scale: scale)
        if let cached = images[key] { return cached }

        let canvas = KubaiLineIcon(name, progress: 0, size: iconSize, strokeWidth: strokeWidth,
                                   variant: variant, color: .black)
            .frame(width: side, height: side)
        let renderer = ImageRenderer(content: canvas)
        renderer.scale = scale
        #if canImport(UIKit)
        guard let rendered = renderer.uiImage else { return UIImage().withRenderingMode(.alwaysTemplate) }
        let image = rendered.withRenderingMode(.alwaysTemplate)
        #elseif canImport(AppKit)
        guard let image = renderer.nsImage else { return NSImage(size: .zero) }
        image.size = NSSize(width: side, height: side)
        image.isTemplate = true
        #endif
        images[key] = image
        return image
    }
}

public extension Label where Title == Text, Icon == Image {
    @MainActor
    init(_ title: LocalizedStringKey, kubaiMenuIcon icon: KubaiLineName,
         variant: KubaiLineVariant = .outline, displayScale: CGFloat) {
        let image = KubaiMenuTemplateImages.shared.image(icon, variant: variant, displayScale: displayScale)
        self.init { Text(title) } icon: { image }
    }
}

/// 在固定正方形画布内绕两段圆弧的公共圆心旋转。离开前台、停止刷新或减少动态效果时暂停时钟。
public struct KubaiRefreshIcon: View {
    private let active: Bool
    @Environment(\.displayScale) private var scale
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(active: Bool) { self.active = active }

    public var body: some View {
        let rotate = active && !reduceMotion && phase == .active
        let template = KubaiMenuTemplateImages.shared.refreshToolbarImage(displayScale: scale)
        #if os(tvOS)
        let side: CGFloat = 30
        #else
        let side: CGFloat = 18
        #endif
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !rotate)) { tick in
            let turn = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
            template.resizable().frame(width: side, height: side)
                .rotationEffect(.degrees(rotate ? 360 * turn : 0), anchor: .center)
        }
        .frame(width: side, height: side)
    }
}
