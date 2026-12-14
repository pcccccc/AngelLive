import CoreImage.CIFilterBuiltins
import UIKit

@MainActor
enum TVURLQRCode {
    private static let context = CIContext()

    static func makeImage(for url: URL) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }

        // 在模块坐标中补足四周各四个模块的纯白静区，再整数倍放大。
        let extent = output.extent.insetBy(dx: -4, dy: -4)
        let white = CIImage(color: .white).cropped(to: extent)
        let code = output.composited(over: white)
            .cropped(to: extent)
            .samplingNearest()
            .transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let image = context.createCGImage(code, from: code.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}
