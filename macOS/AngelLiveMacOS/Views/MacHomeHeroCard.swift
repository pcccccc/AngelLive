import AngelLiveCore
import AngelLiveDependencies
import Kingfisher
import SwiftUI

struct MacHomeHeroCard: View {
    @Environment(PluginAvailabilityService.self) private var pluginAvailability
    @Environment(\.displayScale) private var displayScale
    let entry: HomeBannerEntry
    let width: CGFloat
    let height: CGFloat

    private var preferredImageURL: URL? {
        // Banner 是插件为首页焦点位专门提供的图，优先级应高于普通房间封面。
        entry.banner.imageURL ?? roomCoverURL
    }

    private var fallbackImageURL: URL? {
        guard preferredImageURL != roomCoverURL else { return nil }
        return roomCoverURL
    }

    private var room: LiveModel? {
        guard case .room(let room) = entry.banner.target else { return nil }
        return room
    }

    private var roomCoverURL: URL? {
        guard let room, !room.roomCover.isEmpty else { return nil }
        return URL(string: room.roomCover)
    }

    private var usesSidePanel: Bool {
        width >= MacHomeHeroMetrics.sidePanelMinimumWidth
    }

    private var mediaWidth: CGFloat {
        usesSidePanel ? height * 16 / 9 : width
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(
            cornerRadius: MacHomeHeroMetrics.cornerRadius,
            style: .continuous
        )
    }

    private var bannerTitle: String? {
        meaningfulText(entry.banner.title)
    }

    private var translatableBannerRoomTitle: String? {
        guard let room, !room.isHostProvided,
              let bannerTitle,
              matchesVisibleText(room.roomTitle, bannerTitle) else {
            return nil
        }
        return room.roomTitle
    }

    @ViewBuilder
    private var bannerTitleView: some View {
        if let roomTitle = translatableBannerRoomTitle {
            TranslatedRoomTitle(roomTitle)
        } else if let bannerTitle {
            Text(bannerTitle)
        }
    }

    private var displayedRoomUserName: String? {
        guard let room, let value = meaningfulText(room.userName) else { return nil }
        guard !matchesVisibleText(value, bannerTitle) else { return nil }
        return value
    }

    private var bannerBadgeText: String? {
        guard let value = meaningfulText(entry.banner.badge) else { return nil }
        guard !matchesVisibleText(value, bannerTitle),
              !matchesVisibleText(value, displayedRoomUserName) else { return nil }
        return value
    }

    private var bannerSubtitle: String? {
        guard let value = meaningfulText(entry.banner.subtitle) else { return nil }
        guard !matchesVisibleText(value, bannerTitle),
              !matchesVisibleText(value, displayedRoomUserName),
              !matchesVisibleText(value, bannerBadgeText) else { return nil }
        return value
    }

    private var actionTitle: String {
        switch entry.banner.target {
        case .room:
            return "立即观看"
        case .category:
            return "查看分类"
        }
    }

    private var actionSymbol: String {
        switch entry.banner.target {
        case .room:
            return "play.fill"
        case .category:
            return "rectangle.grid.2x2.fill"
        }
    }

    var body: some View {
        Group {
            if usesSidePanel {
                sidePanelLayout
            } else {
                compactLayout
            }
        }
        .frame(width: width, height: height)
        .background(AppConstants.Colors.secondaryBackground, in: cardShape)
        .clipShape(cardShape)
        .overlay {
            cardShape
                .strokeBorder(
                    AppConstants.Colors.separator.opacity(0.35),
                    lineWidth: 0.5
                )
        }
        .shadow(color: .black.opacity(0.22), radius: 16, x: 0, y: 8)
        .contentShape(cardShape)
    }

