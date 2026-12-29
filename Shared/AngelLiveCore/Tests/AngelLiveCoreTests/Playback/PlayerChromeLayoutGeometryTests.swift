import CoreGraphics
import Testing
@testable import AngelLiveCore

@Suite("PlayerChromeLayoutGeometry")
struct PlayerChromeLayoutGeometryTests {
    private typealias Chat = PlayerChromeLayoutGeometry.LiveChatViewport

    @Test("一至八条短消息从固定位置向下生长", arguments: 1...8, [CGFloat(0), 21, 34])
    func shortChatStartsAtTop(count: Int, safeBottom: CGFloat) {
        let tableTop: CGFloat = 463.7
        let viewport = Chat(height: 956 - tableTop, rowsHeight: CGFloat(count * 39), edgeInset: 4, safeBottom: safeBottom)
        #expect(viewport.topInset == 12)
        #expect(viewport.bottomInset == safeBottom + 4)
        #expect(viewport.latestOffset == -viewport.topInset)
        #expect((478...480).contains(tableTop - viewport.latestOffset + 4))
        #expect(viewport.isNearLatest(offset: -viewport.topInset))
    }

    @Test("聊天刚好满屏前首行不动，超过后只上移溢出的高度")
    func chatGrowsThroughViewportBoundary() {
        // 520 - 12 - (34 + 4) = 470。覆盖行高重排的半点变化及追加一整行。
        for delta: CGFloat in [-1, 0, 0.5, 7.5, 8, 8.5, 29] {
            let viewport = Chat(height: 520, rowsHeight: 470 + delta, edgeInset: 4, safeBottom: 34)
            #expect(viewport.latestOffset == -12 + max(0, delta))
            #expect(viewport.bottomInset == 38)
        }
    }

    @Test("长列表保持末条气泡距安全区八点，阅读历史时不抢跟底", arguments: [24, 25, 100])
    func fullChatPreservesBottomAndHistory(count: Int) {
        let rows = CGFloat(count * 30)
        let viewport = Chat(height: 492, rowsHeight: rows, edgeInset: 4, safeBottom: 34)
        #expect(viewport.topInset == 4 && viewport.bottomInset == 38)
        let bubbleBottom = rows - viewport.latestOffset - 4
        #expect(bubbleBottom == 450)
        #expect(!viewport.isNearLatest(offset: viewport.latestOffset - 81))
        #expect(viewport.isNearLatest(offset: viewport.latestOffset - 80))
    }

    @Test("多行消息跨越顶部时，跟底仍以末条为准，不能向上跳过整条消息")
    func tallLeadingChatBubble() {
        // 480pt 可读高度中，前一条高气泡仍有 216pt 可见，后面还有八条短消息。
        let rows: CGFloat = 280 + 8 * 33
        let viewport = Chat(height: 509, rowsHeight: rows, edgeInset: 4, safeBottom: 21)
        #expect(viewport.topInset == 4)
        #expect(viewport.bottomInset == 25)
        #expect(viewport.latestOffset == 60)
        #expect(rows - viewport.latestOffset == 509 - viewport.bottomInset)
    }

    @Test("清屏、文字或图片重排、窗口变化不保留旧的空白或跟底阈值")
    func chatRelayoutAndFollowThreshold() {
        let empty = Chat(height: 520, rowsHeight: 0, edgeInset: 4, safeBottom: 34)
        #expect(empty.topInset == 4 && empty.bottomInset == 38)
        let fits = Chat(height: 520, rowsHeight: 478, edgeInset: 4, safeBottom: 34)
        #expect(fits.topInset == 4 && fits.latestOffset == -4)
        let resized = Chat(height: 360, rowsHeight: 650, edgeInset: 4, safeBottom: 0)
        #expect(resized.latestOffset == 294)
        #expect(!resized.isNearLatest(offset: 213))
        #expect(resized.isNearLatest(offset: 214))
        #expect(resized.isNearLatest(offset: 310))
    }

