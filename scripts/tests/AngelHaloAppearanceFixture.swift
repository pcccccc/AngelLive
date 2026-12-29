import Foundation

// 离屏测试仅替代宿主主题来源。手势、桥接器和刷新视图均编译生产源码。
public enum Background {
    case preset(Preset), customColor(String), defaultAsset, dominantIconAura, systemSurface, customImage
    public struct Color {
        public let red: Double, green: Double, blue: Double
    }
    public struct Preset { public let colors: (Color, Color) }
}

@MainActor
public final class PlatformAppearanceStore {
    public static let shared = PlatformAppearanceStore()
    public var snapshot: PlatformAppearanceStore { self }
    public var globalBackground: Background { .defaultAsset }
}

public extension Notification.Name {
    static let platformAppearanceDidChange = Notification.Name("FixtureThemeChange")
}
