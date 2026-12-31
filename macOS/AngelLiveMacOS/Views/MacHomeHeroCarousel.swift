import AngelLiveCore
import AngelLiveDependencies
import SwiftUI

enum MacHomeHeroMetrics {
    static let maximumWidth: CGFloat = 1_080
    static let sidePanelMinimumWidth: CGFloat = 760
    static let cornerRadius = AppConstants.CornerRadius.lg

    static func width(for contentWidth: CGFloat) -> CGFloat {
        let availableWidth = max(contentWidth, 320)
        guard availableWidth >= sidePanelMinimumWidth else { return availableWidth }

        // 宽窗口保留足够两侧留白，避免为了填满窗口继续放大低分辨率图片。
        let proportionalWidth = availableWidth * 0.78
        return min(max(proportionalWidth, sidePanelMinimumWidth), maximumWidth)
    }

    static func height(for width: CGFloat) -> CGFloat {
        if width >= sidePanelMinimumWidth {
            // 聚焦推荐位：16:9 媒体 + 右侧信息面板，整体约 2.5:1。
            return width / 2.5
        }
        return width * 9 / 16
    }
}

struct MacHomeHeroCarousel: View {
    let entries: [HomeBannerEntry]
    let width: CGFloat
    let allowsAutoplay: Bool

    @Environment(FullscreenPlayerManager.self) private var fullscreenPlayerManager
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedID: String?
    @State private var autoplayProgress: CGFloat = 1

    private let autoplayInterval: TimeInterval = 6
    private var height: CGFloat { MacHomeHeroMetrics.height(for: width) }
    private var indicatorRegionWidth: CGFloat {
        width >= MacHomeHeroMetrics.sidePanelMinimumWidth ? height * 16 / 9 : width
    }

    private var activeEntry: HomeBannerEntry? {
        entries.first(where: { $0.id == selectedID }) ?? entries.first
    }

    private var activeID: String? {
        activeEntry?.id
    }

    var body: some View {
        ZStack {
            if let activeEntry {
                destination(for: activeEntry)
                    .id(activeEntry.id)
                    .transition(reduceMotion ? .identity : .opacity)
            }

            if entries.count > 1 {
                HStack {
                    carouselButton("上一张推荐", systemImage: "chevron.left", action: showPrevious)
                    Spacer()
                    carouselButton("下一张推荐", systemImage: "chevron.right", action: showNext)
                }
                .padding(.horizontal, 14)
                .frame(width: indicatorRegionWidth)
                .frame(maxWidth: .infinity, alignment: .leading)

                MacHomeHeroPageIndicator(
                    entries: entries,
                    selectedID: activeID,
                    progress: canAutoplay ? autoplayProgress : 1
                )
                .id(canAutoplay)
                .padding(.trailing, 22)
                .padding(.bottom, 18)
                .frame(width: indicatorRegionWidth, height: height, alignment: .bottomTrailing)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .frame(width: width, height: height)
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: activeID)
        .onAppear(perform: normalizeSelection)
        .onChange(of: entries.map(\.id)) { _, _ in normalizeSelection() }
        .task(id: autoplayTaskID) {
            await runAutoplayIfNeeded()
        }
    }

    private var autoplayTaskID: String {
        "\(entries.map(\.id).joined(separator: "|"))::\(selectedID ?? "")::\(canAutoplay)"
    }

    private var canAutoplay: Bool {
        allowsAutoplay && entries.count > 1 && scenePhase == .active && !reduceMotion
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
        withAnimation(.linear(duration: autoplayInterval)) {
            autoplayProgress = 1
        }

        do {
            try await Task.sleep(for: .seconds(autoplayInterval))
        } catch {
            return
        }
        guard !Task.isCancelled else { return }
        showNext()
    }

    private func carouselButton(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3.bold())
                .frame(width: 34, height: 34)
                .background(.ultraThinMaterial, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .help(Text(title))
    }

    @ViewBuilder
    private func destination(for entry: HomeBannerEntry) -> some View {
        switch entry.banner.target {
        case .room(let room):
            Button {
                fullscreenPlayerManager.openRoom(room, openWindow: openWindow)
            } label: {
                MacHomeHeroCard(entry: entry, width: width, height: height)
            }
            .buttonStyle(.plain)
        case .category(let category):
            NavigationLink(value: PluginHomeCategoryRoute(
                pluginId: entry.pluginId,
                liveType: entry.liveType,
                category: category,
                fallbackTitle: entry.banner.title
            )) {
                MacHomeHeroCard(entry: entry, width: width, height: height)
            }
            .buttonStyle(.plain)
        }
    }

    private func normalizeSelection() {
        guard !entries.isEmpty else {
            selectedID = nil
            return
        }
        if !entries.contains(where: { $0.id == selectedID }) {
            selectedID = entries[0].id
        }
    }

    private func showPrevious() {
        moveSelection(offset: -1)
    }

    private func showNext() {
        moveSelection(offset: 1)
    }

    private func moveSelection(offset: Int) {
        guard !entries.isEmpty else { return }
        let current = entries.firstIndex(where: { $0.id == selectedID }) ?? 0
        let index = (current + offset + entries.count) % entries.count
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) {
            selectedID = entries[index].id
        }
    }
}

private struct MacHomeHeroPageIndicator: View {
    let entries: [HomeBannerEntry]
    let selectedID: String?
    let progress: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 5) {
            ForEach(entries) { entry in
                MacHomeHeroPageProgressCapsule(
                    isSelected: entry.id == selectedID,
                    progress: entry.id == selectedID ? progress : 0
                )
            }
        }
        .frame(height: 28)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: selectedID)
        .accessibilityHidden(true)
    }
}

private struct MacHomeHeroPageProgressCapsule: View {
    let isSelected: Bool
    let progress: CGFloat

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
        }
        .frame(
            width: isSelected ? capsuleWidth : capsuleHeight,
            height: capsuleHeight
        )
    }
}
