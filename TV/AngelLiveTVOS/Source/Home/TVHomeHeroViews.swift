import AngelLiveCore
import AngelLiveDependencies
import SharedAssets
import SwiftUI

@Animatable
struct TVHomeHeroArtworkPages: View {
    var progress: CGFloat
    @AnimatableIgnored var origin: CGFloat
    @AnimatableIgnored var entry: HomeBannerEntry
    @AnimatableIgnored var previousEntry: HomeBannerEntry?
    @AnimatableIgnored var artworkProcessor: TVHomeArtworkProcessor?
    @AnimatableIgnored var viewportSize: CGSize
    @AnimatableIgnored var reduceMotion: Bool

    var body: some View {
        let distinctPrevious = previousEntry.flatMap { $0.id == entry.id ? nil : $0 }
        let entries = [distinctPrevious, entry].compactMap { $0 }
        let fraction = distinctPrevious == nil || reduceMotion ? 1 : min(abs(progress - origin), 1)
        ZStack {
            ForEach(entries) { page in
                let isCurrent = page.id == entry.id
                let depth = isCurrent ? 1 - fraction : fraction
                // 保留不透明底图，避免两图同时半透明时透出黑底。
                TVHomeHeroArtwork(entry: page, processor: artworkProcessor)
                    .frame(width: viewportSize.width, height: viewportSize.height)
                    .scaleEffect(reduceMotion ? 1 : 1.10 - 0.012 * depth)
                    .opacity(isCurrent ? Double(fraction) : 1)
                    .transition(.identity)
                    .zIndex(isCurrent ? 1 : 0)
            }
        }
        .frame(width: viewportSize.width, height: viewportSize.height)
        .clipped()
    }
}

private extension View {
    func tvHomeHeroTextShadow() -> some View {
        shadow(
            color: .black.opacity(0.48),
            radius: 6,
            x: 0,
            y: 2
        )
    }
}

struct TVHomeHeroArtwork: View {
    let entry: HomeBannerEntry?
    let processor: TVHomeArtworkProcessor?

    private var roomCoverURL: URL? {
        guard let entry, case .room(let room) = entry.banner.target, !room.roomCover.isEmpty else {
            return nil
        }
        return URL(string: room.roomCover)
    }

