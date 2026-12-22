import AngelLiveCore
import SwiftUI
import UIKit

struct HomeHeroCarousel: View {
    let entries: [HomeBannerEntry]
    let containerSize: CGSize
    let safeAreaInsets: EdgeInsets
    let refreshState: LiquidRefreshState
    let onOpenRoom: (LiveModel, [LiveModel]) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedPageID: Int? = 1
    @State private var currentBannerID: String?
    @State private var transitionTargetID: String?
    @State private var anchoredEntries: [HomeBannerEntry] = []
    @State private var isScrolling = false
    @State private var autoplayCycle = 0
    @State private var scrollViewport = HomeHeroScrollViewport()
    @State private var autoplayProgress: CGFloat = 1
    @State private var pageIndicatorWidth: CGFloat = 72

    private let pageInset: CGFloat = 0
    private let cardSpacing: CGFloat = 0
    private let autoplayInterval: TimeInterval = 6

    private var viewportWidth: CGFloat {
        containerSize.width
    }

    private var cardWidth: CGFloat {
        viewportWidth
    }

    private var cardHeight: CGFloat {
        HomeHeroLayout.cardHeight(for: containerSize)
    }

    private var pullExtension: CGFloat {
        reduceMotion ? 0 : refreshState.pullDistance
    }

    private var displayedCardHeight: CGFloat {
        cardHeight + pullExtension
    }

    private var artworkLayout: HomeHeroArtworkLayout {
        HomeHeroArtworkLayout(viewportWidth: viewportWidth, cardHeight: displayedCardHeight,
                              safeAreaInsets: safeAreaInsets, isRegular: horizontalSizeClass == .regular)
    }

    private var isPulling: Bool {
        refreshState.pullDistance > 1
    }

    private var presentedEntries: [HomeBannerEntry] {
        // Keep the actual neighbors under the finger until that gesture settles.
        // A refresh with identical IDs can still update the artwork and titles.
        if !anchoredEntries.isEmpty && !anchoredEntries.elementsEqual(entries, by: { $0.id == $1.id }) {
            return anchoredEntries
        }
        return entries
    }

    private func loopPages(for banners: [HomeBannerEntry]) -> [HomeHeroLoopPage] {
        guard !banners.isEmpty else { return [] }
        let index = banners.firstIndex { $0.id == currentBannerID } ?? 0
        guard banners.count > 1 else {
            return [HomeHeroLoopPage(id: 1, entry: banners[index])]
        }
        // Keep three fully laid-out pages. Every entry remains reachable;
        // only the rendering window moves after scrolling has stopped.
        return [
            HomeHeroLoopPage(id: 0, entry: banners[(index + banners.count - 1) % banners.count]),
            HomeHeroLoopPage(id: 1, entry: banners[index]),
            HomeHeroLoopPage(id: 2, entry: banners[(index + 1) % banners.count])
        ]
    }

