import AngelLiveCore
import CoreGraphics
import CoreImage
import Foundation
import Libavutil
import Libswscale

enum PreviewFrameScaler {
    static let maximumPixels = 1920 * 1080

    static func convert(_ frame: UnsafeMutablePointer<AVFrame>, transfer: PreviewTransfer) throws -> PreviewImage {
        let width = Int(frame.pointee.width)
        let height = Int(frame.pointee.height)
        guard width > 0, height > 0, width <= maximumPixels / height, !transfer.interrupted else {
            throw PreviewFrameFailure.unsupported
        }
        let sar = frame.pointee.sample_aspect_ratio
        let ratio = sar.num > 0 && sar.den > 0 ? Double(sar.num) / Double(sar.den) : 1
        let displayWidth = Double(width) * ratio
        let scale = min(1, Double(PreviewImageEncoder.longestEdge) / max(displayWidth, Double(height)))
        let w = max(1, Int((displayWidth * scale).rounded()))
        let h = max(1, Int((Double(height) * scale).rounded()))

        var scaled = av_frame_alloc()
        var scaler = sws_alloc_context()
        defer {
            sws_free_context(&scaler)
            av_frame_free(&scaled)
            transfer.release?(.scaler, scaler == nil)
            transfer.release?(.scaled, scaled == nil)
        }
        guard let scaled, let scaler else { throw PreviewFrameFailure.noFrame }
        scaled.pointee.format = AV_PIX_FMT_RGBA.rawValue
        scaled.pointee.width = Int32(w)
        scaled.pointee.height = Int32(h)
        scaled.pointee.color_range = AVCOL_RANGE_JPEG
        guard sws_scale_frame(scaler, scaled, frame) >= 0, !transfer.interrupted,
              let pixels = scaled.pointee.data.0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let output = context.data?.assumingMemoryBound(to: UInt8.self) else { throw PreviewFrameFailure.noFrame }
        av_image_copy_plane(output, Int32(context.bytesPerRow), pixels, scaled.pointee.linesize.0, Int32(w * 4), Int32(h))
        guard let image = context.makeImage(), let result = PreviewImageEncoder.jpeg(image),
              !transfer.interrupted else { throw PreviewFrameFailure.noFrame }
        return result
    }
}