    private var sidePanelLayout: some View {
        HStack(spacing: 0) {
            heroImage
                .frame(width: mediaWidth, height: height)
                .clipped()

            heroInformationPanel
                .frame(width: width - mediaWidth, height: height)
                .background {
                    ZStack {
                        AppConstants.Colors.secondaryBackground
                        Color.primary.opacity(0.035)
                    }
                }
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(AppConstants.Colors.separator.opacity(0.5))
                        .frame(width: 1)
                }
        }
    }

    private var compactLayout: some View {
        ZStack(alignment: .bottomLeading) {
            heroImage
            .frame(width: width, height: height)

            LinearGradient(
                colors: [.clear, .black.opacity(0.15), .black.opacity(0.8)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(width: width, height: height)

            VStack(alignment: .leading, spacing: 7) {
                bannerBadge
                if bannerTitle != nil {
                    bannerTitleView
                        .font(.largeTitle.bold())
                        .lineLimit(2)
                }
                if let bannerSubtitle {
                    Text(bannerSubtitle)
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(2)
                }
                HStack(spacing: 4) {
                    Text("来自")
                    platformSourceLabel
                }
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.72))
            }
            .foregroundStyle(.white)
            .padding(28)
            .padding(.trailing, 80)
            .frame(width: width, height: height, alignment: .bottomLeading)
        }
        .frame(width: width, height: height)
        .clipped()
    }

    private var heroImage: some View {
        MacHomeHeroRemoteImage(
            url: preferredImageURL,
            fallbackURL: fallbackImageURL,
            liveType: entry.liveType,
            targetSize: CGSize(width: mediaWidth, height: height)
        )
    }

    private var heroInformationPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let room, let displayedRoomUserName {
                HStack(alignment: .center, spacing: 10) {
                    RemoteAvatarView(url: URL(string: room.userHeadImg), size: 42, liveType: room.liveType) {
                        Circle()
                            .fill(.quaternary)
                            .overlay {
                                Image(systemName: "person.fill")
                                    .foregroundStyle(.secondary)
                            }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayedRoomUserName)
                            .font(.headline)
                            .lineLimit(1)
                        if let watchedCount = room.liveWatchedCount, !watchedCount.isEmpty {
                            Text("\(watchedCount) 人正在观看")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }

            bannerBadge

            if bannerTitle != nil {
                bannerTitleView
                    .font(.title2.weight(.bold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let bannerSubtitle {
                Text(bannerSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                platformSourceLabel

                Spacer(minLength: 4)

                Label(actionTitle, systemImage: actionSymbol)
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        }
        .padding(22)
    }

    @ViewBuilder
    private var bannerBadge: some View {
        if let bannerBadgeText {
            Text(bannerBadgeText)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.accentColor.opacity(0.18), in: Capsule())
                .foregroundStyle(Color.accentColor)
        }
    }

    private var platformSourceLabel: some View {
        HStack(spacing: 6) {
            if let image = MacPlatformIconProvider.tabImage(
                for: entry.liveType,
                catalogRevision: pluginAvailability.catalogRevision,
                pixelSize: max(1, Int(ceil(16 * displayScale)))
            ) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 16, height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            } else {
                Image(systemName: "puzzlepiece.extension")
            }

            Text(entry.pluginDisplayName)
                .lineLimit(1)
        }
    }

    private func meaningfulText(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "-" else { return nil }
        return trimmed
    }

    private func matchesVisibleText(_ value: String, _ other: String?) -> Bool {
        guard let other else { return false }
        return comparisonKey(value) == comparisonKey(other)
    }

    private func comparisonKey(_ value: String) -> String {
        value
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: .current
            )
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
    }
}

private struct MacHomeHeroRemoteImage: View {
    let url: URL?
    let fallbackURL: URL?
    let liveType: LiveType
    let targetSize: CGSize

    @Environment(\.displayScale) private var displayScale

    private var downsamplingSize: CGSize {
        let headroom: CGFloat = 1.1
        return CGSize(
            width: max(targetSize.width, 1) * headroom,
            height: max(targetSize.height, 1) * headroom
        )
    }

    var body: some View {
        if let url {
            KFImage.pluginURL(url, liveType: liveType)
                .loadDiskFileSynchronously(false)
                .backgroundDecode()
                .cancelOnDisappear(true)
                .setProcessor(DownsamplingImageProcessor(size: downsamplingSize))
                .scaleFactor(displayScale)
                .cacheOriginalImage()
                .pluginAlternativeSources(fallbackURL.map { [$0] } ?? [], liveType: liveType)
                .placeholder { placeholder }
                .fade(duration: 0.2)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        Rectangle()
            .fill(AppConstants.Colors.placeholderGradient())
            .overlay {
                Image(systemName: "play.rectangle.fill")
                    .font(.system(size: 58))
                    .foregroundStyle(.secondary)
            }
    }
}