    var body: some View {
        let banners = presentedEntries
        let pages = loopPages(for: banners)
        let selectedID = transitionTargetID ?? pages.first(where: { $0.id == selectedPageID })?.entry.id
        let backdropEntry = pages.first(where: { $0.entry.id == selectedID })?.entry
            ?? pages.first(where: { $0.id == 1 })?.entry
        let indicatorSpace = banners.count > 1 ? pageIndicatorWidth + 16 : 0
        ZStack(alignment: .bottomTrailing) {
            ScrollView(.horizontal) {
                HStack(spacing: cardSpacing) {
                    ForEach(pages) { page in
                        heroPage(for: page.entry, indicatorSpace: indicatorSpace)
                            .id(page.entry.id)
                            .frame(width: viewportWidth, height: displayedCardHeight)
                            .id(page.id)
                    }
                }
                .scrollTargetLayout()
                .background(alignment: .trailing) {
                    HomeHeroScrollActivityProbe(
                        viewport: scrollViewport,
                        expectedLayout: AppConstants.Device.isIPad
                            ? .init(viewportWidth: viewportWidth, pageCount: pages.count) : nil,
                        onEvent: scrollingChanged
                    )
                    .frame(width: 0, height: 0)
                }
            }
            .contentMargins(0, for: .scrollContent)
            .contentMargins(0, for: .scrollIndicators)
            .defaultScrollAnchor(.center)
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            // Keep the real interaction viewport below the safe origin.
            // Only drawing extends upward, using the same page reveal.
            .scrollClipDisabled()
            .frame(width: viewportWidth, height: displayedCardHeight)
            .clipShape(HomeHeroArtworkClip(topExtension: safeAreaInsets.top))
            .onChange(of: viewportWidth) { normalizeSelection() }
            .onChange(of: layoutDirection) { normalizeSelection() }

            if banners.count > 1 {
                HomeHeroPageIndicator(
                    entries: banners,
                    selectedID: selectedID,
                    progress: autoplayProgress,
                    progressAnimation: canAutoplay ? .linear(duration: autoplayInterval) : nil
                )
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageIndicatorWidth = $0 }
                    .padding(.trailing, AppConstants.Spacing.xxl)
                    .padding(.bottom, AppConstants.Spacing.xxl)
            }
        }
        .frame(width: viewportWidth, height: displayedCardHeight)
        .background(alignment: .bottomLeading) {
            if let backdropEntry {
                let backdrop = ZStack {
                    HomeHeroBackdrop(entry: backdropEntry, layout: artworkLayout, imageDecodeHeight: cardHeight)
                        .compositingGroup()
                        .blendMode(.plusLighter)
                        .id(backdropEntry.id)
                        .transition(.opacity)
                }
                .compositingGroup()
                .animation(reduceMotion ? nil : .timingCurve(0.76, 0, 0.24, 1, duration: 0.78), value: backdropEntry.id)
                Group {
                    if #available(iOS 26.0, *) {
                        backdrop.backgroundExtensionEffect(isEnabled: !artworkLayout.hasHorizontalSafeArea)
                    } else {
                        backdrop
                    }
                }
                .frame(width: artworkLayout.backdropWidth, height: artworkLayout.height)
                .padding(.leading, -safeAreaInsets.leading)
                .padding(.trailing, -safeAreaInsets.trailing)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        // Extend the image viewport, rather than distorting the entire page.
        // Counter-offset tracks the live scroll through refresh and settling;
        // the outer layout height stays fixed, so this cannot feed back into it.
        .offset(y: -pullExtension)
        .frame(height: cardHeight, alignment: .top)
        .frame(maxWidth: .infinity)
        .onAppear {
            scrollViewport.setActive(scenePhase == .active)
            normalizeSelection()
        }
        .onChange(of: entries.map(\.id)) { _, _ in normalizeSelection() }
        .onChange(of: scenePhase) { _, phase in
            scrollViewport.setActive(phase == .active)
            normalizeSelection()
        }
        .onChange(of: reduceMotion) {
            if reduceMotion && transitionTargetID != nil { normalizeSelection() }
        }
        .onDisappear {
            scrollViewport.setActive(false)
            transitionTargetID = nil
            isScrolling = false
        }
        .task(id: AutoplayTaskID(cycle: autoplayCycle, enabled: canAutoplay)) {
            await runAutoplayIfNeeded()
        }
    }

    private struct AutoplayTaskID: Equatable {
        let cycle: Int
        let enabled: Bool
    }

    private var canAutoplay: Bool {
        entries.count > 1 && scenePhase == .active && !reduceMotion && !isScrolling && !isPulling
    }

    private func normalizeSelection() {
        guard !scrollViewport.beginInteractionIfTouching() else { return }
        rebase(to: currentBannerID)
    }

    private func scrollingChanged(_ event: HomeHeroScrollEvent) {
        switch event {
        case .interacting(let page):
            if !isScrolling || transitionTargetID != nil {
                anchoredEntries = presentedEntries
            }
            transitionTargetID = nil
            isScrolling = true
            selectedPageID = page
        case .settled(let page):
            settleSelectionIfNeeded(page: page)
        case .autoplayFinished:
            rebase(to: transitionTargetID)
        case .layoutChanged:
            normalizeSelection()
        }
    }

    private func settleSelectionIfNeeded(page: Int) {
        let landedID = loopPages(for: presentedEntries).first(where: { $0.id == page })?.entry.id
        rebase(to: landedID)
    }

    private func rebase(to proposedID: String?) {
        let bannerID = [proposedID, currentBannerID].compactMap { $0 }
            .first { id in entries.contains(where: { $0.id == id }) } ?? entries.first?.id
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        UIView.performWithoutAnimation {
            withTransaction(transaction) {
                anchoredEntries = entries
                currentBannerID = bannerID
                selectedPageID = bannerID == nil ? nil : 1
                transitionTargetID = nil
                isScrolling = false
                scrollViewport.centerPage()
                autoplayCycle &+= 1
            }
        }
    }

    @MainActor
    private func runAutoplayIfNeeded() async {
        var resetTransaction = Transaction()
        resetTransaction.disablesAnimations = true
        withTransaction(resetTransaction) {
            autoplayProgress = canAutoplay ? 0 : 1
        }
        guard canAutoplay else { return }

        await Task.yield()
        guard !Task.isCancelled else { return }
        autoplayProgress = 1

        do {
            try await Task.sleep(for: .seconds(autoplayInterval))
        } catch {
            return
        }
        guard !Task.isCancelled, canAutoplay, selectedPageID == 1,
              let next = loopPages(for: presentedEntries).first(where: { $0.id == 2 }),
              scrollViewport.startNextPage() else { return }
        transitionTargetID = next.entry.id
        isScrolling = true
    }