    @Test("短剧选集在横屏留出四边，竖屏和抽屉网格分别为五列和四列")
    func shortDramaEpisodePanel() {
        typealias Panel = PlayerChromeLayoutGeometry.ShortDramaPanelMetrics
        let portrait = Panel(containerSize: CGSize(width: 440, height: 860), safeLeading: 0, safeTrailing: 0)
        #expect(!portrait.isLandscape)
        #expect(Panel.episodeColumns(width: 440, inDrawer: false, accessibility: false) == 5)
        let phone = Panel(containerSize: CGSize(width: 782, height: 419), safeLeading: 87, safeTrailing: 87)
        #expect(phone.isLandscape && phone.trailingClearance == 87)
        #expect((360...380).contains(phone.drawerWidth))
        #expect(956 - phone.drawerWidth >= 0.6 * 956)
        #expect(Panel.contentInset == 20 && Panel.drawerVerticalInset == 18)
        #expect(Panel.episodeColumns(width: phone.drawerWidth, inDrawer: true, accessibility: false) == 4)
        #expect(Panel.episodeColumns(width: phone.drawerWidth, inDrawer: true, accessibility: true) == 3)
        let tablet = Panel(containerSize: CGSize(width: 1200, height: 820), safeLeading: 0, safeTrailing: 0)
        #expect(tablet.drawerWidth == 380 && tablet.trailingClearance == 20)
        let small = Panel(containerSize: CGSize(width: 368, height: 300), safeLeading: 0, safeTrailing: 0)
        #expect(small.drawerWidth + small.trailingClearance + 20 <= 368)
    }

