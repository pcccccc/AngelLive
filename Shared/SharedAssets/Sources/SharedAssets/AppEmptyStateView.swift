import KubaiIcons
import SwiftUI
#if os(iOS)
import UIKit
#endif

public struct AngelLiveKubaiPalette: Sendable, Equatable {
    public let color: Color
    public let badge: Color

    public init(color: Color, badge: Color) {
        self.color = color
        self.badge = badge
    }
}

public enum AngelLiveEmptyIconTone: Sendable, Equatable {
    case accent, neutral, moonlight, warning

    public func palette(in scheme: ColorScheme, surface: AppEmptySurface = .page,
                        icon: KubaiIconName? = nil) -> AngelLiveKubaiPalette {
        let effectiveTone: Self = surface == .darkMedia && self == .neutral ? .moonlight : self
        let isDark = scheme == .dark || surface == .darkMedia
        switch effectiveTone {
        case .accent:
            let color = isDark
                ? Color(.sRGB, red: 1.000, green: 0.545, blue: 0.420)
                : SharedAssets.Colors.appAccent
            let badge: Color
            if icon == .userCheck {
                badge = isDark
                    ? Color(.sRGB, red: 0.133, green: 0.773, blue: 0.369)
                    : Color(.sRGB, red: 0.086, green: 0.639, blue: 0.290)
            } else {
                badge = isDark
                    ? Color(.sRGB, red: 1.000, green: 0.455, blue: 0.322)
                    : Color(.sRGB, red: 0.941, green: 0.392, blue: 0.251)
            }
            return .init(color: color, badge: badge)
        case .neutral:
            return isDark
                ? .init(color: Color(.sRGB, red: 0.408, green: 0.643, blue: 0.980),
                        badge: Color(.sRGB, red: 0.290, green: 0.541, blue: 0.957))
                : .init(color: Color(.sRGB, red: 0.306, green: 0.561, blue: 0.969),
                        badge: Color(.sRGB, red: 0.204, green: 0.455, blue: 0.902))
        case .moonlight:
            return isDark
                ? .init(color: Color(.sRGB, red: 0.459, green: 0.592, blue: 0.961),
                        badge: Color(.sRGB, red: 0.357, green: 0.498, blue: 0.910))
                : .init(color: Color(.sRGB, red: 0.388, green: 0.518, blue: 0.922),
                        badge: Color(.sRGB, red: 0.294, green: 0.435, blue: 0.847))
        case .warning:
            return isDark
                ? .init(color: Color(.sRGB, red: 0.984, green: 0.749, blue: 0.141),
                        badge: Color(.sRGB, red: 0.961, green: 0.620, blue: 0.043))
                : .init(color: Color(.sRGB, red: 0.961, green: 0.620, blue: 0.043),
                        badge: Color(.sRGB, red: 0.851, green: 0.467, blue: 0.024))
        }
    }
}

public enum AngelLiveSettingIconPalette: Sendable, Equatable {
    case brandCoralChecked, brandCoral, systemBlue, messageGreen, indigo, skyCyan
    case amberOrange, steelBlue, coralRed, tangerine, violet, royalBlue, mintTeal, rosePink

