import CoreImage.CIFilterBuiltins
import UIKit

@MainActor
enum TVURLQRCode {
    private static let context = CIContext()

    static func makeImage(for url: URL, quietZoneModules: Int = 0) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage, output.extent.width > 2, output.extent.height > 2 else { return nil }

        // 去掉生成器自带的一模块静区，FullUI 默认由显示层统一留白。
        let matrixExtent = output.extent.insetBy(dx: 1, dy: 1)
        let matrix = output.cropped(to: matrixExtent)
        let padding = CGFloat(quietZoneModules)
        let extent = padding > 0 ? matrixExtent.insetBy(dx: -padding, dy: -padding) : matrixExtent
        let white = CIImage(color: .white).cropped(to: extent)
        let code = matrix.composited(over: white)
            .cropped(to: extent)
            .samplingNearest()
            .transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let image = context.createCGImage(code, from: code.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}
