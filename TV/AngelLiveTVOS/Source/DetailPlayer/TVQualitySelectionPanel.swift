//
//  TVQualitySelectionPanel.swift
//  AngelLiveTVOS
//

import SwiftUI
import AngelLiveCore

/// tvOS 播放器内嵌清晰度/线路选择面板，右侧滑入覆盖，不离开播放画面即可切换
struct TVQualitySelectionPanel: View {
    @Environment(RoomInfoViewModel.self) private var viewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let accountRecoveryIsActive: Bool
    @Binding var loginReturnQuality: QualityIdentity?
    let onSelect: (_ cdnIndex: Int, _ urlIndex: Int) -> RoomInfoViewModel.PlaybackQualitySelectionResult
    let onClose: () -> Void

    @FocusState private var focusedItem: FocusItem?
    @State private var expandedSections: Set<Int> = []
    @State private var pendingFocus: FocusItem?
    @State private var qualityTitles = TVArrayProjection(TVQualitySelectionPanel.makeQualityTitles)

    struct QualityIdentity: Equatable {
        let cdn: String
        let lineName: String?
        let qualityNumber: Int
        let qualityTitle: String
    }

    private enum FocusItem: Hashable {
        case close
        case cdnHeader(Int)
        case quality(cdnIndex: Int, urlIndex: Int)
    }

    /// 只有一个 CDN 时不需要折叠
    private var canCollapse: Bool {
        (viewModel.currentRoomPlayArgs?.count ?? 0) > 1
    }

    var body: some View {
        ScrollViewReader { proxy in
            panelContent
                .tvPlayerPanelSurface()
                .onChange(of: accountRecoveryIsActive, initial: true) { _, active in
                    if active {
                        pendingFocus = nil
                        focusedItem = nil
                    } else {
                        prepareFocus()
                    }
                }
                .task(id: pendingFocus) { [target = pendingFocus] in
                    guard let target else { return }
                    if target != .close {
                        proxy.scrollTo(target, anchor: .center)
                        await Task.yield()
                    }
                    guard !Task.isCancelled, pendingFocus == target, !accountRecoveryIsActive else { return }
                    focusedItem = target
                    pendingFocus = nil
                    loginReturnQuality = nil
                }
        }
        .disabled(accountRecoveryIsActive)
    }

    // Expand first so the next layout contains the scroll destination, including after login.
    private func prepareFocus() {
        let target = loginReturnQuality.flatMap(matchingQualityFocus) ?? currentQualityFocus
        let current = viewModel.currentCdnIndex
        if case .quality(let index, _) = target {
            expandedSections.insert(index)
        } else if canCollapse, viewModel.currentRoomPlayArgs?.indices.contains(current) == true {
            pendingFocus = .cdnHeader(current)
            return
        } else if !canCollapse {
            expandedSections = [0]
        }
        pendingFocus = target
    }

    private var currentQualityFocus: FocusItem {
        let cdnIndex = viewModel.currentCdnIndex
        let urlIndex = viewModel.currentQualityIndex
        guard RoomPlaybackResolver.selection(in: viewModel.currentRoomPlayArgs, cdnIndex: cdnIndex, qualityIndex: urlIndex) != nil else {
            return .close
        }
        return .quality(cdnIndex: cdnIndex, urlIndex: urlIndex)
    }

    private func matchingQualityFocus(_ target: QualityIdentity) -> FocusItem? {
        guard let playArgs = viewModel.currentRoomPlayArgs else { return nil }
        for (cdnIndex, cdn) in playArgs.enumerated() where cdn.cdn == target.cdn && cdn.displayName == target.lineName {
            if let urlIndex = cdn.qualitys.firstIndex(where: { $0.qn == target.qualityNumber && $0.title == target.qualityTitle }) {
                return .quality(cdnIndex: cdnIndex, urlIndex: urlIndex)
            }
        }
        return nil
    }

    private var panelContent: some View {
        VStack(alignment: .leading, spacing: 28) {
            TVPlayerPanelHeader(title: Text("清晰度"), subtitle: normalizedQualityTitle.map { Text("当前：\($0)") }) {
                TVPlayerPanelCloseButton(isFocused: focusedItem == .close, action: onClose)
                    .focused($focusedItem, equals: .close)
            }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    if let playArgs = viewModel.currentRoomPlayArgs {
                        let titles = qualityTitles.values(for: playArgs)
                        ForEach(Array(playArgs.enumerated()), id: \.offset) { cdnIndex, cdn in
                            cdnSection(cdnIndex: cdnIndex, cdn: cdn, titles: titles[cdnIndex])
                        }
                    }
                    if viewModel.currentRoomPlayArgs?.isEmpty != false {
                        noQualities
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .padding(.horizontal, -12)

            Spacer(minLength: 0)
        }
    }

    private var noQualities: some View {
        Text("暂无可选清晰度")
            .font(TVTypography.cardMeta)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: TVLayout.defaultControlHeight)
    }

