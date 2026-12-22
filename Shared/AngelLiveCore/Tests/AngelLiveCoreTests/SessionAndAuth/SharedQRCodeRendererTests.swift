import CoreGraphics
import CoreVideo
import Foundation
import Testing
import Vision
import AngelLiveCore

@Suite("Shared QR code rendering")
@MainActor
struct SharedQRCodeRendererTests {
    @Test("A main-actor caller gets a readable code with crisp pixels and a quiet zone")
    func rendersReadableCode() async throws {
        let image = try #require(await SharedQRCodeRenderer.render("fixture", pixelSize: 301))
        #expect(image.width == 301)
        #expect(image.height == 301)
        #expect(try decode(image) == "fixture")

        // This short payload fits the 21-module matrix at ten pixels per module.
        let bytes = try #require(image.dataProvider?.data) as Data
        try #require(image.bitsPerPixel == 8)
        let crisp = (0..<image.height).allSatisfy { y in
            (0..<image.width).allSatisfy { x in
                let pixel = bytes[y * image.bytesPerRow + x]
                let edge = min(x, y, image.width - 1 - x, image.height - 1 - y)
                return pixel == 255 || (edge >= 40 && pixel == 0)
            }
        }
        #expect(crisp)
    }

    // Vision's CGImage conversion needs an accelerator in some test processes.
    // Supply the QR luminance plane directly to the original CPU barcode reader.
    private func decode(_ image: CGImage) throws -> String? {
        var storage: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, image.width, image.height,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, nil, &storage)
        try #require(status == kCVReturnSuccess)
        let buffer = try #require(storage)
        do {
            try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let pixels = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0))
            let bitmap = try #require(CGContext(data: pixels, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0),
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let chroma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 1))
            memset(chroma, 128, CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * CVPixelBufferGetHeightOfPlane(buffer, 1))
        }
        let request = VNDetectBarcodesRequest()
        request.revision = try #require(VNDetectBarcodesRequest.supportedRevisions.first)
        request.symbologies = [.qr]
        try VNImageRequestHandler(cvPixelBuffer: buffer).perform([request])
        return request.results?.first?.payloadStringValue
    }

    @Test("Empty, undersized and cancelled requests produce no image")
    func rejectsInvalidRequests() async {
        #expect(await SharedQRCodeRenderer.render("", pixelSize: 256) == nil)
        #expect(await SharedQRCodeRenderer.render("fixture", pixelSize: 0) == nil)
        #expect(await SharedQRCodeRenderer.render("fixture", pixelSize: 20) == nil)
        let request = Task { @MainActor in
            await SharedQRCodeRenderer.render("fixture", pixelSize: 256)
        }
        request.cancel()
        #expect(await request.value == nil)
    }
}
