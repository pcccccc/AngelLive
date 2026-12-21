import AngelLiveCore
import AVKit
import Kingfisher
import SwiftUI
import UIKit

struct TVPlayerScrim: View {
    static let topHeight: CGFloat = 180
    var topOpacity: Double = 0.65

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(topOpacity), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: Self.topHeight)
            Spacer(minLength: 0)
            LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .top, endPoint: .bottom)
                .frame(height: 260)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .transition(.opacity)
    }
}

struct TVLivePlayerControlHeader: View {
    let room: LiveModel
    let translatesTitle: Bool

    var body: some View {
        let direct = DirectStreamPlatformIdentity.isDirectStream(room.liveType)
        let translate = translatesTitle && !direct
        let title = translate ? RoomTitleTranslationService.shared.displayTitle(for: room.roomTitle) : room.roomTitle
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title.orDash)
                .font(TVFullUIType.sectionTitle)
                .foregroundStyle(.white)
                .roomTitleTranslationTask(room.roomTitle, enabled: translate)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if !direct, !room.userName.isEmpty {
                    Text(verbatim: room.userName)
                    Text("·")
                }
                Text(verbatim: LiveParseTools.getLivePlatformName(room.liveType))
                if let count = room.liveWatchedCount, !count.isEmpty {
                    Text("·")
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "eye.fill")
                            .font(.system(size: 20, weight: .medium))
                            .accessibilityHidden(true)
                        Text(verbatim: count.formatWatchedCount())
                            .monospacedDigit()
                    }
                    .layoutPriority(1)
                }
            }
            .font(.system(size: 24, weight: .medium))
            .foregroundStyle(.white.opacity(0.80))
        }
        .lineLimit(1)
        .tvPlayerMediaText()
        .padding(.horizontal, TVFullUILayout.horizontalSafeArea)
        .padding(.top, TVFullUILayout.verticalSafeArea)
        .accessibilityElement(children: .combine)
        .allowsHitTesting(false)
    }
}

struct TVLivePlayerControlButtonStyle: ButtonStyle {
    static let height: CGFloat = 64
    let isFocused: Bool
    var shape: TVPlayerControlShape = .circle
    var isSelected = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isFocused ? TVFullUISurface.focusForeground : .white)
            .padding(.horizontal, shape == .capsule ? 24 : 0)
            .frame(width: shape == .circle ? Self.height : nil, height: Self.height)
            .frame(minWidth: Self.height)
            .background {
                if isFocused {
                    Capsule().fill(TVFullUISurface.focusFill)
                        .shadow(color: TVFullUISurface.focusShadow, radius: 22, y: 12)
                } else if isSelected {
                    Capsule().fill(TVFullUISurface.selectedFill)
                        .overlay { Capsule().strokeBorder(TVFullUISurface.brandCoral, lineWidth: 1.5) }
                } else {
                    Color.clear.tvPlayerGlass(in: Capsule(), interactive: false)
                }
            }
            .contentShape(Capsule())
            .scaleEffect(isFocused && !reduceMotion ? 1.08 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(TVFullUIMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
    }
}

nonisolated enum TVPlayerAspectMode: String, CaseIterable, Sendable {
    case fit = "原始比例"
    case fill = "铺满屏幕"
    case sixteenNine = "16:9"

    var contentMode: UIView.ContentMode {
        switch self {
        case .fit: .scaleAspectFit
        case .fill: .scaleAspectFill
        // The host constrains the video container to 16:9 in this mode.
        case .sixteenNine: .scaleToFill
        }
    }
}

#if os(tvOS)
struct TVPlayerAudioRouteRow: View {
    var isGrouped = false
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 14) {
            Text("音频输出")
                .font(.system(size: 28, weight: isFocused ? .semibold : .regular))
            Spacer(minLength: 8)
            Text("HomePod / AirPods")
                .font(TVFullUIType.cardMeta)
                .lineLimit(1)
            // Keep the system control as the row's only focus target and Select action.
            TVAudioRoutePicker(isFocused: isFocused)
                .frame(width: TVFullUILayout.minControlSize, height: TVFullUILayout.minControlSize)
                .focused($isFocused)
                .accessibilityLabel("音频输出")
        }
        .padding(.horizontal, 20)
        .frame(minHeight: isGrouped ? nil : TVFullUILayout.defaultControlHeight)
        .tvPanelRowHighlight(isFocused, isGrouped: isGrouped)
        .scaleEffect(!isGrouped && !reduceMotion && isFocused ? 1.02 : 1)
        .animation(TVFullUIMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
        .focusSection()
    }
}