    // MARK: - CDN Section

    @ViewBuilder
    private func cdnSection(cdnIndex: Int, cdn: LiveQualityModel, titles: [String]) -> some View {
        let isExpanded = expandedSections.contains(cdnIndex)
        let isCurrentCdn = viewModel.currentCdnIndex == cdnIndex
        let headerFocused = focusedItem == .cdnHeader(cdnIndex)

        VStack(alignment: .leading, spacing: 8) {
            // Section 标题（可折叠时变为按钮）
            if canCollapse {
                Button {
                    let animation = TVMotion.panelSubpage(reduceMotion: reduceMotion)
                    withAnimation(animation) {
                        if isExpanded {
                            expandedSections.remove(cdnIndex)
                        } else {
                            expandedSections.insert(cdnIndex)
                        }
                    }
                } label: {
                    cdnHeaderContent(cdnIndex: cdnIndex, cdn: cdn, isExpanded: isExpanded, isCurrentCdn: isCurrentCdn)
                }
                .buttonStyle(TVQualityItemButtonStyle(isFocused: headerFocused, reduceMotion: reduceMotion))
                .focused($focusedItem, equals: .cdnHeader(cdnIndex))
                .focusEffectDisabled()
                .id(FocusItem.cdnHeader(cdnIndex))
                .accessibilityValue(isExpanded ? "已展开" : "已收起")
                .accessibilityAddTraits(isCurrentCdn ? .isSelected : [])
            } else {
                cdnHeaderContent(cdnIndex: cdnIndex, cdn: cdn, isExpanded: true, isCurrentCdn: isCurrentCdn)
            }

            // 清晰度列表
            if isExpanded {
                VStack(spacing: 4) {
                    if cdn.qualitys.isEmpty { noQualities }
                    ForEach(Array(cdn.qualitys.enumerated()), id: \.offset) { urlIndex, quality in
                        let selected = viewModel.currentCdnIndex == cdnIndex && viewModel.currentQualityIndex == urlIndex
                        let item = FocusItem.quality(cdnIndex: cdnIndex, urlIndex: urlIndex)
                        let isFocused = focusedItem == item
                        Button {
                            let result = onSelect(cdnIndex, urlIndex)
                            if result == .loginRecovery {
                                loginReturnQuality = QualityIdentity(
                                    cdn: cdn.cdn,
                                    lineName: cdn.displayName,
                                    qualityNumber: quality.qn,
                                    qualityTitle: quality.title
                                )
                            }
                        } label: {
                            qualityLabel(quality, title: titles[urlIndex], selected: selected, focused: isFocused)
                        }
                        .buttonStyle(TVQualityItemButtonStyle(isFocused: isFocused, reduceMotion: reduceMotion))
                        .focused($focusedItem, equals: item)
                        .focusEffectDisabled()
                        .id(item)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(10)
                .tvInnerGroupSurface(cornerRadius: 16)
                .transition(.opacity)
            }
        }
    }

    @ViewBuilder
    private func qualityLabel(_ quality: LiveQualityDetail, title: String, selected: Bool, focused: Bool) -> some View {
        HStack(spacing: 14) {
            Text(title)
                .font(.system(size: 28, weight: selected || focused ? .semibold : .regular))
                .lineLimit(2)
            if let lockTitle = RoomPlaybackResolver.lockBadgeTitle(for: quality) {
                TVPlayerLockBadge(title: lockTitle)
            }
            Spacer()
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 23, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .contentShape(Rectangle())
        .frame(minHeight: TVLayout.defaultControlHeight)
        .tvPanelRowHighlight(focused, isSelected: selected)
    }

    // MARK: - CDN Header Content

    @ViewBuilder
    private func cdnHeaderContent(cdnIndex: Int, cdn: LiveQualityModel, isExpanded: Bool, isCurrentCdn: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .accessibilityHidden(true)
            Text(PlaybackDisplay.lineTitle(for: cdn, index: cdnIndex))
                .font(TVTypography.panelSection)
                .lineLimit(2)
            if isCurrentCdn {
                Text("当前").font(TVTypography.badge)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.22), in: Capsule())
            }
            Spacer(minLength: 0)
            if canCollapse {
                Text("\(cdn.qualitys.count) 个清晰度")
                    .monospacedDigit()
                    .fixedSize()
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .accessibilityHidden(true)
            }
        }
        .font(TVTypography.cardMeta)
        .padding(.horizontal, canCollapse ? 20 : 0)
        .frame(minHeight: canCollapse ? TVLayout.defaultControlHeight : nil)
        .tvPanelRowHighlight(focusedItem == .cdnHeader(cdnIndex), isSelected: canCollapse && isCurrentCdn)
    }

