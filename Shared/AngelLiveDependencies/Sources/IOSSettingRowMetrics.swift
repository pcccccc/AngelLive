#if os(iOS)
import SwiftUI

/// 宿主设置、播放列表偏好和演练共用相同的图标和标题对齐线。
public enum IOSSettingRowMetrics {
    public static let iconSize: CGFloat = 24
    public static let iconFrameWidth: CGFloat = 24
    public static let iconToTitleSpacing: CGFloat = 14
    public static var leadingOpticalOffset: CGFloat {
        if #available(iOS 26.0, *) { return -6 }
        return -2
    }

    @MainActor static func label(_ title: String, symbol: String, color: Color) -> some View {
        HStack(spacing: iconToTitleSpacing) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(color)
                .frame(width: iconFrameWidth, height: iconSize)
                .padding(.leading, leadingOpticalOffset)
                .accessibilityHidden(true)
            Text(title)
                .font(.body)
                .foregroundStyle(Color(uiColor: .label))
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
    }
}
#endif
