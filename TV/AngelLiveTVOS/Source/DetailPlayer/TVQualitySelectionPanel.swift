//
//  TVQualitySelectionPanel.swift
//  AngelLiveTVOS
//

import SwiftUI
import AngelLiveCore

/// tvOS 播放器内嵌清晰度/线路选择面板，右侧滑入覆盖，不离开播放画面即可切换
struct TVQualitySelectionPanel: View {
    @Environment(RoomInfoViewModel.self) private var viewModel
    @Environment(\.usesFullUI) private var usesFullUI

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var reducesPanelMotion: Bool { usesFullUI && reduceMotion }

    let accountRecoveryIsActive: Bool
    @Binding var loginReturnQuality: QualityIdentity?
    let onSelect: (_ cdnIndex: Int, _ urlIndex: Int) -> RoomInfoViewModel.PlaybackQualitySelectionResult
    let onClose: () -> Void

    @FocusState private var focusedItem: FocusItem?
    @State private var expandedSections: Set<Int> = []
    @State private var pendingFocus: FocusItem?
    @State private var qualityTitles = TVFullUIArrayProjection(TVQualitySelectionPanel.makeQualityTitles)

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
        Group {
            if usesFullUI {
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
            } else {
                panelContent
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .adaptiveGlassEffectRoundedRect(cornerRadius: 28)
                .overlay {
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .stroke(.white.opacity(0.12), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
            }
        }
        .disabled(accountRecoveryIsActive)
        .onAppear {
            guard !usesFullUI else { return }
            let cdnIdx = viewModel.currentCdnIndex

            // 默认展开当前选中的线路；只有一个 CDN 时全部展开
            if canCollapse {
                expandedSections = [cdnIdx]
            } else if let count = viewModel.currentRoomPlayArgs?.count {
                expandedSections = Set(0..<count)
            }

            focusedItem = currentQualityFocus
        }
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
            if usesFullUI {
                TVPlayerPanelHeader(title: Text("清晰度"), subtitle: normalizedQualityTitle.map { Text("当前：\($0)") }) {
                    TVPlayerPanelCloseButton(isFocused: focusedItem == .close, action: onClose)
                        .focused($focusedItem, equals: .close)
                }
            } else {
                header
            }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    if let playArgs = viewModel.currentRoomPlayArgs {
                        let titles = usesFullUI ? qualityTitles.values(for: playArgs) : nil
                        ForEach(Array(playArgs.enumerated()), id: \.offset) { cdnIndex, cdn in
                            cdnSection(cdnIndex: cdnIndex, cdn: cdn, playArgs: playArgs, titles: titles?[cdnIndex])
                        }
                    }
                    if usesFullUI, viewModel.currentRoomPlayArgs?.isEmpty != false {
                        noQualities
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, usesFullUI ? 12 : 0)
                .padding(.vertical, usesFullUI ? 6 : 0)
            }
            .padding(.horizontal, usesFullUI ? -12 : 0)

            Spacer(minLength: 0)
        }
    }

    private var noQualities: some View {
        Text("暂无可选清晰度")
            .font(TVFullUIType.cardMeta)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: TVFullUILayout.defaultControlHeight)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("清晰度")
                    .font(.system(size: 38, weight: .bold))
                    .foregroundStyle(.white)

                if let currentTitle = normalizedQualityTitle {
                    Text("当前：\(currentTitle)")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }

            Spacer(minLength: 8)

            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 50, height: 50)
            }
            .buttonStyle(TVPanelCloseButtonStyle(isFocused: focusedItem == .close))
            .focused($focusedItem, equals: .close)
        }
    }

    // MARK: - CDN Section

    @ViewBuilder
    private func cdnSection(cdnIndex: Int, cdn: LiveQualityModel, playArgs: [LiveQualityModel],
                            titles: [String]?) -> some View {
        let isExpanded = expandedSections.contains(cdnIndex)
        let isCurrentCdn = viewModel.currentCdnIndex == cdnIndex
        let headerFocused = focusedItem == .cdnHeader(cdnIndex)

        VStack(alignment: .leading, spacing: usesFullUI ? 8 : 0) {
            // Section 标题（可折叠时变为按钮）
            if canCollapse {
                let heading = Button {
                    let animation: Animation? = usesFullUI ? TVFullUIMotion.panelSubpage(reduceMotion: reduceMotion)
                        : .spring(response: 0.35, dampingFraction: 0.82)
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
                if usesFullUI {
                    heading
                        .buttonStyle(TVQualityItemButtonStyle(isFocused: headerFocused, reduceMotion: reduceMotion))
                        .focused($focusedItem, equals: .cdnHeader(cdnIndex))
                        .focusEffectDisabled()
                        .id(FocusItem.cdnHeader(cdnIndex))
                        .accessibilityValue(isExpanded ? "已展开" : "已收起")
                        .accessibilityAddTraits(isCurrentCdn ? .isSelected : [])
                } else {
                    heading
                        .buttonStyle(TVCdnHeaderButtonStyle(isFocused: headerFocused, reduceMotion: reducesPanelMotion))
                        .focused($focusedItem, equals: .cdnHeader(cdnIndex))
                }
            } else {
                cdnHeaderContent(cdnIndex: cdnIndex, cdn: cdn, isExpanded: true, isCurrentCdn: isCurrentCdn)
                    .padding(.bottom, usesFullUI ? 0 : 12)
            }

            // 清晰度列表
            if isExpanded {
                let options = VStack(spacing: 4) {
                    if usesFullUI, cdn.qualitys.isEmpty { noQualities }
                    ForEach(Array(cdn.qualitys.enumerated()), id: \.offset) { urlIndex, quality in
                        let selected = viewModel.currentCdnIndex == cdnIndex && viewModel.currentQualityIndex == urlIndex
                        let item = FocusItem.quality(cdnIndex: cdnIndex, urlIndex: urlIndex)
                        let isFocused = focusedItem == item
                        let option = Button {
                            let result = onSelect(cdnIndex, urlIndex)
                            if usesFullUI && result == .loginRecovery {
                                loginReturnQuality = QualityIdentity(
                                    cdn: cdn.cdn,
                                    lineName: cdn.displayName,
                                    qualityNumber: quality.qn,
                                    qualityTitle: quality.title
                                )
                            }
                        } label: {
                            qualityLabel(quality, in: playArgs, title: titles?[urlIndex],
                                         selected: selected, focused: isFocused)
                        }
                        .buttonStyle(TVQualityItemButtonStyle(isFocused: isFocused, reduceMotion: reducesPanelMotion))
                        .focused($focusedItem, equals: item)
                        if usesFullUI {
                            option.focusEffectDisabled()
                                .id(item)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                        } else {
                            option
                        }
                    }
                }
                .padding(10)
                if usesFullUI {
                    options.tvInnerGroupSurface(cornerRadius: 16)
                        .transition(.opacity)
                } else {
                    options
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(.white.opacity(0.06))
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .transition(
                            .asymmetric(
                                insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .top)),
                                removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .top))
                            )
                        )
                }
            }
        }
    }

    @ViewBuilder
    private func qualityLabel(_ quality: LiveQualityDetail, in playArgs: [LiveQualityModel], title: String?,
                              selected: Bool, focused: Bool) -> some View {
        let label = HStack(spacing: 14) {
            if let title {
                Text(title)
                    .font(.system(size: 28, weight: selected || focused ? .semibold : .regular))
                    .lineLimit(2)
            } else {
                Text(RoomPlaybackResolver.qualityDisplayTitle(quality, in: playArgs))
                    .font(.system(size: 28, weight: selected || focused ? .semibold : .regular))
                    .foregroundStyle(selected ? .white : .white.opacity(focused ? 0.95 : 0.8))
            }
            if let lockTitle = RoomPlaybackResolver.lockBadgeTitle(for: quality) {
                if usesFullUI {
                    TVPlayerLockBadge(title: lockTitle)
                } else {
                    RequiresLoginTag(lockTitle, size: .regular).lineLimit(1)
                }
            }
            Spacer()
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: usesFullUI ? 23 : 20, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(usesFullUI)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .contentShape(Rectangle())
        if usesFullUI {
            label.frame(minHeight: TVFullUILayout.defaultControlHeight)
                .tvPanelRowHighlight(focused, isSelected: selected)
        } else {
            label.background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.2) : focused ? .white.opacity(0.25) : .clear)
            }
        }
    }

    // MARK: - CDN Header Content

    @ViewBuilder
    private func cdnHeaderContent(cdnIndex: Int, cdn: LiveQualityModel, isExpanded: Bool, isCurrentCdn: Bool) -> some View {
        if usesFullUI {
            HStack(spacing: 12) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .accessibilityHidden(true)
                Text(PlaybackDisplay.lineTitle(for: cdn, index: cdnIndex))
                    .font(TVFullUIType.panelSection)
                    .lineLimit(2)
                if isCurrentCdn {
                    Text("当前").font(TVFullUIType.badge)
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
            .font(TVFullUIType.cardMeta)
            .padding(.horizontal, canCollapse ? 20 : 0)
            .frame(minHeight: canCollapse ? TVFullUILayout.defaultControlHeight : nil)
            .tvPanelRowHighlight(focusedItem == .cdnHeader(cdnIndex), isSelected: canCollapse && isCurrentCdn)
        } else {
            legacyCdnHeader(cdnIndex: cdnIndex, cdn: cdn, isExpanded: isExpanded, isCurrentCdn: isCurrentCdn)
        }
    }

    private func legacyCdnHeader(cdnIndex: Int, cdn: LiveQualityModel, isExpanded: Bool, isCurrentCdn: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 18, weight: .semibold))
            Text(cdn.cdn.isEmpty ? "线路 \(cdnIndex + 1)" : cdn.cdn)
                .font(.system(size: 22, weight: .semibold))

            if isCurrentCdn {
                Text("当前")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
            }

            Spacer()

            if canCollapse {
                Text("\(cdn.qualitys.count) 个清晰度")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(.white.opacity(0.4))

                Image(systemName: "chevron.right")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.4))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
            }
        }
        .foregroundStyle(.white.opacity(0.5))
        .padding(.horizontal, canCollapse ? 16 : 0)
        .padding(.vertical, canCollapse ? 14 : 0)
        .contentShape(Rectangle())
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
        let trimmed = (usesFullUI ? viewModel.fullUIQualityTitle : viewModel.currentPlayQualityString)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "清晰度" else { return nil }
        return trimmed
    }
}