    // MARK: - Helpers

    // Only duplicate titles with distinct stream types get a suffix, across all lines.
    private static func makeQualityTitles(_ lines: [LiveQualityModel]) -> [[String]] {
        var titleCounts: [String: Int] = [:]
        var titlesByType: [String: Set<String>] = [:]
        for line in lines {
            for quality in line.qualitys {
                let title = quality.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { continue }
                let type = RoomPlaybackResolver.streamTypeIdentifier(for: quality)
                if titlesByType[type, default: []].insert(title).inserted {
                    titleCounts[title, default: 0] += 1
                }
            }
        }
        return lines.map { line in
            line.qualitys.map { quality in
                let title = quality.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return PlaybackDisplay.qualityTitle(quality, in: nil) }
                guard titleCounts[title, default: 0] > 1 else { return title }
                return "\(title) \(RoomPlaybackResolver.streamTypeDisplayName(for: quality))"
            }
        }
    }

    private var normalizedQualityTitle: String? {
        let trimmed = viewModel.qualityTitle
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "清晰度" else { return nil }
        return trimmed
    }
}

// MARK: - tvOS Button Styles

/// 清晰度选项按钮样式：聚焦时微缩放 + 高亮
struct TVQualityItemButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let isFocused: Bool
    let reduceMotion: Bool

    init(isFocused: Bool, reduceMotion: Bool = false) {
        self.isFocused = isFocused
        self.reduceMotion = reduceMotion
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduceMotion && isFocused ? 1.02 : 1)
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.35)
            .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
    }
}

/// Reserve the primary button's height for every control group.
enum TVPlayerControlMetrics {
    static let height = TVLayout.defaultControlHeight
    static let spacing: CGFloat = 16
    static let inset: CGFloat = 14
    static let screenInset: CGFloat = 70
    static let groupHeight = height + 2 * inset
    static let bottomControlBand = TVLayout.verticalSafeArea + groupHeight
}

enum TVPlayerControlShape { case circle, capsule }

/// Invisible focus targets must not acquire tvOS's system button material or scale.
/// The host views handle Select and remote commands.
struct TVHiddenControlButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

struct TVPlayerControlButtonModifier: ViewModifier {
    let isFocused: Bool
    let shape: TVPlayerControlShape
    var isPrimary = false

    func body(content: Content) -> some View {
        content.buttonStyle(TVPlayerControlButtonStyle(isFocused: isFocused, shape: shape, isPrimary: isPrimary))
            .focusEffectDisabled()
    }
}

private struct TVPlayerControlButtonStyle: ButtonStyle {
    let isFocused: Bool
    let shape: TVPlayerControlShape
    let isPrimary: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let size = isPrimary ? TVLayout.defaultControlHeight : TVLayout.minControlSize
        return configuration.label
            .foregroundStyle(isFocused ? TVSurface.focusForeground : .white)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .padding(.horizontal, shape == .capsule ? 24 : 0)
            .frame(width: shape == .circle ? size : nil, height: size)
            .frame(minWidth: size)
            .background(isFocused ? TVSurface.focusFill : .white.opacity(0.14), in: Capsule())
            .contentShape(Capsule())
            .shadow(color: .black.opacity(isFocused ? 0.32 : 0), radius: 8, y: 4)
            .scaleEffect(isFocused && !reduceMotion ? 1.06 : 1)
            .opacity(isEnabled ? 1 : 0.35)
            .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
    }
}

struct TVPlayerControlGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: TVPlayerControlMetrics.spacing, content: content)
            .padding(TVPlayerControlMetrics.inset)
            .frame(minHeight: TVPlayerControlMetrics.groupHeight)
            .tvPlayerGlass(in: Capsule(), interactive: false)
            .focusSection()
    }
}
