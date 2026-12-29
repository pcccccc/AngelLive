import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import Kingfisher
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 缓存最终的单张封面。所有计算均在图像处理队列完成，尺寸单位为物理像素。
public struct LiveRoomCoverProcessor: ImageProcessor {
    private static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        .cacheIntermediates: false
    ])
    private let scale: CGFloat
    let size: CGSize

    public init(width: CGFloat, scale: CGFloat) {
        self.scale = scale
        let units = max(1, ceil(width * scale / 16))
        size = CGSize(width: units * 16, height: units * 9)
    }

    public var identifier: String {
        "live-cover-v1-\(Int(size.width))x\(Int(size.height))-\(scale)"
    }

    static func needsPortraitComposition(aspect: CGFloat) -> Bool { aspect < 0.85 }

    public func process(item: ImageProcessItem, options: KingfisherParsedOptionsInfo) -> KFCrossPlatformImage? {
        let input: CGImage
        let aspect: CGFloat
        switch item {
        case .data(let bytes):
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0,
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: Int(size.width),
                      kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary) else { return nil }
            input = thumbnail
            // 使用原始像素比例判定，避免缩略图取整把临界值 0.85 错分到竖图。
            let rotated = (properties[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
            aspect = rotated ? CGFloat(height) / CGFloat(width) : CGFloat(width) / CGFloat(height)
        case .image(let image):
            #if os(macOS)
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            #else
            guard let cg = image.kf.normalized.cgImage else { return nil }
            #endif
            input = cg
            aspect = CGFloat(cg.width) / CGFloat(cg.height)
        }

        guard let output = render(input, aspect: aspect) else { return nil }
        #if os(macOS)
        return NSImage(cgImage: output, size: CGSize(width: size.width / scale, height: size.height / scale))
        #else
        return UIImage(cgImage: output, scale: scale, orientation: .up)
        #endif
    }

    func render(_ input: CGImage, aspect: CGFloat) -> CGImage? {
        let bounds = CGRect(origin: .zero, size: size)
        let source = CIImage(cgImage: input)
        let fill = max(size.width / source.extent.width, size.height / source.extent.height)
        func place(_ factor: CGFloat, top: Bool = false) -> CIImage {
            let dx = (size.width - source.extent.width * factor) / 2
            let dy = (size.height - source.extent.height * factor) / (top ? 1 : 2)
            return source.transformed(by: CGAffineTransform(a: factor, b: 0, c: 0, d: factor, tx: dx, ty: dy))
        }
        guard Self.needsPortraitComposition(aspect: aspect) else {
            return Self.context.createCGImage(place(fill), from: bounds)
        }

        let blurred = place(fill * 1.45).clampedToExtent()
            .applyingGaussianBlur(sigma: 26 * scale).cropped(to: bounds)
        let dim = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.45))
            .cropped(to: bounds).composited(over: blurred)
        let subject = place(size.height * 1.18 / source.extent.height, top: true)
        let fade = min(10 * scale, subject.extent.width / 2)
        func ramp(_ edge: CGFloat, _ direction: CGFloat) -> CIImage? {
            let gradient = CIFilter.linearGradient()
            gradient.point0 = CGPoint(x: edge, y: 0)
            gradient.point1 = CGPoint(x: edge + direction * fade, y: 0)
            gradient.color0 = .black
            gradient.color1 = .white
            return gradient.outputImage?.cropped(to: bounds)
        }
        guard let left = ramp(subject.extent.minX, 1), let right = ramp(subject.extent.maxX, -1) else {
            return nil
        }
        let mask = left.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: right])
        let composite = subject.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: dim, kCIInputMaskImageKey: mask
        ])
        return Self.context.createCGImage(composite, from: bounds)
    }
}