private struct TVAudioRoutePicker: UIViewRepresentable {
    let isFocused: Bool

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.routePickerButtonStyle = .custom
        picker.prioritizesVideoDevices = false
        picker.activeTintColor = UIColor(Color.accentColor)
        return picker
    }

    func updateUIView(_ picker: AVRoutePickerView, context: Context) {
        picker.tintColor = UIColor(TVPlayerPanelAppearance.foreground(isFocused: isFocused))
    }
}
#endif

extension View {
    func tvPlayerGlass(in shape: some Shape, interactive: Bool = true) -> some View {
        modifier(TVPlayerGlassModifier(shape: shape, interactive: interactive))
    }

    func tvPlayerMediaText() -> some View {
        modifier(TVPlayerMediaTextModifier())
    }
}

struct TVLivePlayerRoomIdentity: View {
    let room: LiveModel
    var translatesTitle = true
    @Environment(\.displayScale) private var displayScale
    private var isDirectStream: Bool { DirectStreamPlatformIdentity.isDirectStream(room.liveType) }

    var body: some View {
        if translatesTitle && !isDirectStream {
            identity.roomTitleTranslationTask(room.roomTitle)
        } else {
            identity
        }
    }

    private var identity: some View {
        HStack(spacing: 14) {
            Group {
                if room.userHeadImg.isEmpty {
                    avatarPlaceholder
                } else {
                    KFImage.tvListThumbnail(url: URL(string: room.userHeadImg), size: CGSize(width: 48, height: 48),
                                            displayScale: displayScale)
                        .placeholder { avatarPlaceholder }
                        .resizable()
                }
            }
            .scaledToFill()
            .frame(width: 48, height: 48)
            .clipShape(Circle())
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if !room.userName.isEmpty {
                    TVPlayerName(name: room.userName, font: .systemFont(ofSize: 38, weight: .semibold))
                }
                let title = isDirectStream ? DirectStreamPlatformIdentity.displayName
                    : (translatesTitle ? RoomTitleTranslationService.shared.displayTitle(for: room.roomTitle) : room.roomTitle)
                if !title.isEmpty {
                    Text(verbatim: title)
                        .font(.system(size: 24))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                }
            }
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
    }
    private var avatarPlaceholder: some View {
        Image(systemName: isDirectStream ? TVPlatformIconProvider.directStreamSymbol : "person.crop.circle.fill")
            .resizable()
            .foregroundStyle(.white.opacity(0.7))
    }
}

private struct TVPlayerGlassModifier<GlassShape: Shape>: ViewModifier {
    let shape: GlassShape
    let interactive: Bool

    func body(content: Content) -> some View {
        if #available(tvOS 26.0, *) {
            let glass = Glass.regular.tint(.black.opacity(0.45)).interactive(interactive)
            content.glassEffect(glass, in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
    }
}

private struct TVPlayerMediaTextModifier: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .shadow(color: .black.opacity(0.85), radius: 3, y: 1)
            .background {
                if contrast == .increased {
                    Color.clear
                        .tvPlayerGlass(in: Capsule(), interactive: false)
                        .padding(.horizontal, -4)
                        .padding(.vertical, -2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

struct TVPlayerName: View {
    let name: String
    let font: UIFont
    var maximumWidth: CGFloat? = nil

    var body: some View {
        let displayName = BracketSafeName(name)
        let idealWidth = ceil((displayName.fullTitle as NSString).size(withAttributes: [.font: font]).width)
        Text(verbatim: displayName.fullTitle)
            .font(Font(font))
            .lineLimit(1)
            .hidden()
            .frame(maxWidth: max(0, min(idealWidth, maximumWidth ?? idealWidth)))
            .overlay {
                GeometryReader { geometry in
                    let fitted = displayName.title { candidate in
                        (candidate as NSString).size(withAttributes: [.font: font]).width <= geometry.size.width + 0.5
                    }
                    Text(verbatim: fitted)
                        .font(Font(font))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
                .allowsHitTesting(false)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: name))
    }
}