// MARK: - tvOS Button Styles

/// 清晰度选项按钮样式：聚焦时微缩放 + 高亮
struct TVQualityItemButtonStyle: ButtonStyle {
    @Environment(\.usesFullUI) private var usesFullUI
    @Environment(\.isEnabled) private var isEnabled
    let isFocused: Bool
    let reduceMotion: Bool

    init(isFocused: Bool, reduceMotion: Bool = false) {
        self.isFocused = isFocused
        self.reduceMotion = reduceMotion
    }

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if usesFullUI {
            configuration.label
                .scaleEffect(!reduceMotion && isFocused ? 1.02 : 1)
                .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.35)
                .animation(TVFullUIMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
        } else {
            configuration.label
                .scaleEffect(!reduceMotion && isFocused ? 1.03 : 1.0)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isFocused)
        }
    }
}

/// 关闭按钮样式：圆形 glass 背景 + 聚焦缩放
struct TVPanelCloseButtonStyle: ButtonStyle {
    @Environment(\.usesFullUI) private var usesFullUI
    let isFocused: Bool
    let reduceMotion: Bool

    init(isFocused: Bool, reduceMotion: Bool = false) {
        self.isFocused = isFocused
        self.reduceMotion = reduceMotion
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                Circle()
                    .fill(.white.opacity(isFocused ? 0.3 : 0.1))
                    .background(.black.opacity(usesFullUI && isFocused ? 0.8 : 0), in: Circle())
            }
            .scaleEffect(!reduceMotion && isFocused ? 1.1 : 1.0)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isFocused)
    }
}

