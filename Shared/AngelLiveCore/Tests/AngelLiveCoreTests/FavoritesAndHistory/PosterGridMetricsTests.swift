import Foundation
import Testing
@testable import AngelLiveCore

@Suite("海报网格与焦点间距")
struct PosterGridMetricsTests {
    @Test(arguments: [PlatformGridDensity.comfortable, .standard, .compact])
    func responsiveColumns(_ density: PlatformGridDensity) {
        let offset = density == .comfortable ? 0 : density == .standard ? 1 : 2
        let cases: [(CGFloat, Bool, Bool, Int)] = [
            (390, false, false, 2), (844, false, true, 3),
            (500, true, false, 3), (719, true, true, 3),
            (720, true, false, 4), (1099, true, false, 4), (1100, true, true, 5)
        ]
        for (width, pad, landscape, base) in cases {
            let grid = PosterGridMetrics(containerWidth: width, isPad: pad, isLandscape: landscape,
                                         density: density, isAccessibilityCategory: false)
            #expect(grid.columns == base + offset)
            #expect((16...18).contains(grid.lineSpacing))
            let count = CGFloat(grid.columns)
            let total = grid.itemWidth * count + grid.interitemSpacing * (count - 1) + 2 * grid.horizontalPadding
            #expect(abs(total - width) < 0.001)
        }
        let accessible = PosterGridMetrics(containerWidth: 320, isPad: false, isLandscape: false,
                                           density: density, isAccessibilityCategory: true)
        #expect(accessible.columns == 2)
        #expect(!accessible.compact)
    }

    @Test func desktopDensity() {
        #expect(PlatformGridDensity.comfortable.macPosterCardWidths == 180...230)
        #expect(PlatformGridDensity.standard.macPosterCardWidths == 144...184)
        #expect(PlatformGridDensity.compact.macPosterCardWidths == 116...150)
        for density in [PlatformGridDensity.comfortable, .standard, .compact] {
            #expect((20...22).contains(density.macPosterSpacing.vertical))
        }
    }

    @Test("分栏、搜索、收藏与历史按实际宽度共用外边距，旋转和分屏不依赖设备型号")
    func adaptivePageMargins() {
        let cases: [(CGFloat, CGFloat)] = [
            (320, 16), (390, 16), (413.9, 16), (414, 20), (440, 20), (844, 20), (1194, 20)
        ]
        for (width, margin) in cases {
            #expect(PosterGridMetrics.pageMargin(for: width) == margin)
            for density in [PlatformGridDensity.comfortable, .standard, .compact] {
                for pad in [false, true] {
                    let grid = PosterGridMetrics(containerWidth: width, isPad: pad, isLandscape: width > 700,
                                                 density: density, isAccessibilityCategory: false)
                    #expect(grid.horizontalPadding == margin)
                    let lastEdge = margin + CGFloat(grid.columns) * grid.itemWidth
                        + CGFloat(grid.columns - 1) * grid.interitemSpacing
                    #expect(abs(width - lastEdge - margin) < 0.001)
                }
            }
        }
    }

    @Test("搜索与历史沿用手机密度，舒展两列与默认三列保留相同外轨")
    func portraitPhoneColumns() {
        func metrics(_ density: PlatformGridDensity, accessible: Bool = false) -> PosterGridMetrics {
            PosterGridMetrics(containerWidth: 440, isPad: false, isLandscape: false, density: density,
                              isAccessibilityCategory: accessible)
        }
        let standard = metrics(PlatformAppearanceSnapshot().liveRoomDensity(for: .phone))
        #expect(standard.columns == 3 && abs(standard.itemWidth - 376.0 / 3) < 0.001)
        #expect(standard.horizontalPadding == 20 && standard.interitemSpacing == 12)
        let wide = metrics(.comfortable)
        #expect(wide.columns == 2 && wide.itemWidth == 193)
        #expect(wide.horizontalPadding == 20 && wide.interitemSpacing == 14)
        #expect(metrics(.compact).columns == 4)
        #expect(metrics(.standard, accessible: true).columns == 2)
        #expect(metrics(.compact, accessible: true).columns == 2)
    }

