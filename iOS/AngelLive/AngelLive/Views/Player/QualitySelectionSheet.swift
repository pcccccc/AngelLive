//
//  QualitySelectionPanel.swift
//  AngelLive
//

import SwiftUI
import AngelLiveCore

/// 播放器内嵌清晰度/线路选择面板，右侧滑入覆盖，不离开播放画面即可切换
struct QualitySelectionPanel: View {
    @Binding var isShowing: Bool
    var isSheet = false
    @Environment(RoomInfoViewModel.self) private var viewModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.displayScale) private var displayScale
    @State private var expandedSections: Set<Int> = []

    private var panelWidth: CGFloat {
        horizontalSizeClass == .regular ? 360 : 280
    }

    /// 只有一个 CDN 时不需要折叠
    private var canCollapse: Bool {
        (viewModel.currentRoomPlayArgs?.count ?? 0) > 1
    }

    var body: some View {
        Group {
            if isSheet {
                sheet
            } else {
                panelContent
                    .frame(width: panelWidth)
                    .adaptivePanelGlassEffect(cornerRadius: 26)
                    .overlay {
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .strokeBorder(.white.opacity(0.12), lineWidth: 1 / displayScale)
                            .allowsHitTesting(false)
                    }
                    .shadow(color: .black.opacity(0.2), radius: 20, y: 10)
            }
        }
        .onAppear {
            if canCollapse {
                expandedSections = [viewModel.currentCdnIndex]
            } else if let count = viewModel.currentRoomPlayArgs?.count {
                expandedSections = Set(0..<count)
            }
        }
    }

    private var panelContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            header

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: AppConstants.Spacing.lg) {
                    if let playArgs = viewModel.currentRoomPlayArgs {
                        ForEach(Array(playArgs.enumerated()), id: \.offset) { cdnIndex, cdn in
                            cdnSection(cdnIndex: cdnIndex, cdn: cdn, playArgs: playArgs)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var sheet: some View {
        NavigationStack {
            List {
                if let title = normalizedQualityTitle {
                    LabeledContent("当前清晰度", value: title)
                }
                if let lines = viewModel.currentRoomPlayArgs {
                    ForEach(Array(lines.enumerated()), id: \.offset) { lineIndex, line in
                        let title = PlaybackDisplay.lineTitle(for: line, index: lineIndex)
                        if canCollapse {
                            Section {
                                DisclosureGroup(title, isExpanded: expansion(for: lineIndex)) {
                                    qualityRows(line, at: lineIndex, in: lines)
                                }
                            }
                        } else {
                            Section(title) {
                                qualityRows(line, at: lineIndex, in: lines)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .playerSheetNavigation(Text("清晰度")) { isShowing = false }
        }
    }

    private func expansion(for index: Int) -> Binding<Bool> {
        Binding {
            expandedSections.contains(index)
        } set: { expanded in
            if expanded {
                expandedSections.insert(index)
            } else {
                expandedSections.remove(index)
            }
        }
    }

    private func qualityRows(_ line: LiveQualityModel, at lineIndex: Int, in lines: [LiveQualityModel]) -> some View {
        ForEach(Array(line.qualitys.enumerated()), id: \.offset) { index, quality in
            let selected = lineIndex == viewModel.currentCdnIndex && index == viewModel.currentQualityIndex
            Button {
                viewModel.changePlayUrl(cdnIndex: lineIndex, urlIndex: index, selectionOrigin: .user)
                isShowing = false
            } label: {
                HStack {
                    Text(PlaybackDisplay.qualityTitle(quality, in: lines))
                    if let reason = RoomPlaybackResolver.lockBadgeTitle(for: quality) {
                        RequiresLoginTag(reason)
                    }
                    Spacer()
                    if selected { Image(systemName: "checkmark").foregroundStyle(AppConstants.Colors.accent) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("清晰度")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)

                if let currentTitle = normalizedQualityTitle {
                    Text("当前：\(currentTitle)")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }

            Spacer(minLength: 8)

            Button {
                isShowing = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .contentShape(Circle())
                    .adaptivePanelCircleGlassEffect()
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")
        }
    }

    // MARK: - CDN Section

    @ViewBuilder
    private func cdnSection(cdnIndex: Int, cdn: LiveQualityModel, playArgs: [LiveQualityModel]) -> some View {
        let isExpanded = expandedSections.contains(cdnIndex)
        let isCurrentCdn = viewModel.currentCdnIndex == cdnIndex

        VStack(alignment: .leading, spacing: 0) {
            // Section 标题（可折叠时变为按钮）
            if canCollapse {
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                        if isExpanded {
                            expandedSections.remove(cdnIndex)
                        } else {
                            expandedSections.insert(cdnIndex)
                        }
                    }
                } label: {
                    cdnHeaderContent(cdnIndex: cdnIndex, cdn: cdn, isExpanded: isExpanded, isCurrentCdn: isCurrentCdn)
                }
                .buttonStyle(.plain)
            } else {
                cdnHeaderContent(cdnIndex: cdnIndex, cdn: cdn, isExpanded: true, isCurrentCdn: isCurrentCdn)
                    .padding(.bottom, 8)
            }

            // 清晰度列表
            if isExpanded {
                VStack(spacing: 2) {
                    ForEach(Array(cdn.qualitys.enumerated()), id: \.offset) { urlIndex, quality in
                        let selected = viewModel.currentCdnIndex == cdnIndex && viewModel.currentQualityIndex == urlIndex
                        Button {
                            viewModel.changePlayUrl(cdnIndex: cdnIndex, urlIndex: urlIndex, selectionOrigin: .user)
                            isShowing = false
                        } label: {
                            HStack(spacing: 10) {
                                Text(PlaybackDisplay.qualityTitle(quality, in: playArgs))
                                    .font(.system(size: 15, weight: selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? .white : .white.opacity(0.8))

                                // 插件标记当前账号拿不到的档位（登录 / 会员）
                                if let lockTitle = RoomPlaybackResolver.lockBadgeTitle(for: quality) {
                                    RequiresLoginTag(lockTitle)
                                        .lineLimit(1)
                                }

                                Spacer()

                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .background(selected ? Color.accentColor.opacity(0.2) : .clear)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .background(.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .transition(
                    .asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .top)),
                        removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .top))
                    )
                )
            }
        }
    }

    // MARK: - CDN Header Content

    private func cdnHeaderContent(cdnIndex: Int, cdn: LiveQualityModel, isExpanded: Bool, isCurrentCdn: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 11, weight: .semibold))
            Text(PlaybackDisplay.lineTitle(for: cdn, index: cdnIndex))
                .font(.system(size: 13, weight: .semibold))

            if isCurrentCdn && canCollapse {
                Text("当前")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
            }

            Spacer()

            if canCollapse {
                Text("\(cdn.qualitys.count) 个清晰度")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.white.opacity(0.4))

                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.4))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
            }
        }
        .foregroundStyle(.white.opacity(0.5))
        .padding(.horizontal, canCollapse ? 12 : 0)
        .padding(.vertical, canCollapse ? 10 : 0)
        .contentShape(Rectangle())
    }

    // MARK: - Helpers

    private var normalizedQualityTitle: String? {
        let trimmed = viewModel.currentPlayQualityString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "清晰度" else { return nil }
        return trimmed
    }
}

extension EnvironmentValues {
    @Entry var presentsPlayerPanelsAsSheets = false
}

struct QualitySelectionPresentation: ViewModifier {
    @Binding var isShowing: Bool
    @Environment(\.presentsPlayerPanelsAsSheets) private var asSheet

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .trailing) {
                if isShowing && !asSheet {
                    ZStack(alignment: .trailing) {
                        Color.black.opacity(0.001)
                            .onTapGesture { isShowing = false }
                        QualitySelectionPanel(isShowing: $isShowing)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
            }
            .animation(.easeInOut(duration: 0.3), value: isShowing && !asSheet)
            .roomPlayerSheet(isPresented: Binding(get: { asSheet && isShowing }, set: { isShowing = $0 }), initialDetent: .fraction(0.58)) {
                QualitySelectionPanel(isShowing: $isShowing, isSheet: true)
            }
    }
}

// MARK: - Glass Effect (private to this file)

private extension View {
    @ViewBuilder
    func adaptivePanelGlassEffect(cornerRadius: CGFloat) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(
                .regular.interactive().tint(.black.opacity(AppConstants.PlayerUI.Opacity.overlayStrong)),
                in: .rect(cornerRadius: cornerRadius)
            )
        } else {
            self.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }

    @ViewBuilder
    func adaptivePanelCircleGlassEffect() -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(
                .regular.interactive().tint(.black.opacity(AppConstants.PlayerUI.Opacity.overlayStrong)),
                in: .circle
            )
        } else {
            self.background(.ultraThinMaterial, in: Circle())
        }
    }
}
