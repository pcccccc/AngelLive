import CoreGraphics
import CoreImage.CIFilterBuiltins
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public enum SharedQRCodeRenderer {
    // First accessed by render on the concurrent executor. Only the immutable
    // context is shared, never filters, payloads or rendered login codes.
    private static let context: CIContext? = CIContext(options: [.cacheIntermediates: false])

    /// Renders an exact square with at least four white modules on every edge.
    /// Returns nil if the matrix and quiet zone cannot fit at one pixel per module.
    @concurrent
    public static func render(_ payload: String, pixelSize: Int) async -> CGImage? {
        guard !Task.isCancelled, !payload.isEmpty, pixelSize > 0 else { return nil }
        assert(!Thread.isMainThread)
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        // Use the generator's bitmap directly when available. A CIContext may
        // be unavailable in a process without access to a rendering device.
        guard let output = filter.outputImage, !Task.isCancelled,
              let matrix = output.cgImage ?? context?.createCGImage(output, from: output.extent) else { return nil }

        // Core Image already supplies one white module on each side.
        let extraQuietZone = 4 - 1
        let scale = pixelSize / (matrix.width + 2 * extraQuietZone)
        guard scale > 0, !Task.isCancelled,
              let bitmap = CGContext(data: nil, width: pixelSize, height: pixelSize,
                                     bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                     bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        let side = matrix.width * scale
        let inset = (pixelSize - side) / 2
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
        bitmap.interpolationQuality = .none
        bitmap.draw(matrix, in: CGRect(x: inset, y: inset, width: side, height: side))
        return Task.isCancelled ? nil : bitmap.makeImage()
    }

    #if canImport(UIKit)
    @MainActor
    public static func uiImage(_ payload: String, pixelSize: Int) async -> UIImage? {
        guard let image = await render(payload, pixelSize: pixelSize), !Task.isCancelled else { return nil }
        return UIImage(cgImage: image)
    }
    #elseif canImport(AppKit)
    @MainActor
    public static func nsImage(_ payload: String, pixelSize: Int) async -> NSImage? {
        guard let image = await render(payload, pixelSize: pixelSize), !Task.isCancelled else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
    #endif
}
