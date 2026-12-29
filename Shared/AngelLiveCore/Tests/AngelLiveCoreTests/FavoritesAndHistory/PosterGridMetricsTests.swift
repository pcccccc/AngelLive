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

    @Test("手机、横屏与分屏在各密度下按相同的外轨和列间距等分", arguments: PlatformGridDensity.allCases)
    func posterRows(_ density: PlatformGridDensity) {
        let step = density == .comfortable ? 0 : density == .standard ? 1 : 2
        let cases: [([CGFloat], Bool, Bool, Int)] = [
            ([320, 375, 390, 393, 402, 413.9, 414, 428, 430, 440], false, false, 2),
            ([667, 734, 812, 844, 852, 874, 896, 926, 932, 956], false, true, 3),
            ([320, 375, 507, 694, 719.5], true, false, 3),
            ([720, 744, 768, 810, 820, 834, 1024, 1099.5], true, false, 4),
            ([1100, 1112, 1133, 1180, 1194, 1210, 1366, 1376], true, true, 5)
        ]
        for (widths, pad, landscape, base) in cases {
            for width in widths {
                for accessible in [false, true] {
                    let grid = PosterGridMetrics(containerWidth: width, isPad: pad, isLandscape: landscape,
                                                 density: density, isAccessibilityCategory: accessible)
                    let count = accessible && !pad && !landscape ? 2 : base + step
                    let margin: CGFloat = width >= 414 ? 20 : 16
                    #expect(grid.columns == count)
                    #expect(grid.horizontalPadding == margin)
                    #expect(grid.interitemSpacing == 12)
                    let budget = width - 2 * margin - 12 * CGFloat(count - 1)
                    #expect(grid.itemWidth == budget / CGFloat(count))
                }
            }
        }
    }

    @Test("分屏逐像素验证两至七列均能放下且外轨对齐", arguments: [2, 3])
    func pixelAlignedRows(_ scale: Int) {
        for pixels in (320 * scale)...(1376 * scale) {
            let width = CGFloat(pixels) / CGFloat(scale)
            let margin = pixels >= 414 * scale ? 20 : 16
            for count in 2...7 {
                let row = RoomGridRowMetrics(containerWidth: width, horizontalPadding: CGFloat(margin),
                                             columns: count, minimumSpacing: 12, displayScale: CGFloat(scale))
                let budget = pixels - scale * (2 * margin + (count - 1) * 12)
                #expect(row.itemWidth == CGFloat(budget / count) / CGFloat(scale))
                #expect((12...13).contains(row.spacing))
                let total = CGFloat(count) * row.itemWidth + CGFloat(count - 1) * row.spacing + CGFloat(2 * margin)
                #expect(abs(total - width) < 0.0001)
            }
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
        #expect(wide.columns == 2 && wide.itemWidth == 194)
        #expect(wide.horizontalPadding == 20 && wide.interitemSpacing == 12)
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
        #expect(Header.sortIconSize == 12 && Header.sortSpacing == 4 && Header.sortTitleSize == 14)
        #expect(Header.liveDotDiameter == 6 && Header.liveSpacing == 6)
        #expect(Header.liveTitleSize == 15 && Header.liveCountSize == 14 && Header.liveTimeSize == 13)
        #expect(Bar.titleSize > Header.liveTitleSize && Header.liveTitleSize > LiveRoomCardMetrics.titleSize)
        #expect(Bar.indicatorOffset + Header.liveHeaderTop == 16)
        #expect(Header.liveHeaderBottom == 12)
        #expect(Header.liveHeaderHeight == Header.hitHeight)
        #expect(Header.liveHeaderHeight - Header.liveHeaderTop - Header.liveHeaderBottom == 18)
    }

    @Test("收藏全局页头只收回分段文字上沿留白，直播与同行排序等高")
    func favoriteSingleRowHeader() {
        typealias Header = FavoritePosterHeaderMetrics
        typealias Bar = CategoryBarMetrics
        let live = Header.Layout.segmentsOnly
        let single = Header.Layout.inlineSort
        #expect(Header.segmentTopTrim == 11)
        #expect((0...2).contains((Bar.height - Bar.titleSize) / 2 - Header.segmentTopTrim))
        #expect((13...15).contains(24.67 - Header.segmentTopTrim))
        #expect(live.height() == 29)
        #expect(single.height() == live.height())
        #expect(single.height(filterRowHeight: 96) == live.height())
        #expect(single.height() + Header.segmentTopTrim == Bar.height)
        #expect(Bar.indicatorOffset + single.posterTopInset == 14)
        #expect(Bar.indicatorOffset + Header.liveHeaderTop == 16)
    }

    @Test("收藏双行筛选保留两侧 14pt 留白，窄屏换行按实际内容增高")
    func favoriteTwoRowHeader() {
        typealias Header = FavoritePosterHeaderMetrics
        let dual = Header.Layout.filterRow
        let single = Header.Layout.inlineSort
        let touchPadding = (Header.hitHeight - Header.filterHeight) / 2
        #expect(dual.height() == 79)
        #expect(dual.height() - single.height() == Header.segmentSpacing + Header.hitHeight)
        #expect(CategoryBarMetrics.indicatorOffset + Header.segmentSpacing + touchPadding == 14)
        #expect(touchPadding + dual.posterTopInset == 14)
        #expect(dual.height() + dual.posterTopInset - single.height() - single.posterTopInset == 46)
        #expect(dual.height(filterRowHeight: 96) == 131)
    }

    @Test("分栏只在有选择时显示底线，列表滚动到底仍有额外留白")
    func categoryChoices() {
        #expect(!CategoryBarMetrics.showsIndicator(itemCount: 0))
        #expect(!CategoryBarMetrics.showsIndicator(itemCount: 1))
        #expect(CategoryBarMetrics.showsIndicator(itemCount: 2))
        #expect(CategoryBarMetrics.showsIndicator(itemCount: 20))
        #expect(CategoryBarMetrics.gridBottomInset == 20)
    }

    @Test("直播卡片由头像和两行文字中较高者决定行高，紧凑布局同样保留封面间距")
    func liveCardHeight() {
        typealias Card = LiveRoomCardMetrics
        #expect(Card.infoSpacing == 8 && Card.avatarSize == 32 && Card.titleSize == 14)
        let cover: CGFloat = 192.5 * 9 / 16
        for compact in [false, true] {
            let small = Card.height(coverHeight: cover, titleLineHeight: 13.2, subtitleLineHeight: 11.1, compact: compact)
            #expect(small == ceil(cover) + 8 + (compact ? 28 : 32))
            let large = Card.height(coverHeight: cover, titleLineHeight: 31.1, subtitleLineHeight: 26.3, compact: compact)
            #expect(large == ceil(cover) + 8 + 32 + 2 + 27)
        }
    }

    @Test("搜索框、平台栏与首组共用可见间距，首排海报保持完整，组内间距小于组间")
    func searchProximity() {
        typealias Search = SearchResultMetrics
        #expect(Search.platformHitHeight == 44 && Search.posterRadius == 14)
        let menuInset = (Search.platformHitHeight - 17) / 2
        #expect(10 + Search.platformTopInset(belowPicker: false, labelSize: 17) + menuInset == 14)
        #expect(Search.platformTopInset(belowPicker: true, labelSize: 17) + menuInset == 14)
        #expect(menuInset + Search.contentTopInset(belowPlatform: true, labelSize: 17) == 14)
        #expect(Search.contentTopInset(belowPlatform: false, labelSize: 17) == 14)
        #expect(Search.contentTopInset(belowPlatform: true, labelSize: 48) == 14)
        #expect(Search.liveRowSpacing == 16 && Search.sectionSpacing == 26)
        #expect(Search.liveRowSpacing < Search.sectionSpacing)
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