    @ViewBuilder
    private func heroPage(for entry: HomeBannerEntry, indicatorSpace: CGFloat) -> some View {
        heroDestination(for: entry, indicatorSpace: indicatorSpace)
            .frame(width: cardWidth, height: displayedCardHeight)
            .clipShape(HomeHeroArtworkClip(topExtension: safeAreaInsets.top))
    }

    @ViewBuilder
    private func heroDestination(for entry: HomeBannerEntry, indicatorSpace: CGFloat) -> some View {
        switch entry.banner.target {
        case .room(let room):
            Button {
                let rooms = entries.compactMap { entry -> LiveModel? in
                    guard case .room(let target) = entry.banner.target else { return nil }
                    return target
                }
                onOpenRoom(room, rooms.contains(where: { $0 != room }) ? rooms : [])
            } label: {
                HomeHeroCard(
                    entry: entry,
                    layout: artworkLayout,
                    imageDecodeHeight: cardHeight,
                    pageInset: pageInset,
                    cardSpacing: cardSpacing,
                    pageIndicatorReservedWidth: indicatorSpace
                )
            }
            .buttonStyle(.plain)
            .accessibilityHint("打开播放页")
        case .category(let category):
            NavigationLink(
                value: HomeCategoryRoute(
                    pluginId: entry.pluginId,
                    liveType: entry.liveType,
                    category: category,
                    fallbackTitle: entry.banner.title
                )
            ) {
                HomeHeroCard(
                    entry: entry,
                    layout: artworkLayout,
                    imageDecodeHeight: cardHeight,
                    pageInset: pageInset,
                    cardSpacing: cardSpacing,
                    pageIndicatorReservedWidth: indicatorSpace
                )
            }
            .buttonStyle(.plain)
            .accessibilityHint("打开分类")
        }
    }
}

private struct HomeHeroLoopPage: Identifiable {
    let id: Int
    let entry: HomeBannerEntry
}

// The image may draw above its page, but never across the page's reveal edge.
// This pure geometry changes clipping, not the scroll view or button bounds.
nonisolated private struct HomeHeroArtworkClip: Shape {
    let topExtension: CGFloat

    func path(in rect: CGRect) -> Path {
        Path { path in
            path.addRect(CGRect(
                x: rect.minX,
                y: rect.minY - topExtension,
                width: rect.width,
                height: rect.height + topExtension
            ))
        }
    }
}

private struct HomeHeroPageIndicator: View {
    let entries: [HomeBannerEntry]
    let selectedID: String?
    let progress: CGFloat
    let progressAnimation: Animation?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if entries.count > 8 {
                // Reserve the widest page number so 9 → 10 doesn't reflow the title.
                Text("\(entries.count) / \(entries.count)")
                    .hidden()
                    .overlay(alignment: .trailing) {
                        Text("\(selectedIndex + 1) / \(entries.count)")
                    }
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(AppConstants.Colors.secondaryText)
                    .fixedSize()
            } else {
                HStack(spacing: 5) {
                    ForEach(entries) { entry in
                        HomeHeroPageProgressCapsule(
                            isSelected: entry.id == selectedID,
                            progress: entry.id == selectedID ? progress : 0,
                            progressAnimation: progressAnimation
                        )
                    }
                }
            }
        }
        .frame(minHeight: 28)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: selectedID)
        .accessibilityHidden(true)
    }

    private var selectedIndex: Int {
        entries.firstIndex(where: { $0.id == selectedID }) ?? 0
    }
}

private struct HomeHeroPageProgressCapsule: View {
    let isSelected: Bool
    let progress: CGFloat
    let progressAnimation: Animation?

    private let capsuleWidth: CGFloat = 18
    private let capsuleHeight: CGFloat = 5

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
            .fill(AppConstants.Colors.tertiaryText)
            .overlay(alignment: .leading) {
                RoundedRectangle(
                    cornerRadius: capsuleHeight / 2,
                    style: .continuous
                )
                    .fill(AppConstants.Colors.primaryText)
                    .frame(width: fillWidth, height: capsuleHeight)
                    .animation(progress == 1 ? progressAnimation : nil, value: progress)
            }
            .frame(
                width: isSelected ? capsuleWidth : capsuleHeight,
                height: capsuleHeight
            )
    }
}