    public func resolve(in scheme: ColorScheme) -> AngelLiveKubaiPalette {
        let isDark = scheme == .dark
        switch self {
        case .brandCoralChecked:
            return AngelLiveEmptyIconTone.accent.palette(in: scheme, icon: .userCheck)
        case .brandCoral:
            return AngelLiveEmptyIconTone.accent.palette(in: scheme)
        case .systemBlue:
            return isDark
                ? .init(color: Color(.sRGB, red: 0.200, green: 0.584, blue: 1.000),
                        badge: Color(.sRGB, red: 0.039, green: 0.518, blue: 1.000))
                : .init(color: Color(.sRGB, red: 0.000, green: 0.478, blue: 1.000),
                        badge: Color(.sRGB, red: 0.000, green: 0.384, blue: 0.800))
        case .messageGreen:
            return isDark
                ? .init(color: Color(.sRGB, red: 0.235, green: 0.816, blue: 0.376),
                        badge: Color(.sRGB, red: 0.184, green: 0.702, blue: 0.314))
                : .init(color: Color(.sRGB, red: 0.184, green: 0.702, blue: 0.314),
                        badge: Color(.sRGB, red: 0.141, green: 0.541, blue: 0.239))
        case .indigo:
            return isDark
                ? .init(color: Color(.sRGB, red: 0.431, green: 0.424, blue: 0.910),
                        badge: Color(.sRGB, red: 0.345, green: 0.337, blue: 0.839))
                : .init(color: Color(.sRGB, red: 0.345, green: 0.337, blue: 0.839),
                        badge: Color(.sRGB, red: 0.263, green: 0.255, blue: 0.722))
        case .skyCyan:
            return isDark
                ? .init(color: Color(.sRGB, red: 0.220, green: 0.741, blue: 0.973),
                        badge: Color(.sRGB, red: 0.055, green: 0.647, blue: 0.914))
                : .init(color: Color(.sRGB, red: 0.055, green: 0.647, blue: 0.914),
                        badge: Color(.sRGB, red: 0.008, green: 0.518, blue: 0.780))
        case .amberOrange:
            return AngelLiveEmptyIconTone.warning.palette(in: scheme)
        case .steelBlue:
            return isDark
                ? .init(color: Color(.sRGB, red: 0.345, green: 0.565, blue: 0.863),
                        badge: Color(.sRGB, red: 0.255, green: 0.471, blue: 0.769))
                : .init(color: Color(.sRGB, red: 0.231, green: 0.463, blue: 0.769),
                        badge: Color(.sRGB, red: 0.169, green: 0.373, blue: 0.651))
        case .coralRed:
            return isDark
                ? .init(color: Color(.sRGB, red: 1.000, green: 0.431, blue: 0.400),
                        badge: Color(.sRGB, red: 0.949, green: 0.298, blue: 0.267))
                : .init(color: Color(.sRGB, red: 1.000, green: 0.353, blue: 0.322),
                        badge: Color(.sRGB, red: 0.878, green: 0.243, blue: 0.212))
        case .tangerine:
            return isDark
                ? .init(color: Color(.sRGB, red: 0.984, green: 0.573, blue: 0.235),
                        badge: Color(.sRGB, red: 0.976, green: 0.451, blue: 0.086))
                : .init(color: Color(.sRGB, red: 0.976, green: 0.451, blue: 0.086),
                        badge: Color(.sRGB, red: 0.918, green: 0.345, blue: 0.047))
        case .violet:
            return isDark
                ? .init(color: Color(.sRGB, red: 0.655, green: 0.545, blue: 0.980),
                        badge: Color(.sRGB, red: 0.545, green: 0.361, blue: 0.965))
                : .init(color: Color(.sRGB, red: 0.545, green: 0.361, blue: 0.965),
                        badge: Color(.sRGB, red: 0.486, green: 0.227, blue: 0.929))
        case .royalBlue:
            return isDark
                ? .init(color: Color(.sRGB, red: 0.376, green: 0.647, blue: 0.980),
                        badge: Color(.sRGB, red: 0.231, green: 0.510, blue: 0.965))
                : .init(color: Color(.sRGB, red: 0.231, green: 0.510, blue: 0.965),
                        badge: Color(.sRGB, red: 0.145, green: 0.388, blue: 0.922))
        case .mintTeal:
            return isDark
                ? .init(color: Color(.sRGB, red: 0.176, green: 0.831, blue: 0.749),
                        badge: Color(.sRGB, red: 0.078, green: 0.722, blue: 0.651))
                : .init(color: Color(.sRGB, red: 0.078, green: 0.722, blue: 0.651),
                        badge: Color(.sRGB, red: 0.051, green: 0.580, blue: 0.533))
        case .rosePink:
            return isDark
                ? .init(color: Color(.sRGB, red: 1.000, green: 0.216, blue: 0.373),
                        badge: Color(.sRGB, red: 0.957, green: 0.247, blue: 0.369))
                : .init(color: Color(.sRGB, red: 1.000, green: 0.176, blue: 0.333),
                        badge: Color(.sRGB, red: 0.882, green: 0.114, blue: 0.282))
        }
    }
}

public enum AppEmptySurface: Sendable, Equatable {
    case page, overlay, card, cardCompact, darkMedia
}

struct IOSPageEmptyLayout {
    let regularWidth: Bool
    var iconSize: CGFloat { regularWidth ? 56 : 52 }
    var textWidth: CGFloat { regularWidth ? 340 : 300 }
    var titleFont: Font { regularWidth ? .title3.weight(.semibold) : .headline }
    static let spacing: (iconToTitle: CGFloat, titleToMessage: CGFloat, textToActions: CGFloat) = (16, 6, 22)
}