/// CDN 线路标题按钮样式：聚焦时高亮背景
private struct TVCdnHeaderButtonStyle: ButtonStyle {
    @Environment(\.usesFullUI) private var usesFullUI
    let isFocused: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isFocused ? .white.opacity(0.15) : .clear)
            )
            .background(.black.opacity(usesFullUI && isFocused ? 0.8 : 0), in: .rect(cornerRadius: 14))
            .scaleEffect(!reduceMotion && isFocused ? 1.02 : 1.0)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isFocused)
    }
}

/// Reserve the primary button's height for every control group.
enum TVFullUIPlayerControlMetrics {
    static let height = TVFullUILayout.defaultControlHeight
    static let spacing: CGFloat = 16
    static let inset: CGFloat = 14
    static let screenInset: CGFloat = 70
    static let groupHeight = height + 2 * inset
    static let bottomControlBand = TVFullUILayout.verticalSafeArea + groupHeight
}

enum TVPlayerControlShape { case circle, capsule }

/// Invisible focus targets must not acquire tvOS's system button material or scale.
/// Used only by FullUI; Select and remote commands remain owned by the host views.
struct TVFullUIHiddenControlButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

struct TVFullUIPlayerControlButtonModifier: ViewModifier {
    let enabled: Bool
    let isFocused: Bool
    let shape: TVPlayerControlShape
    var isPrimary = false
    var legacyShape: TVPlayerControlShape? = nil
    var legacyHeight: CGFloat? = nil

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.buttonStyle(TVFullUIPlayerControlButtonStyle(isFocused: isFocused, shape: shape, isPrimary: isPrimary))
                .focusEffectDisabled()
        } else {
            switch legacyShape {
            case .circle:
                content.frame(height: legacyHeight).clipShape(.circle)
            case .capsule:
                content.frame(height: legacyHeight).clipShape(.capsule)
            case nil:
                content
            }
        }
    }
}

