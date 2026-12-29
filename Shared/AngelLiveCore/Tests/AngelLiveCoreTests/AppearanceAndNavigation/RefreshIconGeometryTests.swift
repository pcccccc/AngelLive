import SharedAssets
import SwiftUI
import Testing

@Suite("刷新图标圆心")
struct RefreshIconGeometryTests {
    @Test("同步图标整圈旋转时两段圆弧与 24 pt 模板同心", arguments: [2, 3])
    @MainActor
    func rotationCenter(scale: Int) throws {
        let icon = KubaiMenuTemplateImages.shared.refreshToolbarImage(displayScale: CGFloat(scale))
        var maximum = 0.0
        for degrees in 0...360 {
            let angle = Angle.degrees(Double(degrees))
            let renderer = ImageRenderer(content: icon.rotationEffect(angle, anchor: .center)
                .environment(\.displayScale, CGFloat(scale)))
            renderer.scale = CGFloat(scale)
            let bitmap = try #require(renderer.cgImage)
            try #require(bitmap.width == 24 * scale && bitmap.height == 24 * scale)
            maximum = max(maximum, try arcCenterError(bitmap, angle: angle.radians))
        }
        print("sync @\(scale)x 最大偏心 \(maximum) px")
        #expect(maximum <= 0.5)
    }

    // 反向旋转像素坐标，保留两段远离箭头和圆端的对称弧。按覆盖率拟合圆，避免整图重心或外接框掩盖偏心。
    private func arcCenterError(_ image: CGImage, angle: Double) throws -> Double {
        let side = image.width
        let context = try #require(CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let c = cos(angle), s = sin(angle)
        var w = 0.0, x = 0.0, y = 0.0, r = 0.0
        var xx = 0.0, xy = 0.0, yy = 0.0, xr = 0.0, yr = 0.0
        for index in 0..<(side * side) {
            let alpha = Double(bytes[index * 4 + 3]) / 255
            guard alpha > 0 else { continue }
            let dx = Double(index % side) + 0.5 - Double(side) / 2
            let dy = Double(index / side) + 0.5 - Double(side) / 2
            let u = dx * c + dy * s, v = dy * c - dx * s
            let direction = atan2(v, u)
            let sector = direction < 0 ? direction + .pi : direction
            guard sector > .pi / 9, sector < .pi / 2 else { continue }
            let squared = u * u + v * v
            w += alpha
            x += alpha * u
            y += alpha * v
            r += alpha * squared
            xx += alpha * u * u
            yy += alpha * v * v
            xy += alpha * u * v
            xr += alpha * u * squared
            yr += alpha * v * squared
        }
        try #require(w > 0)
        xx -= x * x / w
        xy -= x * y / w
        yy -= y * y / w
        xr -= x * r / w
        yr -= y * r / w
        let determinant = xx * yy - xy * xy
        try #require(determinant > 0)
        return hypot(yy * xr - xy * yr, xx * yr - xy * xr) / (2 * determinant)
    }
}
