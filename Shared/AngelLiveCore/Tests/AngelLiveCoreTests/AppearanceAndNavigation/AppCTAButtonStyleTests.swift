@testable import SharedAssets
import SwiftUI
import Testing

@MainActor
@Suite("操作按钮与页面空态")
struct AppCTAButtonStyleTests {
    @Test("主次按钮使用相同尺寸，紧凑模式保留独立图文间距")
    func geometry() {
        let primary = AppCTAButtonStyle(.primary).size
        let compact = AppCTAButtonStyle(.compactPrimary).size
        let sheet = AppCTAButtonStyle(.sheetConfirm).size
        #expect(primary.height == 40 && primary.cornerRadius == nil)
        #expect(compact.height == 34 && compact.cornerRadius == nil)
        #expect(sheet.height == 48 && sheet.cornerRadius == 14)
        #expect(primary.iconSize == 13.5 && primary.spacing == 6)
        #expect(compact.iconSize == 12 && compact.spacing == 5)
        #expect(primary.trailingInset == 20 && primary.verticalInset == 10)
        #expect(compact.trailingInset == 16 && compact.verticalInset == 7)
        for size in [primary, compact, sheet] {
            #expect(AppCTAButtonStyle(.secondaryNeutral, size: size).size == size)
            #expect(AppCTAButtonStyle(.secondaryTinted, size: size).size == size)
        }
    }

    @Test("页面空态按容器宽度选择图标、标题与说明宽度")
    func pageHierarchy() {
        let compact = IOSPageEmptyLayout(regularWidth: false)
        let regular = IOSPageEmptyLayout(regularWidth: true)
        #expect(compact.iconSize == 52 && regular.iconSize == 56)
        #expect(compact.textWidth == 300 && regular.textWidth == 340)
        #expect(compact.titleFont == .headline)
        #expect(regular.titleFont == .title3.weight(.semibold))
        let gaps = IOSPageEmptyLayout.spacing
        #expect(gaps.titleToMessage == 6 && gaps.iconToTitle == 16 && gaps.textToActions == 22)
        #expect(gaps.titleToMessage < gaps.iconToTitle && gaps.iconToTitle < gaps.textToActions)
    }

    @Test("透明标签下填充区无描边、无外发光，热区至少 44 pt")
    func renderedGeometry() throws {
        for role in [AppCTAButtonStyle.Role.primary, .compactPrimary, .secondaryNeutral, .secondaryTinted, .sheetConfirm] {
            let style = AppCTAButtonStyle(role)
            let image = try render(style)
            #expect(image.width >= 88 && image.height >= 88)
            #expect(image.height == (role == .sheetConfirm ? 96 : 88))
            let column = try centerColumn(image)
            let fill = column.filter { $0.w > 0 }
            #expect(fill.count == Int(style.size.height * 2))
            #expect(Set(fill).count == 1)
        }
    }

    @Test("主色适配深浅，破坏性操作用红色，禁用仅降低一次透明度")
    func colorAndState() throws {
        let style = AppCTAButtonStyle(.primary)
        let light = try centerColumn(render(style))
        let dark = try centerColumn(render(style, scheme: .dark))
        let destructive = try centerColumn(render(style, role: .destructive))
        let disabled = try centerColumn(render(style, disabled: true))
        #expect(light[44] == SIMD4<UInt8>(0xD8, 0x46, 0x22, 255))
        #expect(dark[44] == SIMD4<UInt8>(0xD6, 0x45, 0x21, 255))
        #expect(destructive[44] == SIMD4<UInt8>(0xCC, 0x2D, 0x2A, 255))
        #expect(abs(Double(disabled[44].w) / 255 - 0.42) < 0.005)
    }

    @Test("开始加载时保留标签占位")
    func loadingSize() throws {
        let resting = try render(AppCTAButtonStyle(.primary))
        let loading = try render(AppCTAButtonStyle(.primary, isLoading: true), disabled: true)
        #expect(resting.width == loading.width && resting.height == loading.height)
    }

    @Test("图标收紧前导内距，小标签仍有 44 pt 宽的热区")
    func contentInsets() throws {
        let plain = try render(AppCTAButtonStyle(.primary))
        let icon = try render(AppCTAButtonStyle(.primary, hasIcon: true))
        let compact = try render(AppCTAButtonStyle(.compactPrimary, hasIcon: true))
        let narrow = try render(AppCTAButtonStyle(.compactPrimary), labelWidth: 4)
        #expect(plain.width == (20 + 38 + 20) * 2)
        #expect(icon.width == (18 + 38 + 20) * 2)
        #expect(compact.width == (14 + 38 + 16) * 2)
        #expect(narrow.width == 44 * 2)
    }

    @Test("并排空间不足时改为纵向排列且保留间距")
    func adaptiveGroup() throws {
        let group = AppCTAGroup {
            Button(action: {}) { Color.clear.frame(width: 38, height: 10) }
                .buttonStyle(AppCTAButtonStyle(.primary))
            Button(action: {}) { Color.clear.frame(width: 38, height: 10) }
                .buttonStyle(AppCTAButtonStyle(.secondaryNeutral))
        }
        .environment(\.dynamicTypeSize, .large)
        let wide = try #require(ImageRenderer(content: group.frame(width: 168)).cgImage)
        let narrow = try #require(ImageRenderer(content: group.frame(width: 150)).cgImage)
        #expect(wide.height == 44)
        #expect(narrow.height == 44 + 12 + 44)
    }

    private func render(
        _ style: AppCTAButtonStyle, scheme: ColorScheme = .light,
        role: ButtonRole? = nil, disabled: Bool = false, labelWidth: CGFloat = 38
    ) throws -> CGImage {
        let button = Button(role: role, action: {}) {
            Color.clear.frame(width: labelWidth, height: 10)
        }
        .buttonStyle(style)
        .disabled(disabled)
        .environment(\.colorScheme, scheme)
        .environment(\.dynamicTypeSize, .large)
        let renderer = ImageRenderer(content: button)
        renderer.scale = 2
        return try #require(renderer.cgImage)
    }

    private func centerColumn(_ image: CGImage) throws -> [SIMD4<UInt8>] {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: 1, height: image.height, bitsPerComponent: 8, bytesPerRow: 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: -image.width / 2, y: 0, width: image.width, height: image.height))
        let pixels = try #require(context.data).assumingMemoryBound(to: SIMD4<UInt8>.self)
        return Array(UnsafeBufferPointer(start: pixels, count: image.height))
    }
}
