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