private extension AppEmptySurface {
    func iconSize(page: IOSPageEmptyLayout) -> CGFloat? {
        #if os(tvOS)
        switch self {
        case .page: 76
        case .overlay: 60
        case .card: 52
        case .cardCompact: nil
        case .darkMedia: 80
        }
        #elseif os(macOS)
        switch self {
        case .page, .darkMedia: 52
        case .overlay: 40
        case .card: 36
        case .cardCompact: nil
        }
        #else
        switch self {
        case .page: page.iconSize
        case .darkMedia: 56
        case .overlay: 44
        case .card: 40
        case .cardCompact: nil
        }
        #endif
    }

    var spacing: (iconToTitle: CGFloat, titleToMessage: CGFloat, textToActions: CGFloat) {
        switch self {
        #if os(tvOS)
        case .page, .darkMedia: (18, 10, 28)
        case .overlay: (14, 4, 14)
        #else
        #if os(iOS)
        case .page: IOSPageEmptyLayout.spacing
        #else
        case .page: (12, 6, 20)
        #endif
        case .darkMedia: (12, 6, 22)
        case .overlay: (8, 4, 14)
        #endif
        case .card: (8, 6, 16)
        case .cardCompact: (10, 4, 12)
        }
    }

    func titleFont(page: IOSPageEmptyLayout) -> Font {
        switch self {
        #if os(tvOS)
        case .page, .darkMedia: .title2.bold()
        #elseif os(iOS)
        case .page: page.titleFont
        case .darkMedia: .title3.weight(.semibold)
        #else
        case .page, .darkMedia: .title3.weight(.semibold)
        #endif
        case .overlay, .card: .headline
        case .cardCompact: .subheadline.weight(.semibold)
        }
    }

    var messageFont: Font {
        switch self {
        #if os(tvOS)
        case .page: .callout
        #else
        case .page: .subheadline
        #endif
        case .card, .darkMedia: .subheadline
        case .overlay, .cardCompact: .footnote
        }
    }

    var messageLineSpacing: CGFloat { self == .overlay || self == .cardCompact ? 2 : 3 }

    var lineLimits: (title: Int?, message: Int?) {
        switch self {
        case .page, .card, .cardCompact: (2, 3)
        case .overlay, .darkMedia: (2, 2)
        }
    }
}

public struct AngelLiveKubaiBadgeIcon: View {
    private let name: KubaiIconName
    private let tone: AngelLiveEmptyIconTone
    private let surface: AppEmptySurface
    private let size: CGFloat
    private let isActive: Bool?
    private let triggerKey: AnyHashable?
    private let label: String?
    @State private var internalTrigger = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    public init(_ name: KubaiIconName, tone: AngelLiveEmptyIconTone = .accent, surface: AppEmptySurface = .page,
                size: CGFloat = 52, isActive: Bool? = nil, triggerKey: AnyHashable? = nil, label: String? = nil) {
        self.name = name
        self.tone = tone
        self.surface = surface
        self.size = size
        self.isActive = isActive
        self.triggerKey = triggerKey
        self.label = label
    }

    public init(sfSymbol: String, tone: AngelLiveEmptyIconTone = .accent, surface: AppEmptySurface = .page,
                size: CGFloat = 52, isActive: Bool? = nil, triggerKey: AnyHashable? = nil, label: String? = nil) {
        self.init(Self.mapSFSymbol(sfSymbol), tone: tone, surface: surface, size: size, isActive: isActive,
                  triggerKey: triggerKey, label: label)
    }

    public var body: some View {
        let palette = tone.palette(in: colorScheme, surface: surface, icon: name)
        return Group {
            if let isActive {
                KubaiIcon(name, isActive: isActive, isOn: false, size: size, color: palette.color,
                          variant: .color, badge: .custom(palette.badge), label: label)
            } else if reduceMotion {
                KubaiIcon(name, progress: 0, isOn: false, size: size, color: palette.color,
                          variant: .color, badge: .custom(palette.badge), label: label)
            } else {
                KubaiIcon(name, trigger: internalTrigger, isOn: false, size: size, color: palette.color,
                          variant: .color, badge: .custom(palette.badge), label: label)
                    .onAppear(perform: playOnce)
                    .onChange(of: triggerKey) { playOnce() }
            }
        }
        .padding(ceil(size * 5 / 62))
        .accessibilityHidden(label == nil)
    }