    var body: some View {
        ZStack {
            TVHomeHeroArtworkPlaceholder()

            if let processor {
                if let entry, let url = TVHomeArtworkFilter.artworkURL(for: entry) {
                    artworkImage(url, liveType: entry.liveType, processor: processor)
                        .resizable()
                        .scaledToFill()
                        .transition(.identity)
                }
            } else {
                if let roomCoverURL {
                    KFImage.pluginURL(roomCoverURL, liveType: entry?.liveType)
                        .resizable()
                        .scaledToFill()
                        .transition(.identity)
                }
                if let imageURL = entry?.banner.imageURL {
                    KFImage.pluginURL(imageURL, liveType: entry?.liveType)
                        .placeholder { Color.clear }
                        .resizable()
                        .scaledToFill()
                        .transition(.identity)
                }
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }

    private func artworkImage(_ url: URL, liveType: LiveType, processor: TVHomeArtworkProcessor) -> KFImage {
        let image = KFImage.pluginURL(url, liveType: liveType)
        let fallback = roomCoverURL.flatMap { $0 == url ? nil : $0 }
        image.options.onlyLoadFirstFrame = true
        return image
            .pluginAlternativeSources(fallback.map { [$0] } ?? [], liveType: liveType)
            .setProcessor(processor)
            .serialize(by: TVHomeArtworkCacheSerializer.shared)
            .scaleFactor(1)
            .cacheOriginalImage()
            .visibleContentLoadingPolicy()
    }
}

private struct TVHomeHeroArtworkPlaceholder: View {
    var body: some View {
        // Keep missing or unavailable artwork distinct from a black frame.
        // The entry's own caption and playback action remain available above it.
        LinearGradient(
            colors: [Color.secondary.opacity(0.35), Color.secondary.opacity(0.12)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .background(Color.shared("sl-background"))
        .overlay {
            Image(systemName: "photo")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
        }
        .accessibilityHidden(true)
    }
}

struct TVHomeHeroScrim<Artwork: View>: View {
    let heroContentHeight: CGFloat
    @ViewBuilder let artwork: () -> Artwork

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let contrastBoost = colorSchemeContrast == .increased || reduceTransparency ? 0.10 : 0

        ZStack(alignment: .topLeading) {
            artwork()

            LinearGradient(
                colors: [.black.opacity(0.42), .clear],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: 120)
            .ignoresSafeArea()

            EllipticalGradient(
                stops: [
                    .init(color: .black.opacity(0.80 + contrastBoost), location: 0),
                    .init(color: .black.opacity(0.77 + contrastBoost), location: 0.20),
                    .init(color: .black.opacity(0.70 + contrastBoost), location: 0.40),
                    .init(color: .black.opacity(0.54 + contrastBoost), location: 0.60),
                    .init(color: .black.opacity(0.22 + contrastBoost * 0.5), location: 0.80),
                    .init(color: .black.opacity(0.03), location: 0.92),
                    .init(color: .clear, location: 1)
                ],
                center: UnitPoint(x: 0.03, y: 0.5),
                startRadiusFraction: 0,
                endRadiusFraction: 0.5
            )
            .frame(height: heroContentHeight)
            .scaleEffect(x: 1.45, y: 1.2, anchor: .topLeading)
            .offset(y: heroContentHeight * 0.20)
        }
        // 海报、占位和暗色遮罩一起淡出，底边直接露出下方内容行共用的画布。
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .white, location: 0),
                    .init(color: .white.opacity(0.72 - contrastBoost), location: 0.30),
                    .init(color: .white.opacity(0.14 - contrastBoost), location: 0.68),
                    .init(color: .clear, location: 1)
                ],
                startPoint: UnitPoint(x: 0.5, y: 0.74),
                endPoint: .bottom
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct TVHomeHeroContent: View {
    enum FocusedControl: Hashable {
        case previousBanner
        case primary
        case nextBanner
    }

    let entry: HomeBannerEntry
    let canPageBanners: Bool
    let showsControls: Bool
    let onPrimaryAction: () -> Void
    let onPreviousBanner: () -> Void
    let onNextBanner: () -> Void
    let onFocusChanged: (Bool) -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedControl: FocusedControl?

    private var primaryTitle: String {
        switch entry.banner.target {
        case .room: "立即观看"
        case .category: "查看分类"
        }
    }

    private var primarySymbol: String {
        switch entry.banner.target {
        case .room: "play.fill"
        case .category: "rectangle.grid.2x2.fill"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)

            ZStack(alignment: .bottomLeading) {
                ForEach([entry]) { captionEntry in
                    TVHomeHeroCaption(entry: captionEntry)
                        .transition(reduceMotion ? .identity : .opacity)
                }
            }

            HStack(spacing: 0) {
                if canPageBanners {
                    pagingFocusProxy(for: .previousBanner)
                }

                Button(action: onPrimaryAction) {
                    Label(primaryTitle, systemImage: primarySymbol)
                        .frame(minWidth: 164)
                }
                // 只淡出胶囊的绘制内容，保留货架向上返回的原生焦点目标。
                .buttonStyle(TVPillButtonStyle(
                    idleFill: reduceTransparency ? TVSurface.focusForeground : .white.opacity(0.18),
                    isVisible: showsControls
                ))
                .focusEffectDisabled()
                .focused($focusedControl, equals: .primary)
                .accessibilityLabel("\(primaryTitle)，\(entry.banner.title)")
                .accessibilityActions {
                    if canPageBanners {
                        Button("上一项", action: onPreviousBanner)
                        Button("下一项", action: onNextBanner)
                    }
                }

                if canPageBanners {
                    pagingFocusProxy(for: .nextBanner)
                }
            }
            .offset(x: canPageBanners ? -TVHomeMetrics.bannerFocusProxyWidth : 0)
            .padding(.top, 32)
        }
        .padding(.horizontal, TVLayout.horizontalSafeArea)
        .padding(.bottom, TVHomeMetrics.heroContentBottomInset)
        .defaultFocus($focusedControl, .primary)
        .onChange(of: focusedControl) { previousControl, newControl in
            onFocusChanged(newControl != nil)
            switch newControl {
            case .previousBanner:
                if previousControl == .primary { onPreviousBanner() }
                focusedControl = .primary
            case .nextBanner:
                if previousControl == .primary { onNextBanner() }
                focusedControl = .primary
            case .primary, nil:
                break
            }
        }
    }

    private func pagingFocusProxy(for control: FocusedControl) -> some View {
        Rectangle()
            .fill(.black.opacity(0.001))
            .frame(
                width: TVHomeMetrics.bannerFocusProxyWidth,
                height: TVHomeMetrics.bannerFocusProxyHeight
            )
            .contentShape(Rectangle())
            .focusable(focusedControl != nil)
            .focusEffectDisabled()
            .focused($focusedControl, equals: control)
            .accessibilityHidden(true)
    }
}

private struct TVHomeHeroCaption: View {
    let entry: HomeBannerEntry
    @ScaledMetric(relativeTo: .callout) private var sourceSize: CGFloat = 26
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 56
    @ScaledMetric(relativeTo: .body) private var detailSize: CGFloat = 30

    private var originalRoomTitle: String? {
        guard case .room(let room) = entry.banner.target else { return nil }
        let title = room.roomTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let bannerTitle = entry.banner.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !bannerTitle.isEmpty, title == bannerTitle else { return nil }
        return room.roomTitle
    }

    private var detailText: String? {
        if case .room(let room) = entry.banner.target {
            let name = room.userName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { return name }
        }
        let subtitle = entry.banner.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        return subtitle.flatMap { $0.isEmpty ? nil : $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("来自")
                    .foregroundStyle(.white.opacity(0.62))
                    .fixedSize()
                Text(entry.pluginDisplayName)
                    .foregroundStyle(SharedAssets.Colors.appAccent)
            }
            .font(.system(size: sourceSize, weight: .medium))
            .lineLimit(1)
            .frame(maxWidth: 820, alignment: .leading)
            .tvHomeHeroTextShadow()

            Group {
                if let originalRoomTitle {
                    TranslatedRoomTitle(originalRoomTitle)
                } else {
                    Text(entry.banner.title.isEmpty ? entry.pluginDisplayName : entry.banner.title)
                }
            }
                .font(.system(size: titleSize, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.82)
                .frame(maxWidth: 820, alignment: .leading)
                .padding(.top, 16)
                .tvHomeHeroTextShadow()

            if let detailText {
                Text(detailText)
                    .font(.system(size: detailSize, weight: .medium))
                    .foregroundStyle(.white.opacity(0.90))
                    .lineLimit(2)
                    .frame(maxWidth: 720, alignment: .leading)
                    .padding(.top, 12)
                    .tvHomeHeroTextShadow()
            }
        }
    }
}

struct TVHomePageIndicator: View {
    let entries: [HomeBannerEntry]
    let selectedID: String
    let progress: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var visibleEntries: ArraySlice<HomeBannerEntry> {
        guard entries.count > 7,
              let selectedIndex = entries.firstIndex(where: { $0.id == selectedID }) else {
            return entries[...]
        }
        let start = min(max(selectedIndex - 3, 0), entries.count - 7)
        return entries[start..<(start + 7)]
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "chevron.left")
            ForEach(visibleEntries) { entry in
                TVHomePageProgressCapsule(
                    isSelected: entry.id == selectedID,
                    progress: entry.id == selectedID ? progress : 0
                )
            }
            Image(systemName: "chevron.right")
        }
        .font(TVTypography.cardMeta)
        .foregroundStyle(.secondary)
        .frame(height: 34)
        .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: selectedID)
        .accessibilityElement()
        .accessibilityLabel("焦点内容")
        .accessibilityValue(pageDescription)
    }

    private var pageDescription: String {
        let index = entries.firstIndex(where: { $0.id == selectedID }).map { $0 + 1 } ?? 1
        return "第 \(index) 项，共 \(entries.count) 项"
    }
}

