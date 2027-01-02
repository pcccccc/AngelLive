import AngelLiveCore
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum PreviewImageEncoder {
    #if os(tvOS)
    public static let longestEdge = 960
    #else
    public static let longestEdge = 640
    #endif

    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// 在输出所属隔离域构造不可变的延迟图像。它持有当前表面直至本次渲染完成，避免池复用。
    public static func image(from buffer: CVPixelBuffer) -> CIImage {
        let image = CIImage(cvPixelBuffer: buffer)
        let size = CVImageBufferGetDisplaySize(buffer)
        guard size.width > 0, size.height > 0, image.extent.width > 0, image.extent.height > 0 else { return image }
        return image.transformed(by: .init(scaleX: size.width / image.extent.width, y: size.height / image.extent.height))
    }

    @concurrent
    public static func encode(_ image: CGImage, displayTransform: CGAffineTransform = .identity) async -> PreviewImage? {
        render(CIImage(cgImage: image), transform: displayTransform)
    }

    @concurrent
    public static func encode(_ image: CIImage, displayTransform: CGAffineTransform = .identity) async -> PreviewImage? {
        render(image, transform: displayTransform)
    }

    static func render(_ source: CIImage, transform: CGAffineTransform = .identity) -> PreviewImage? {
        guard !Task.isCancelled, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var image = source.transformed(by: transform)
        let extent = image.extent
        guard !extent.isInfinite, !extent.isEmpty, extent.width.isFinite, extent.height.isFinite else { return nil }
        let scale = min(CGFloat(longestEdge) / max(extent.width, extent.height), 1)
        let size = CGSize(width: max(1, (extent.width * scale).rounded()), height: max(1, (extent.height * scale).rounded()))
        image = image.transformed(by: .init(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: .init(scaleX: size.width / extent.width, y: size.height / extent.height))
        if #available(iOS 18, tvOS 18, macOS 15, *), image.contentHeadroom > 1 {
            let filter = CIFilter.toneMapHeadroom()
            filter.sourceHeadroom = image.contentHeadroom
            filter.targetHeadroom = 1
            filter.inputImage = image
            guard let mapped = filter.outputImage else { return nil }
            image = mapped
        } else if let name = source.colorSpace?.name as String?, name.contains("PQ") || name.contains("HLG") {
            // 没有亮度统计时用线性域高光压缩，最终仍由 sRGB 上下文转换色域。
            image = image.applyingFilter("CIHighlightShadowAdjust",
                                         parameters: ["inputHighlightAmount": 0, "inputShadowAmount": 0])
        }
        guard !Task.isCancelled, let result = context.createCGImage(image, from: CGRect(origin: .zero, size: size),
            format: .RGBA8, colorSpace: space) else { return nil }
        return jpeg(result)
    }

    static func jpeg(_ image: CGImage) -> PreviewImage? {
        guard !Task.isCancelled, !placeholder(image) else { return nil }
        let buffer = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: 0.75,
                                                  kCGImageDestinationMetadata: CGImageMetadataCreateMutable()] as CFDictionary)
        guard CGImageDestinationFinalize(output), !Task.isCancelled else { return nil }
        return .init(jpeg: buffer as Data, pixelWidth: image.width, pixelHeight: image.height)
    }

    static func placeholder(_ image: CGImage) -> Bool {
        guard let sample = CGContext(data: nil, width: 16, height: 12, bitsPerComponent: 8, bytesPerRow: 16,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let bytes = sample.data?.assumingMemoryBound(to: UInt8.self) else { return true }
        sample.interpolationQuality = .medium
        sample.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 12))
        let values = UnsafeBufferPointer(start: bytes, count: 192)
        let high = Int(values.max() ?? 0)
        return high < 12 || high - Int(values.min() ?? 0) < 3
    }
}