    private func playOnce() {
        internalTrigger += 1
    }

    public nonisolated static func mapSFSymbol(_ symbolName: String) -> KubaiIconName {
        switch symbolName {
        case "star", "star.fill", "star.slash", "star.square.on.square": .star
        case "heart", "heart.fill", "heart.slash", "heart.circle.fill": .heart
        case "bookmark", "bookmark.fill", "bookmark.slash", "bookmark.circle": .bookmark
        case "clock", "clock.fill", "clock.badge.questionmark", "clock.arrow.circlepath",
             "clock.arrow.trianglehead.counterclockwise.rotate.90", "timeline.selection": .clock
        case "magnifyingglass", "magnifyingglass.circle", "magnifyingglass.circle.fill": .search
        case "tv", "tv.fill", "play.tv": .tv
        case "tv.slash": .tvOff
        case "video", "play.rectangle": .video
        case "video.slash": .videoOff
        case "film", "film.fill", "film.stack", "list.and.film": .film
        case "airplayvideo", "dot.radiowaves.up.forward": .cast
        case "wifi.exclamationmark", "wifi.slash": .wifiOff
        case "puzzlepiece.extension", "puzzlepiece.extension.fill": .puzzle
        case "rectangle.stack", "square.stack.3d.up", "square.stack.3d.up.badge.plus",
             "square.stack.fill", "rectangle.stack.badge.questionmark": .layers
        case "list.bullet", "list.bullet.rectangle": .list
        case "square.grid.2x2", "square.grid.2x2.fill": .grid
        case "person", "person.crop.circle", "person.crop.circle.badge.questionmark",
             "person.crop.circle.badge.xmark", "person.crop.circle.badge.exclamationmark": .user
        case "person.crop.circle.badge.checkmark": .userCheck
        case "doc.text", "doc.text.fill", "doc.text.magnifyingglass", "character.book.closed": .fileText
        case "link", "link.badge.plus": .link
        case "exclamationmark.triangle", "exclamationmark.triangle.fill", "exclamationmark.circle": .triangleAlert
        case "gearshape", "slider.horizontal.3": .sliders
        case "icloud", "arrow.triangle.2.circlepath.icloud": .cloudSync
        case "icloud.slash": .cloud
        default: .inbox
        }
    }
}

public struct AppEmptyStateView<Actions: View>: View {
    /// Use the inset-grouped iOS card fill when the host supplies a grouped background.
    public var usesGroupedCardBackground = false

    /// Overrides the automatic vertical offset of centered pages on iOS and macOS.
    public var verticalOpticalOffset: CGFloat? = nil

    private let icon: KubaiIconName
    private let tone: AngelLiveEmptyIconTone
    private let surface: AppEmptySurface
    private let title: Text
    private let message: Text?
    private let isLoading: Bool
    private let triggerKey: AnyHashable?
    private let actions: Actions
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var containerHeight: CGFloat = 0

    private init(icon: KubaiIconName, tone: AngelLiveEmptyIconTone, surface: AppEmptySurface,
                 title: Text, message: Text?, isLoading: Bool, triggerKey: AnyHashable?, actions: Actions) {
        self.icon = icon
        self.tone = tone
        self.surface = surface
        self.title = title
        self.message = message
        self.isLoading = isLoading
        self.triggerKey = triggerKey
        self.actions = actions
    }

    @_disfavoredOverload
    public init(icon: KubaiIconName, tone: AngelLiveEmptyIconTone = .accent, surface: AppEmptySurface = .page,
                title: String, message: String? = nil, isLoading: Bool = false, triggerKey: AnyHashable? = nil,
                @ViewBuilder actions: () -> Actions) {
        self.init(icon: icon, tone: tone, surface: surface, title: Text(verbatim: title),
                  message: message.flatMap { $0.isEmpty ? nil : Text(verbatim: $0) },
                  isLoading: isLoading, triggerKey: triggerKey, actions: actions())
    }

    @_disfavoredOverload
    public init(sfSymbol: String, tone: AngelLiveEmptyIconTone = .accent, surface: AppEmptySurface = .page,
                title: String, message: String? = nil, isLoading: Bool = false, triggerKey: AnyHashable? = nil,
                @ViewBuilder actions: () -> Actions) {
        self.init(icon: AngelLiveKubaiBadgeIcon.mapSFSymbol(sfSymbol), tone: tone, surface: surface,
                  title: title, message: message, isLoading: isLoading, triggerKey: triggerKey, actions: actions)
    }

