import Foundation
import CoreGraphics
#if canImport(AppKit) && !targetEnvironment(macCatalyst)
import AppKit
import CoreText
import os
#endif

enum DanmakuTextDrawing {
#if canImport(AppKit) && !targetEnvironment(macCatalyst)
    private struct FontKey: Hashable {
        let name: String
        let size: CGFloat
    }

    // Measurement and rendering may run concurrently. Only numeric font metrics are
    // shared under the lock. No AppKit/CoreText calls are made while holding it.
    private static let offsets = OSAllocatedUnfairLock(initialState: [FontKey: CGFloat]())

    @discardableResult
    static func baselineOffset(for font: DanmakuFont) -> CGFloat {
        let key = FontKey(name: CTFontCopyPostScriptName(font as CTFont) as String, size: font.pointSize)
        if let offset = offsets.withLock({ $0[key] }) { return offset }
        // The old unflipped origin includes AppKit's rounded line descent. A fallback
        // glyph run can have a different descent, so measure once per requested font.
        let probe = NSAttributedString(string: "H", attributes: [.font: font])
        let offset = -probe.boundingRect(with: .zero, options: []).minY
        offsets.withLock {
            if $0.count >= 64 { $0.removeAll(keepingCapacity: true) }
            $0[key] = offset
        }
        return offset
    }
#endif

    nonisolated static func draw(
        _ text: String,
        font: DanmakuFont,
        color: DanmakuColor,
        at point: CGPoint,
        in context: CGContext
    ) {
        guard !text.isEmpty else { return }

        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 1
        if !color.danmakuGetRGBA(&red, &green, &blue, &alpha) {
            red = 1
            green = 1
            blue = 1
            alpha = 1
        }

        let outlineColor = DanmakuTextOutlineStyle.outlineColor(
            red: red,
            green: green,
            blue: blue
        )
        let foregroundColor = color.withAlphaComponent(1)
#if canImport(AppKit) && !targetEnvironment(macCatalyst)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font as CTFont,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let baseline = CGPoint(x: point.x, y: point.y + baselineOffset(for: font))
        // Quartz does not include text state in the graphics state stack.
        let matrix = context.textMatrix
        let position = context.textPosition
        defer {
            context.textMatrix = matrix
            context.textPosition = position
        }
#else
        let outline = NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: outlineColor,
                .strokeColor: outlineColor,
                .strokeWidth: DanmakuTextOutlineStyle.strokePercentage
            ]
        )
        let foreground = NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: foregroundColor
            ]
        )
#endif

        context.saveGState()
        context.setLineJoin(.round)
        context.setLineCap(.round)
        if alpha < 1 {
            context.setAlpha(alpha)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
#if canImport(AppKit) && !targetEnvironment(macCatalyst)
        context.textMatrix = .identity
        context.textPosition = baseline
        context.setLineWidth(font.pointSize * abs(DanmakuTextOutlineStyle.strokePercentage) / 100)
        context.setStrokeColor(outlineColor.cgColor)
        context.setFillColor(outlineColor.cgColor)
        context.setTextDrawingMode(.fillStroke)
        CTLineDraw(line, context)
        context.textPosition = baseline
        context.setFillColor(foregroundColor.cgColor)
        context.setTextDrawingMode(.fill)
        CTLineDraw(line, context)
#else
        outline.draw(at: point)
        foreground.draw(at: point)
#endif
        if alpha < 1 {
            context.endTransparencyLayer()
        }
        context.restoreGState()
    }
}