    @Test("文字组按两行标题测高，单行标题的副文紧跟标题")
    func metadataBlock() {
        let card = PosterCardMetrics.standard
        #expect(card.metadataSpacing == 3 && card.infoSpacing == 8)
        #expect(card.metadataHeight(titleLineHeight: 17.2, subtitleLineHeight: 14.3) == 54)
        #expect(card.minimumWidthForSourceSuffix == 160)
        let tv = PosterCardMetrics.television
        #expect(tv.metadataSpacing == 5 && tv.infoSpacing == 18)
        #expect(tv.metadataHeight(titleLineHeight: 31, subtitleLineHeight: 28) == 95)
        #expect(tv.minimumWidthForSourceSuffix == nil)
        #expect(TVPosterLayout.posterRowSpacing == 56)
    }

    @Test("角标与续播轨在圆角内，微小进度有最小可见长度且不超过底轨")
    func posterOverlays() {
        let card = PosterCardMetrics.standard
        #expect(card.scrimHeight == 44 && card.horizontalInset == 8 && card.bottomInset == 6)
        #expect(card.trackHeight == 3 && card.badgeToTrackSpacing == 6)
        let tv = PosterCardMetrics.television
        #expect(tv.scrimHeight == 76 && tv.horizontalInset == 14 && tv.bottomInset == 12)
        #expect(tv.trackHeight == 5 && tv.badgeToTrackSpacing == 10)
        for metrics in [card, tv] {
            #expect(metrics.watchedWidth(fraction: 0.001, trackWidth: 100) == (metrics == card ? 6 : 10))
            #expect(metrics.watchedWidth(fraction: 0.001, trackWidth: 4) == 4)
            #expect(metrics.watchedWidth(fraction: 0.5, trackWidth: 100) == 50)
            #expect(metrics.watchedWidth(fraction: 1, trackWidth: 100) == 100)
            for value in [Double.nan, .infinity, -1, 0, 1.01] {
                #expect(metrics.watchedWidth(fraction: value, trackWidth: 100) == 0)
            }
        }
    }

    @Test("收藏分类标题和标识顺序稳定，短底线与二级筛选按视觉边缘留白")
    func favoriteHeader() {
        #expect(FavoriteContentSegment.allCases.map(\.id) == ["live", "onDemand"])
        #expect(FavoriteContentSegment.allCases.map(\.displayTitle) == ["直播", "影视与短剧"])
        typealias Header = FavoritePosterHeaderMetrics
        let outset = (Header.hitHeight - Header.filterHeight) / 2
        typealias Bar = CategoryBarMetrics
        #expect(Bar.height == 40 && Bar.titleSize == 17 && Bar.itemSpacing == 24)
        #expect(Bar.indicatorWidth == 20 && Bar.indicatorHeight == 3.5 && Bar.indicatorOffset == 2)
        let titleToLine = (Bar.height - Bar.titleSize) / 2 - Bar.indicatorHeight - Bar.indicatorOffset
        #expect(titleToLine == 6)
        #expect(Header.hitHeight == 44 && Header.filterHeight == 32)
        #expect(Bar.indicatorOffset + Header.segmentSpacing + outset == 14)
        #expect(Header.gridTopInset + outset == 14)
        #expect(Bar.indicatorOffset + Bar.gridTopInset == 14)
        let liveInset = (Header.liveHeaderHeight - 20) / 2
        #expect(Bar.indicatorOffset + Header.liveHeaderInset + liveInset == 16)
        #expect(liveInset == 12)
    }

    @Test func focusedTelevisionPosterFits() {
        let width = TVPosterLayout.cardWidth(in: 1760)
        let height = width / OnDemandListProfile.posterAspectRatio
        #expect(TVPosterLayout.posterGridColumns == 6)
        #expect(width == 256 && height == 384)
        #expect(TVPosterLayout.cardWidth(in: 1600) * 6 + TVPosterLayout.posterCardSpacing * 5 <= 1600)
        #expect(width * 0.08 < TVPosterLayout.posterCardSpacing)
        #expect(height * 0.04 < TVPosterLayout.posterInfoSpacing)
        #expect(height * 0.04 + TVPosterLayout.posterFocusOffset < TVPosterLayout.posterRowSpacing)
    }
}