private struct TVHomePageProgressCapsule: View {
    let isSelected: Bool
    let progress: CGFloat

    private let capsuleWidth: CGFloat = 38
    private let capsuleHeight: CGFloat = 10

    private var clampedProgress: CGFloat {
        min(max(progress, 0), 1)
    }

    private var fillWidth: CGFloat {
        guard isSelected else { return 0 }
        return capsuleHeight
            + (capsuleWidth - capsuleHeight) * clampedProgress
    }

    var body: some View {
        RoundedRectangle(
            cornerRadius: capsuleHeight / 2,
            style: .continuous
        )
        .fill(.white.opacity(0.38))
        .overlay(alignment: .leading) {
            RoundedRectangle(
                cornerRadius: capsuleHeight / 2,
                style: .continuous
            )
            .fill(.white.opacity(0.92))
            .frame(width: fillWidth, height: capsuleHeight)
        }
        .frame(
            width: isSelected ? capsuleWidth : capsuleHeight,
            height: capsuleHeight
        )
        .clipShape(
            RoundedRectangle(
                cornerRadius: capsuleHeight / 2,
                style: .continuous
            )
        )
    }
}

struct TVHomeHeroLoadingContent: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Spacer()
            RoundedRectangle(cornerRadius: 8)
                .fill(.white.opacity(0.16))
                .frame(width: 640, height: 64)
            RoundedRectangle(cornerRadius: 8)
                .fill(.white.opacity(0.10))
                .frame(width: 420, height: 34)
            Capsule()
                .fill(.white.opacity(0.16))
                .frame(width: 228, height: TVLayout.defaultControlHeight)
        }
        .padding(.horizontal, TVLayout.horizontalSafeArea)
        .padding(.bottom, TVHomeMetrics.heroContentBottomInset)
        .redacted(reason: .placeholder)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("首页内容加载中")
    }
}

struct TVHomeEmptyHeroContent: View {
    let isRefreshing: Bool
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Spacer()
            Text("首页内容暂不可用")
                .font(.largeTitle.weight(.bold))
            Text("内容由已安装插件提供，你仍可从收藏或平台页面继续浏览。")
                .font(.title3)
                .foregroundStyle(.secondary)
                .tvReadableCopy()
            Button(action: retry) {
                if isRefreshing {
                    ProgressView()
                        .frame(minWidth: 180, minHeight: TVLayout.defaultControlHeight)
                } else {
                    Label("重新加载", systemImage: "arrow.clockwise")
                        .frame(minWidth: 180, minHeight: TVLayout.defaultControlHeight)
                }
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .disabled(isRefreshing)
            Spacer()
        }
        .padding(.horizontal, TVLayout.horizontalSafeArea)
    }
}