    @Test("Concentric landscape insets align all four corners with the physical screen corner radius while lock clears Dynamic Island independently")
    func concentricLandscapeInsetsAlignFourCornersAndLockClearsIsland() {
        // Pro Max display (R = 62pt -> concentricEdge = 40pt): all four corner insets match 40pt,
        // while the vertically-centered lock button clears the 62pt Dynamic Island safe area at 78pt.
        let proMax = PlayerChromeLayoutGeometry.landscapeInsets(
            concentricEdge: 40,
            safeTop: 0,
            safeLeading: 62,
            safeBottom: 21,
            safeTrailing: 62,
            windowTop: 0,
            windowLeading: 62,
            windowBottom: 21,
            windowTrailing: 62,
            edgeInset: 16,
            statusBottomEdge: 20
        )

        #expect(proMax.top == 40)
        #expect(proMax.leading == 40)
        #expect(proMax.bottom == 40)
        #expect(proMax.trailing == 40)

        let proMaxLock = PlayerChromeLayoutGeometry.landscapeLockInset(
            concentricEdge: 40,
            safeLeft: 62,
            windowLeft: 62,
            edgeInset: 16
        )
        #expect(proMaxLock == 78)

        // Pro display (R = 55pt -> concentricEdge = 33pt): four corners stay 33pt, lock clears 59pt island at 75pt.
        let pro = PlayerChromeLayoutGeometry.landscapeInsets(
            concentricEdge: 33,
            safeTop: 0,
            safeLeading: 59,
            safeBottom: 21,
            safeTrailing: 0,
            windowTop: 0,
            windowLeading: 59,
            windowBottom: 21,
            windowTrailing: 0,
            edgeInset: 16,
            statusBottomEdge: 20
        )
        #expect(pro.top == 33)
        #expect(pro.leading == 33)
        #expect(pro.bottom == 33)
        #expect(pro.trailing == 33)

        #expect(PlayerChromeLayoutGeometry.landscapeLockInset(
            concentricEdge: 33,
            safeLeft: 59,
            windowLeft: 59,
            edgeInset: 16
        ) == 75)

        // When left side has no island (safeLeft = 0), lock stays aligned with concentricEdge rather than jutting outward.
        #expect(PlayerChromeLayoutGeometry.landscapeLockInset(
            concentricEdge: 33,
            safeLeft: 0,
            windowLeft: 0,
            edgeInset: 16
        ) == 33)
    }

    @Test("Concentric landscape insets preserve larger bottom safe area when concentric edge is smaller")
    func concentricLandscapeInsetsRespectLargeBottomSafeArea() {
        let resolved = PlayerChromeLayoutGeometry.landscapeInsets(
            concentricEdge: 12,
            safeTop: 0,
            safeLeading: 0,
            safeBottom: 21,
            safeTrailing: 59,
            windowTop: 0,
            windowLeading: 0,
            windowBottom: 21,
            windowTrailing: 59,
            edgeInset: 16,
            statusBottomEdge: 20
        )

        #expect(resolved.top == 12)
        #expect(resolved.leading == 12)
        #expect(resolved.bottom == 21)
        #expect(resolved.trailing == 12)
    }

    @Test("Fallback landscape insets respect status bar clearance and window safe areas")
    func fallbackLandscapeInsets() {
        let resolved = PlayerChromeLayoutGeometry.landscapeInsets(
            concentricEdge: nil,
            safeTop: 0,
            safeLeading: 59,
            safeBottom: 21,
            safeTrailing: 0,
            windowTop: 0,
            windowLeading: 59,
            windowBottom: 21,
            windowTrailing: 0,
            edgeInset: 16,
            statusBottomEdge: 20
        )

        #expect(resolved.top == 20)
        #expect(resolved.leading == 75)
        #expect(resolved.bottom == 21)
        #expect(resolved.trailing == 16)
        #expect(PlayerChromeLayoutGeometry.landscapeLockInset(
            concentricEdge: nil,
            safeLeft: 59,
            windowLeft: 59,
            edgeInset: 16
        ) == 75)
    }

    @Test("Vertical live presentation is disabled in expanded or landscape fullscreen layouts even when declared portrait")
    func verticalLivePresentationPolicy() {
        #expect(!PlayerChromeLayoutGeometry.usesVerticalLivePresentation(
            declaredOrientation: .portrait,
            isPortraitVideo: true,
            usesExpandedLayout: true,
            hasLandscapeLayout: false
        ))
        #expect(!PlayerChromeLayoutGeometry.usesVerticalLivePresentation(
            declaredOrientation: .portrait,
            isPortraitVideo: true,
            usesExpandedLayout: false,
            hasLandscapeLayout: true
        ))
        #expect(PlayerChromeLayoutGeometry.usesVerticalLivePresentation(
            declaredOrientation: .portrait,
            isPortraitVideo: false,
            usesExpandedLayout: false,
            hasLandscapeLayout: false
        ))
        #expect(!PlayerChromeLayoutGeometry.usesVerticalLivePresentation(
            declaredOrientation: .landscape,
            isPortraitVideo: true,
            usesExpandedLayout: false,
            hasLandscapeLayout: false
        ))
        #expect(PlayerChromeLayoutGeometry.usesVerticalLivePresentation(
            declaredOrientation: nil,
            isPortraitVideo: true,
            usesExpandedLayout: false,
            hasLandscapeLayout: false
        ))
        #expect(!PlayerChromeLayoutGeometry.usesVerticalLivePresentation(
            declaredOrientation: nil,
            isPortraitVideo: false,
            usesExpandedLayout: false,
            hasLandscapeLayout: false
        ))
    }

    @Test("Short-drama surface centers in landscape containers regardless of video aspect ratio")
    func shortDramaSurfaceAlignment() {
        #expect(PlayerChromeLayoutGeometry.shortDramaCentersSurface(
            isLandscapeContainer: true,
            videoNaturalSize: CGSize(width: 1080, height: 1920)
        ))
        #expect(PlayerChromeLayoutGeometry.shortDramaCentersSurface(
            isLandscapeContainer: true,
            videoNaturalSize: nil
        ))
        #expect(!PlayerChromeLayoutGeometry.shortDramaCentersSurface(
            isLandscapeContainer: false,
            videoNaturalSize: CGSize(width: 1080, height: 1920)
        ))
        #expect(!PlayerChromeLayoutGeometry.shortDramaCentersSurface(
            isLandscapeContainer: false,
            videoNaturalSize: nil
        ))
        #expect(PlayerChromeLayoutGeometry.shortDramaCentersSurface(
            isLandscapeContainer: false,
            videoNaturalSize: CGSize(width: 1920, height: 1080)
        ))
    }

    @Test("Desktop control groups wrap into two rows in narrow portrait windows")
    func desktopControlRowWrapping() {
        // 300pt portrait window: usable width = 268pt
        #expect(PlayerChromeLayoutGeometry.wrapsControlGroupsToTwoRows(
            availableWidth: 268,
            leadingWidth: 132,
            additionalLeadingWidth: 80,
            trailingWidth: 168,
            horizontalSpacing: 12
        ))
        // 600pt landscape window: usable width = 568pt
        #expect(!PlayerChromeLayoutGeometry.wrapsControlGroupsToTwoRows(
            availableWidth: 568,
            leadingWidth: 132,
            additionalLeadingWidth: 144,
            trailingWidth: 202,
            horizontalSpacing: 12
        ))
        // Exact boundary fits on a single row; 1pt narrower wraps.
        #expect(!PlayerChromeLayoutGeometry.wrapsControlGroupsToTwoRows(
            availableWidth: 400,
            leadingWidth: 150,
            additionalLeadingWidth: 50,
            trailingWidth: 188,
            horizontalSpacing: 12
        ))
        #expect(PlayerChromeLayoutGeometry.wrapsControlGroupsToTwoRows(
            availableWidth: 399,
            leadingWidth: 150,
            additionalLeadingWidth: 50,
            trailingWidth: 188,
            horizontalSpacing: 12
        ))
    }

    @Test("Short-drama landscape episode pill label formats valid episode numbers and falls back cleanly")
    func shortDramaLandscapeEpisodeLabelFormatting() {
        #expect(PlayerChromeLayoutGeometry.shortDramaLandscapeEpisodeLabel(episodeNumber: 1) == "选集 · 第1集")
        #expect(PlayerChromeLayoutGeometry.shortDramaLandscapeEpisodeLabel(episodeNumber: 18) == "选集 · 第18集")
        #expect(PlayerChromeLayoutGeometry.shortDramaLandscapeEpisodeLabel(episodeNumber: 128) == "选集 · 第128集")
        #expect(PlayerChromeLayoutGeometry.shortDramaLandscapeEpisodeLabel(episodeNumber: nil) == "选集")
        #expect(PlayerChromeLayoutGeometry.shortDramaLandscapeEpisodeLabel(episodeNumber: 0) == "选集")
        #expect(PlayerChromeLayoutGeometry.shortDramaLandscapeEpisodeLabel(episodeNumber: -3) == "选集")
    }

    @Test("Short-drama landscape control metrics keep 14pt track-to-control visual gap with unified 44pt controls")
    func shortDramaLandscapeControlMetrics() {
        typealias Metrics = PlayerChromeLayoutGeometry.ShortDramaLandscapeControlMetrics

        #expect(Metrics.visualHeight == 44)
        #expect(Metrics.minTouchTarget == 44)
        #expect(Metrics.visibleTrackHeight == 4)
        #expect(Metrics.targetTrackToControlVisualGap == 14)
        #expect(Metrics.horizontalControlSpacing == 12)
        #expect(Metrics.episodePillHorizontalPadding == 14)
        #expect(Metrics.ratePillHorizontalPadding == 14)
        #expect(Metrics.progressBaselineOffset == 6)

        let railBottomInProgressBox = Metrics.minTouchTarget / 2 + Metrics.progressBaselineOffset + Metrics.visibleTrackHeight / 2
        let remainingBelowRail = Metrics.minTouchTarget - railBottomInProgressBox
        let topMarginAboveVisualControl = (Metrics.minTouchTarget - Metrics.visualHeight) / 2
        #expect(remainingBelowRail + topMarginAboveVisualControl == Metrics.targetTrackToControlVisualGap)

        // 16pt scrubbing thumb centered on the offset rail stays completely inside the 44pt progress hit box.
        let thumbRadius: CGFloat = 8
        let railCenterY = Metrics.minTouchTarget / 2 + Metrics.progressBaselineOffset
        #expect(railCenterY - thumbRadius >= 0)
        #expect(railCenterY + thumbRadius <= Metrics.minTouchTarget)
    }

    @Test("Short-drama portrait chrome insets align three edges concentrically on rounded displays and fall back cleanly")
    func shortDramaPortraitChromeInsetsResolution() {
        // Pro Max display: large bottom corner radius resolves to 22pt left/right/physical-bottom (no 34+22 double-stack).
        let proMax = PlayerChromeLayoutGeometry.shortDramaPortraitChromeInsets(
            bottomCornerRadius: 62,
            controlSize: 44,
            safeAreaBottom: 34,
            fallbackHorizontal: 16
        )
        #expect(proMax.horizontal == 22)
        #expect(proMax.physicalBottom == 22)

        // Smaller rounded iPhone: horizontal tracks concentric 17pt while physical bottom keeps 20pt Home Indicator clearance.
        let compactPhone = PlayerChromeLayoutGeometry.shortDramaPortraitChromeInsets(
            bottomCornerRadius: 39,
            controlSize: 44,
            safeAreaBottom: 34,
            fallbackHorizontal: 16
        )
        #expect(compactPhone.horizontal == 17)
        #expect(compactPhone.physicalBottom == 20)

        // iPad / windowed / square-corner display (nil or 0 radius): falls back to standard inset & safe area.
        let iPadWindow = PlayerChromeLayoutGeometry.shortDramaPortraitChromeInsets(
            bottomCornerRadius: nil,
            controlSize: 44,
            safeAreaBottom: 20,
            fallbackHorizontal: 20
        )
        #expect(iPadWindow.horizontal == 20)
        #expect(iPadWindow.physicalBottom == 20)

        let legacyFaceID = PlayerChromeLayoutGeometry.shortDramaPortraitChromeInsets(
            bottomCornerRadius: 0,
            controlSize: 44,
            safeAreaBottom: 34,
            fallbackHorizontal: 16
        )
        #expect(legacyFaceID.horizontal == 16)
        #expect(legacyFaceID.physicalBottom == 34)
    }

    @Test("底栏拖动和画面横滑共用底栏边距，收起与展开时间标签不改变激活轨道")
    func shortDramaScrubRail() {
        let size = CGSize(width: 440, height: 44)
        let edge = PlayerChromeLayoutGeometry.shortDramaPortraitChromeInsets(
            bottomCornerRadius: 62, safeAreaBottom: 34
        ).horizontal
        let labeled = CGRect(x: 65 + 2.0 / 3, y: 0, width: 308 + 2.0 / 3, height: 44)
        let compact = CGRect(origin: .zero, size: size)
        for resting in [compact, labeled, nil] {
            let layout = PlayerChromeLayoutGeometry.ShortDramaScrubLayout(
                size: size, leading: edge, trailing: edge, restingRail: resting
            )
            let drag = layout.displayedRail(isEditing: true, showsScrubFeedback: false)
            let picture = layout.displayedRail(isEditing: false, showsScrubFeedback: true)
            #expect(drag == picture)
            #expect(layout.displayedRail(isEditing: true, showsScrubFeedback: true) == drag)
            #expect(drag.minX == 22 && drag.maxX == 418)
            #expect(drag.minX - 8 == 14 && drag.maxX + 8 == 426)
            if let resting {
                #expect(layout.displayedRail(isEditing: false, showsScrubFeedback: false) == resting)
            }
            let touch = layout.touchRail
            #expect(touch.height == 44)
            for x: CGFloat in [0, 12, 22] {
                #expect(ShortDramaScrub.trackTime(at: x, rail: touch, range: 0...178) == 0)
            }
            for x: CGFloat in [418, 435, 440] {
                #expect(ShortDramaScrub.trackTime(at: x, rail: touch, range: 0...178) == 178)
            }
            if resting == labeled {
                #expect(abs(ShortDramaScrub.trackTime(at: 200, rail: touch, range: 0...178)
                    - ShortDramaScrub.trackTime(at: 200, rail: labeled, range: 0...178)) < 0.0001)
            }
        }
    }

    @Test("横屏和窄窗口遵循实际边距，底栏全宽排除与轨道到预览的间距相互独立")
    func shortDramaScrubSpacing() {
        typealias Layout = PlayerChromeLayoutGeometry.ShortDramaScrubLayout
        let row = CGRect(x: 0, y: 813, width: 440, height: 44)
        #expect(row.midY - Layout.readoutBottomPadding(landscape: false) == 779)
        for x: CGFloat in [0, 12, 200, 439] {
            #expect(PlayerPanRouting.Exclusion.bottom.contains(CGPoint(x: x, y: row.minY - 24), frame: row))
            #expect(PlayerPanRouting.Exclusion.bottom.contains(CGPoint(x: x, y: row.maxY + 80), frame: row))
        }
        for width: CGFloat in [368, 956] {
            let layout = Layout(size: CGSize(width: width, height: 44), leading: 52, trailing: 20, restingRail: nil)
            let active = layout.displayedRail(isEditing: false, showsScrubFeedback: true)
            #expect(active.minX == 52 && active.maxX == width - 20)
            let centerBelowSpacer = active.midY + PlayerChromeLayoutGeometry.ShortDramaLandscapeControlMetrics.progressBaselineOffset
            #expect(centerBelowSpacer + Layout.readoutBottomPadding(landscape: true) == 56)
        }
    }

    @Test("Short-drama stage center offset removes top safe-area drop in portrait and balances both in landscape")
    func shortDramaStageCenterOffsetCalculation() {
        // Portrait Pro Max (safeTop 62, safeBottom 34): eliminates the +31pt downward drop.
        #expect(PlayerChromeLayoutGeometry.shortDramaStageCenterOffset(
            isLandscape: false,
            safeTop: 62,
            safeBottom: 34
        ) == -31)

        // Landscape Pro Max (safeTop 0, safeBottom 21): shifts +10.5pt to physical center.
        #expect(PlayerChromeLayoutGeometry.shortDramaStageCenterOffset(
            isLandscape: true,
            safeTop: 0,
            safeBottom: 21
        ) == 10.5)

        // Windowed display without safe-area insets.
        #expect(PlayerChromeLayoutGeometry.shortDramaStageCenterOffset(
            isLandscape: false,
            safeTop: 0,
            safeBottom: 0
        ) == 0)
    }
}