struct TVFullUIPlayerControlGroupModifier: ViewModifier {
    let enabled: Bool
    let legacyInsets: EdgeInsets

    @ViewBuilder
    func body(content: Content) -> some View {
        let inset = TVFullUIPlayerControlMetrics.inset
        let group = content.padding(enabled ? EdgeInsets(top: inset, leading: inset, bottom: inset, trailing: inset) : legacyInsets)
        if enabled {
            group.frame(minHeight: TVFullUIPlayerControlMetrics.groupHeight)
                .tvPlayerGlass(in: Capsule(), interactive: false)
        } else {
            group.adaptiveGlassEffectCapsule()
        }
    }
}

private struct TVFullUIPlayerControlButtonStyle: ButtonStyle {
    let isFocused: Bool
    let shape: TVPlayerControlShape
    let isPrimary: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let size = isPrimary ? TVFullUILayout.defaultControlHeight : TVFullUILayout.minControlSize
        return configuration.label
            .foregroundStyle(isFocused ? TVFullUISurface.focusForeground : .white)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .padding(.horizontal, shape == .capsule ? 24 : 0)
            .frame(width: shape == .circle ? size : nil, height: size)
            .frame(minWidth: size)
            .background(isFocused ? TVFullUISurface.focusFill : .white.opacity(0.14), in: Capsule())
            .contentShape(Capsule())
            .shadow(color: .black.opacity(isFocused ? 0.32 : 0), radius: 8, y: 4)
            .scaleEffect(isFocused && !reduceMotion ? 1.06 : 1)
            .opacity(isEnabled ? 1 : 0.35)
            .animation(TVFullUIMotion.focusLift(reduceMotion: reduceMotion), value: isFocused)
    }
}

struct TVFullUIPlayerControlGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: TVFullUIPlayerControlMetrics.spacing, content: content)
            .modifier(TVFullUIPlayerControlGroupModifier(enabled: true, legacyInsets: EdgeInsets()))
            .focusSection()
    }
}
