import SharedAssets
import SwiftUI

public extension PlatformGridDensity {
    var appearanceTitle: LocalizedStringKey {
        switch self {
        case .comfortable: "舒展"
        case .standard: "标准"
        case .compact: "紧凑"
        }
    }
}

public extension PlatformCardAspectPreset {
    var appearanceTitle: LocalizedStringKey {
        switch self {
        case .wide: "16:9"
        case .classic: "5:3"
        case .compact: "2:1"
        case .square: "1:1"
        }
    }
}

public extension PlatformBackgroundStyle {
    static var appearancePresets: [Self] {
        [.defaultAsset, .systemSurface, .dominantIconAura, .preset(.graphite), .preset(.ocean)]
    }

    var appearanceTitle: LocalizedStringKey {
        switch self {
        case .defaultAsset: "默认底图"
        case .dominantIconAura: "微染底色"
        case .systemSurface: "纯净卡片"
        case .preset(.graphite): "深灰石板"
        case .preset(.ocean): "暮色深蓝"
        case .preset(.dusk): "暗夜紫灰"
        case .preset(.forest): "松影深绿"
        case .preset(.ember): "暖褐暗调"
        case .customColor: "自定义颜色"
        case .customImage: "自定义图片"
        }
    }
}

public extension PlatformTitleVisibility {
    var appearanceTitle: LocalizedStringKey {
        switch self {
        case .auto: "自动"
        case .always: "始终显示"
        case .hidden: "隐藏"
        }
    }
}

public extension PlatformLogoMode {
    var appearanceTitle: LocalizedStringKey {
        switch self {
        case .auto: "自动"
        case let .symbol(name, _): name.hasPrefix("kubai:") ? "Kubai 图标" : "系统符号"
        case .monogramBadge: "缩写徽章"
        case .customImage: "自定义图片"
        }
    }
}

public enum PlatformAppearanceOptions {
    public struct Symbol: Identifiable, Sendable {
        public let id: String
        public let title: LocalizedStringResource
    }

    public static let symbols: [Symbol] = [
        .init(id: "tv", title: "电视"),
        .init(id: "trophy.fill", title: "赛事"),
        .init(id: "film.fill", title: "影视"),
        .init(id: "leaf.fill", title: "自然"),
        .init(id: "radio.fill", title: "电台"),
        .init(id: "music.note", title: "音乐"),
        .init(id: "gamecontroller.fill", title: "游戏"),
        .init(id: "book.closed.fill", title: "人文"),
        .init(id: "globe", title: "国际"),
        .init(id: "antenna.radiowaves.left.and.right", title: "频道"),
        .init(id: "list.and.film", title: "片单"),
        .init(id: "square.stack.fill", title: "专题")
    ]

    public struct KubaiSymbol: Identifiable, Sendable, Equatable {
        public let id: String
        public let icon: KubaiIconName
        public let title: LocalizedStringResource

        fileprivate init(_ icon: KubaiIconName, title: LocalizedStringResource) {
            id = "kubai:\(icon.rawValue)"
            self.icon = icon
            self.title = title
        }
    }

    public static let kubaiSymbols: [KubaiSymbol] = [
        .init(.tv, title: "电视"),
        .init(.trophy, title: "赛事"),
        .init(.film, title: "影视"),
        .init(.gamepad, title: "游戏"),
        .init(.music, title: "音乐"),
        .init(.radio, title: "电台"),
        .init(.flame, title: "热播"),
        .init(.compass, title: "探索"),
        .init(.globe, title: "国际"),
        .init(.bookOpen, title: "人文"),
        .init(.sparkles, title: "精选"),
        .init(.layers, title: "专题")
    ]

    public static func kubaiIconName(from symbolID: String) -> KubaiIconName? {
        let prefix = "kubai:"
        guard symbolID.hasPrefix(prefix) else { return nil }
        return KubaiIconName(rawValue: String(symbolID.dropFirst(prefix.count)))
    }

    public struct Accent: Identifiable, Sendable {
        public let id: String
        public let title: LocalizedStringResource
    }

    public static let customBackgroundColors: [Accent] = [
        .init(id: "#365B51", title: "松影深绿"),
        .init(id: "#784B45", title: "暖陶暗棕"),
        .init(id: "#4B4676", title: "雾夜靛紫"),
        .init(id: "#1F5E6B", title: "深海青蓝"),
        .init(id: "#4A5568", title: "岩灰石板"),
        .init(id: "#EAE4DA", title: "暖米柔白"),
        .init(id: "#DCE8E6", title: "薄荷雾青")
    ]

    public static let accents: [Accent] = [
        .init(id: "#3B6E8C", title: "雾蓝"),
        .init(id: "#C85A3B", title: "赤陶"),
        .init(id: "#4D7C6F", title: "松绿"),
        .init(id: "#575989", title: "靛灰"),
        .init(id: "#9C6B3B", title: "琥珀"),
        .init(id: "#007AFF", title: "系统蓝"),
        .init(id: "#6D597A", title: "烟紫"),
        .init(id: "#4B5563", title: "石板灰")
    ]
}

public struct PlatformAppearanceSyncStateLabel: View {
    let enabled: Bool
    let masterEnabled: Bool
    private let status = PlatformAppearanceSyncService.status

    public init(enabled: Bool, masterEnabled: Bool) {
        self.enabled = enabled
        self.masterEnabled = masterEnabled
    }

    public var body: some View { message }

    public var message: Text {
        if !masterEnabled {
            Text("iCloud 总开关已关闭")
        } else if !enabled {
            Text("已关闭")
        } else if status.isSyncing {
            Text("正在同步")
        } else if status.outcome == .accountUnavailable {
            Text("iCloud 账号不可用")
        } else if status.outcome == .failed {
            Text("同步失败")
        } else if let date = status.lastSuccessfulSync {
            Text("上次同步 \(date, style: .relative)前")
        } else {
            Text("等待同步")
        }
    }
}