    public init(icon: KubaiIconName, tone: AngelLiveEmptyIconTone = .accent, surface: AppEmptySurface = .page,
                title: LocalizedStringKey, message: LocalizedStringKey? = nil, isLoading: Bool = false, triggerKey: AnyHashable? = nil,
                @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.init(icon: icon, tone: tone, surface: surface, title: Text(title),
                  message: message.flatMap { $0 == "" ? nil : Text($0) },
                  isLoading: isLoading, triggerKey: triggerKey, actions: actions())
    }

    public init(sfSymbol: String, tone: AngelLiveEmptyIconTone = .accent, surface: AppEmptySurface = .page,
                title: LocalizedStringKey, message: LocalizedStringKey? = nil, isLoading: Bool = false, triggerKey: AnyHashable? = nil,
                @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.init(icon: AngelLiveKubaiBadgeIcon.mapSFSymbol(sfSymbol), tone: tone, surface: surface,
                  title: title, message: message, isLoading: isLoading, triggerKey: triggerKey, actions: actions)
    }

    public func verticalOpticalOffset(_ offset: CGFloat?) -> Self {
        var view = self
        view.verticalOpticalOffset = offset
        return view
    }

    public var body: some View {
        Group {
            switch surface {
            case .page:
                #if os(tvOS)
                centeredContent()
                #else
                centeredContent(offset: verticalOpticalOffset ?? (containerHeight >= 480 ? -16 : 0))
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { containerHeight = $0 }
                #endif
            case .overlay:
                centeredContent()
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            case .darkMedia:
                centeredContent()
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .environment(\.colorScheme, .dark)
            case .card, .cardCompact:
                cardContent
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func centeredContent(offset: CGFloat = 0) -> some View {
        ViewThatFits(in: .vertical) {
            paddedContent.offset(y: offset)
            ScrollView { paddedContent.frame(maxWidth: .infinity) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var cardContent: some View {
        #if os(iOS)
        let radius: CGFloat = 20
        let fill = Color(uiColor: usesGroupedCardBackground ? .secondarySystemGroupedBackground : .secondarySystemBackground)
        let border = usesGroupedCardBackground ? Color.clear : Color(uiColor: .separator).opacity(0.35)
        #else
        #if os(macOS)
        let radius: CGFloat = 14
        #else
        let radius: CGFloat = 24
        #endif
        let fill = Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04)
        let border = Color.primary.opacity(0.06)
        #endif
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return paddedContent
            .frame(maxWidth: .infinity)
            .background(fill, in: shape)
            .overlay {
                shape.strokeBorder(border, lineWidth: 1 / displayScale)
                    .allowsHitTesting(false)
            }
    }

    private var pageLayout: IOSPageEmptyLayout {
        IOSPageEmptyLayout(regularWidth: horizontalSizeClass == .regular)
    }

    private var textWidth: CGFloat {
        switch surface {
        #if os(tvOS)
        case .page: 560
        case .overlay: 460
        case .darkMedia: 520
        #else
        case .page:
            #if os(macOS)
            360
            #else
            pageLayout.textWidth
            #endif
        case .overlay: 260
        case .darkMedia: 300
        #endif
        case .card, .cardCompact: 320
        }
    }

    private var insets: (horizontal: CGFloat, vertical: CGFloat) {
        switch surface {
        case .page:
            #if os(tvOS)
            (60, 20)
            #elseif os(iOS)
            (horizontalSizeClass == .regular && UIDevice.current.userInterfaceIdiom == .pad ? 32 : 24, 20)
            #else
            (24, 20)
            #endif
        case .overlay: (20, 16)
        case .card: (20, 24)
        case .cardCompact: (16, 20)
        case .darkMedia: (24, 24)
        }
    }

    private var paddedContent: some View {
        let spacing = surface.spacing
        return VStack(spacing: spacing.textToActions) {
            VStack(spacing: spacing.iconToTitle) {
                if isLoading {
                    ProgressView().accessibilityHidden(true)
                } else if let size = surface.iconSize(page: pageLayout) {
                    AngelLiveKubaiBadgeIcon(icon, tone: tone, surface: surface, size: size, triggerKey: triggerKey)
                        #if os(iOS)
                        // Keep the badge's animation padding out of the page's icon-to-title gap.
                        .frame(height: surface == .page ? size : nil)
                        #endif
                }
                textBlock
            }
            actions
        }
        .padding(.horizontal, insets.horizontal)
        .padding(.vertical, insets.vertical)
    }

    private var textBlock: some View {
        let limits = surface.lineLimits
        return VStack(spacing: surface.spacing.titleToMessage) {
            title
                .font(surface.titleFont(page: pageLayout))
                .foregroundStyle(surface == .darkMedia ? Color.white : .primary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : limits.title)
                .accessibilityAddTraits(.isHeader)
            if let message {
                message
                    .font(surface.messageFont)
                    .foregroundStyle(surface == .darkMedia ? Color.white.opacity(0.72) : .secondary)
                    .lineSpacing(surface.messageLineSpacing)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : limits.message)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: textWidth)
    }
}

public extension AppEmptyStateView where Actions == EmptyView {
    @_disfavoredOverload
    init(icon: KubaiIconName, tone: AngelLiveEmptyIconTone = .accent, surface: AppEmptySurface = .page,
         title: String, message: String? = nil, isLoading: Bool = false, triggerKey: AnyHashable? = nil) {
        self.init(icon: icon, tone: tone, surface: surface, title: title, message: message,
                  isLoading: isLoading, triggerKey: triggerKey) { EmptyView() }
    }

    @_disfavoredOverload
    init(sfSymbol: String, tone: AngelLiveEmptyIconTone = .accent, surface: AppEmptySurface = .page,
         title: String, message: String? = nil, isLoading: Bool = false, triggerKey: AnyHashable? = nil) {
        self.init(sfSymbol: sfSymbol, tone: tone, surface: surface, title: title, message: message,
                  isLoading: isLoading, triggerKey: triggerKey) { EmptyView() }
    }
}

public struct SettingRowKubaiIcon: View {
    private enum PaletteSource {
        case tone(AngelLiveEmptyIconTone)
        case setting(AngelLiveSettingIconPalette)

        func resolve(in scheme: ColorScheme, icon: KubaiIconName) -> AngelLiveKubaiPalette {
            switch self {
            case .tone(let tone): tone.palette(in: scheme, icon: icon)
            case .setting(let palette): palette.resolve(in: scheme)
            }
        }
    }

    private let name: KubaiIconName
    private let paletteSource: PaletteSource
    private let size: CGFloat
    private let frameWidth: CGFloat
    private let isActive: Bool?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(_ name: KubaiIconName, tone: AngelLiveEmptyIconTone = .accent, size: CGFloat = 22,
                frameWidth: CGFloat = 28, isActive: Bool? = nil) {
        self.init(name, source: .tone(tone), size: size, frameWidth: frameWidth, isActive: isActive)
    }

    public init(_ name: KubaiIconName, palette: AngelLiveSettingIconPalette, size: CGFloat = 22,
                frameWidth: CGFloat = 28, isActive: Bool? = nil) {
        self.init(name, source: .setting(palette), size: size, frameWidth: frameWidth, isActive: isActive)
    }

    private init(_ name: KubaiIconName, source: PaletteSource, size: CGFloat, frameWidth: CGFloat, isActive: Bool?) {
        self.name = name
        self.paletteSource = source
        self.size = size
        self.frameWidth = frameWidth
        self.isActive = isActive
    }

    public var body: some View {
        let palette = paletteSource.resolve(in: colorScheme, icon: name)
        return Group {
            if reduceMotion {
                KubaiIcon(name, progress: 0, isOn: false, size: size, color: palette.color,
                          variant: .color, badge: .custom(palette.badge))
            } else if let isActive {
                KubaiIcon(name, isActive: isActive, isOn: false, size: size, color: palette.color,
                          variant: .color, badge: .custom(palette.badge))
            } else {
                #if os(macOS)
                KubaiIcon(name, isOn: false, size: size, color: palette.color, variant: .color, badge: .custom(palette.badge))
                #else
                KubaiIcon(name, progress: 0, isOn: false, size: size, color: palette.color,
                          variant: .color, badge: .custom(palette.badge))
                #endif
            }
        }
        .frame(width: frameWidth, height: max(size, 24), alignment: .center)
        .accessibilityHidden(true)
    }
}
