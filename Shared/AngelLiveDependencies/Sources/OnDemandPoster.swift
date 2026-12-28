import AngelLiveCore
import Kingfisher
import SwiftUI

private struct PosterProgressRequest: Equatable {
    let id: String
    let revision: UInt
}

/// 网格、骨架和电视焦点卡片共享同一封面与文字行框。宿主只负责封面交互。
public struct OnDemandPoster<Cover: View>: View {
    private let room: LiveModel?
    private let progress: OnDemandFavoriteProgressSummary?
    private let showsSource: Bool
    private let loadsProgress: Bool
    private let radius: CGFloat
    private let metrics: PosterCardMetrics
    private let twoLineMetadataBlockHeight: CGFloat
    private let titleFont: Font
    private let subtitleFont: Font
    private let focusOffset: CGFloat
    private let cover: (OnDemandPosterArtwork) -> Cover
    @State private var localProgress: OnDemandFavoriteProgressSummary?

    public init(room: LiveModel?, progress: OnDemandFavoriteProgressSummary? = nil,
                showsSource: Bool = false, loadsProgress: Bool = true,
                radius: CGFloat = 12, metrics: PosterCardMetrics = .standard,
                twoLineMetadataBlockHeight: CGFloat,
                titleFont: Font = .subheadline.weight(.semibold), subtitleFont: Font = .caption,
                focusOffset: CGFloat = 0,
                @ViewBuilder cover: @escaping (OnDemandPosterArtwork) -> Cover) {
        self.room = room
        self.progress = progress
        self.showsSource = showsSource
        self.loadsProgress = loadsProgress
        self.radius = radius
        self.metrics = metrics
        self.twoLineMetadataBlockHeight = twoLineMetadataBlockHeight
        self.titleFont = titleFont
        self.subtitleFont = subtitleFont
        self.focusOffset = focusOffset
        self.cover = cover
    }

    public var body: some View {
        let summary = progress ?? (loadsProgress ? localProgress : nil)
        let profile = room.map { OnDemandListProfile.profile(forCategory: PlatformHostBehavior.resolvedContentCategory(for: $0)) }
        let badge = room.flatMap { profile?.badgeText(for: $0) }
        let request = !loadsProgress || progress != nil ? nil : room.map {
            PosterProgressRequest(id: $0.id, revision: OnDemandProgressLookup.shared.presentationRevision)
        }
        let source = room.flatMap { $0.liveType == .placeholder ? nil : LiveParseTools.getLivePlatformName($0.liveType) }
        let shortSubtitle = room.flatMap {
            profile?.subtitleText(for: $0, progressSummary: summary, platformDisplayName: source,
                                  includesPlatformName: showsSource, displayedBadge: badge, compact: true)
        }
        VStack(alignment: .leading, spacing: metrics.infoSpacing) {
            cover(OnDemandPosterArtwork(room: room, radius: radius, badge: badge,
                                        fraction: summary?.fractionWatched, metrics: metrics))
            VStack(alignment: .leading, spacing: metrics.metadataSpacing) {
                Text(verbatim: room?.roomTitle ?? "作品主标题")
                    .font(titleFont)
                    .foregroundStyle(.primary)
                    .lineLimit(OnDemandListProfile.posterTitleLineLimit)
                ViewThatFits(in: .horizontal) {
                    if showsSource, let room, let minimum = metrics.minimumWidthForSourceSuffix,
                       let full = profile?.subtitleText(for: room, progressSummary: summary, platformDisplayName: source,
                                                        includesPlatformName: true, displayedBadge: badge),
                       full != shortSubtitle {
                        Text(verbatim: full)
                            .fixedSize()
                            .frame(minWidth: minimum, alignment: .leading)
                    }
                    Text(verbatim: shortSubtitle ?? (room == nil ? "副信息" : " "))
                        .minimumScaleFactor(0.8)
                }
                .font(subtitleFont)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(OnDemandListProfile.posterSubtitleLineLimit)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: twoLineMetadataBlockHeight, alignment: .topLeading)
            .redacted(reason: room == nil ? .placeholder : [])
            .offset(y: focusOffset)
        }
        .accessibilityHidden(room == nil)
        .task(id: request) {
            // 收藏由整页批量加载，列表、首页与混合搜索只查询可见卡片。
            guard let room, request != nil else { return }
            let value = await OnDemandProgressLookup.shared.summaryAsync(for: room)
            guard !Task.isCancelled else { return }
            localProgress = value
        }
    }
}

public struct OnDemandPosterArtwork: View {
    fileprivate let room: LiveModel?
    fileprivate let radius: CGFloat
    fileprivate let badge: String?
    fileprivate let fraction: Double?
    fileprivate let metrics: PosterCardMetrics
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var scheme

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Rectangle()
            .fill(Color.secondary.opacity(room == nil ? 0.22 : 0.12))
            .aspectRatio(OnDemandListProfile.posterAspectRatio, contentMode: .fit)
            .overlay {
                if let room, !room.roomCover.isEmpty, let url = URL(string: room.roomCover) {
                    GeometryReader { proxy in
                        KFImage.pluginURL(url, liveType: room.liveType)
                            .setProcessor(DownsamplingImageProcessor(size: proxy.size))
                            .scaleFactor(displayScale)
                            .loadDiskFileSynchronously(false)
                            .backgroundDecode()
                            .cancelOnDisappear(true)
                            .resizable()
                            .scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .clipped()
                    }
                }
            }
            .overlay(alignment: .bottom) {
                let progress = fraction.flatMap { $0 > 0 && $0 <= 1 ? $0 : nil }
                if badge != nil || progress != nil {
                    LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
                        .frame(height: metrics.scrimHeight)
                        .overlay(alignment: .bottomLeading) {
                            VStack(alignment: .leading, spacing: metrics.badgeToTrackSpacing) {
                                if let badge {
                                    Text(verbatim: badge)
                                        .font(metrics == .television ? .system(size: 23, weight: .semibold) : .caption2.weight(.semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                        .padding(.horizontal, metrics == .television ? 12 : 7)
                                        .padding(.vertical, metrics == .television ? 4 : 2)
                                        .background(.black.opacity(0.52), in: Capsule())
                                }
                                if let progress {
                                    Capsule().fill(.white.opacity(0.28))
                                        .frame(height: metrics.trackHeight)
                                        .overlay {
                                            GeometryReader { track in
                                                Capsule().fill(Color.accentColor)
                                                    .frame(width: metrics.watchedWidth(fraction: progress, trackWidth: track.size.width))
                                            }
                                        }
                                }
                            }
                            .padding(.horizontal, metrics.horizontalInset)
                            .padding(.bottom, metrics.bottomInset)
                        }
                        .allowsHitTesting(false)
                }
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(scheme == .dark ? .white.opacity(0.10) : Color.primary.opacity(0.08),
                                   lineWidth: 1 / displayScale)
            }
    }
}
