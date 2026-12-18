#if os(tvOS)
import SwiftUI

public extension Image {
    /// 保留原始码色和清晰的模块边缘，四周静区不受材质、焦点或深浅外观影响。
    func tvFullUIQRCode(size: CGFloat = 268) -> some View {
        let side = max(240, size)
        return renderingMode(.original)
            .interpolation(.none)
            .resizable()
            .scaledToFit()
            .frame(width: side, height: side)
            .padding(18)
            .background(.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
#endif
