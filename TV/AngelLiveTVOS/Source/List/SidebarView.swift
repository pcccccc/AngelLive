//
//  SidebarView.swift
//  SimpleLiveTVOS
//
//  Created by pangchong on 2024/12/10.
//

import SwiftUI
import AngelLiveDependencies
import AngelLiveCore

struct SidebarView: View {

    @Environment(LiveViewModel.self) var liveViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState.Binding var focusState: FocusableField?
    let onSelectCategory: (Int, Int) -> Void
    let onExitSidebar: () -> Void
    @State private var pendingMenuFocus: FocusableField?

    var body: some View {
        let expanded = liveViewModel.isSidebarExpanded
        ScrollViewReader { reader in
            ZStack(alignment: .leading) {
                if expanded {
                    categoryPanel
                        .frame(width: 420)
                        .padding(.leading, TVLayout.drawerSideInset)
                        .padding(.vertical, TVLayout.drawerVerticalInset)
                        .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
                } else {
                    glassEdgeIndicator
                        .padding(.leading, 18)
                        .transition(.opacity)
                }
            }
            .frame(maxHeight: .infinity)
            .ignoresSafeArea(.container)
            .animation(expanded ? TVMotion.drawerPresent(reduceMotion: reduceMotion)
                       : TVMotion.drawerDismiss(reduceMotion: reduceMotion), value: expanded)
            // 任务必须留在持续挂载的容器上，快速左右左时也要重新请求焦点。
            .task(id: expanded) {
                guard !Task.isCancelled else { return }
                guard liveViewModel.isSidebarExpanded, liveViewModel.selectedCategory != nil else {
                    pendingMenuFocus = nil
                    return
                }
                let parent = liveViewModel.selectedMainListIndex
                let child = liveViewModel.expandedCategoryIndices.contains(parent)
                    ? liveViewModel.selectedSubListIndex + 1 : 0
                let target = FocusableField.leftMenu(parent, child)
                Logger.debug(
                    "RoomListNavigation sidebarFocusRequest model=\(ObjectIdentifier(liveViewModel)) target=\(target)",
                    category: .ui
                )
                pendingMenuFocus = target
                reader.scrollTo(target, anchor: .center)
            }
        }
    }

    private var categoryPanel: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                Text("分类")
                    .font(TVTypography.panelTitle)
                    .accessibilityAddTraits(.isHeader)
                ForEach(liveViewModel.categories.indices, id: \.self) { index in
                    categoryGroup(liveViewModel.categories[index], index: index)
                }
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, TVLayout.verticalSafeArea)
        }
        .mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: TVLayout.verticalSafeArea)
            }
        }
        .tvStaticPanelSurface(cornerRadius: 28)
        .focusSection()
        .tvBackCommand(perform: onExitSidebar)
    }

    private func categoryGroup(_ category: LiveMainListModel, index: Int) -> some View {
        let expanded = liveViewModel.expandedCategoryIndices.contains(index)
        let selected = liveViewModel.selectedMainListIndex == index
        return VStack(alignment: .leading, spacing: 0) {
            categoryButton(
                category.title, icon: category.icon, target: .leftMenu(index, 0),
                selected: selected && !expanded, expanded: expanded
            ) {
                if expanded {
                    liveViewModel.expandedCategoryIndices.remove(index)
                } else {
                    liveViewModel.expandedCategoryIndices.insert(index)
                }
            }
            .accessibilityValue(expanded ? "已展开" : "已收起")
            .disabled(category.subList.isEmpty)

            if expanded {
                // 懒加载列表需要在子项挂载前就能按相同的 ID 定位。
                let targets = category.subList.indices.map { (index: $0, id: FocusableField.leftMenu(index, $0 + 1)) }
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(targets, id: \.id) { target in
                        let child = category.subList[target.index]
                        categoryButton(
                            child.title, icon: child.icon, target: target.id,
                            selected: selected && liveViewModel.selectedSubListIndex == target.index
                        ) {
                            onSelectCategory(index, target.index)
                        }
                    }
                }
                .padding(.top, 10)
                .padding(.leading, 16)
                .transition(.opacity)
            }
        }
        .animation(TVMotion.panelSubpage(reduceMotion: reduceMotion), value: expanded)
    }

    private func categoryButton(
        _ title: String, icon: String = "", target: FocusableField, selected: Bool,
        expanded: Bool? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            CategoryLabel(
                title: title,
                icon: icon,
                liveType: liveViewModel.liveType,
                selected: selected,
                expanded: expanded
            )
        }
        .buttonStyle(TVSettingButtonStyle())
        .focusEffectDisabled()
        .focused($focusState, equals: target)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .id(target)
        .task(id: pendingMenuFocus == target) {
            // 深处的子项要等滚动后实际挂载，不能按固定延迟猜测焦点时机。
            guard !Task.isCancelled, liveViewModel.isSidebarExpanded, pendingMenuFocus == target else { return }
            pendingMenuFocus = nil
            focusState = target
        }
    }

    private struct CategoryLabel: View {
        let title: String
        let icon: String
        let liveType: LiveType
        let selected: Bool
        let expanded: Bool?
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let isParent = expanded != nil
            let hasRemoteIcon = icon.hasPrefix("http")
            HStack(spacing: 12) {
                if hasRemoteIcon {
                    let size: CGFloat = isParent ? 36 : 34
                    let shape = RoundedRectangle(cornerRadius: isParent ? 8 : 7, style: .continuous)
                    SidebarRemoteIcon(icon: icon, size: size, liveType: liveType) {
                        shape.fill(focused ? Color.black.opacity(0.08) : Color.white.opacity(0.10))
                            .overlay {
                                Image(systemName: "photo")
                                    .font(.system(size: size / 2, weight: .medium))
                                    .opacity(0.55)
                            }
                    }
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(shape)
                    .accessibilityHidden(true)
                }
                Text(title)
                    .font(isParent ? TVTypography.panelSection : TVTypography.cardMeta)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: isParent ? "chevron.right" : "checkmark")
                    .font(isParent ? .system(size: 20, weight: .semibold) : TVTypography.badge)
                    .rotationEffect(.degrees(expanded == true ? 90 : 0))
                    .frame(width: 22, height: 22)
                    .opacity(isParent || selected ? 1 : 0)
            }
            .padding(.leading, hasRemoteIcon ? (isParent ? 15 : 12) : (isParent ? 18 : 16))
            .padding(.trailing, isParent ? 15 : 14)
            .padding(.vertical, hasRemoteIcon ? (isParent ? 15 : 12) : (isParent ? 16 : 13))
            .frame(maxWidth: .infinity, minHeight: isParent ? 66 : (hasRemoteIcon ? 58 : 56), alignment: .leading)
            .tvRowSurface(isFocused: focused, isSelected: selected, cornerRadius: 18)
            .scaleEffect(focused && !reduceMotion ? 1.01 : 1)
            .animation(TVMotion.focusLift(reduceMotion: reduceMotion), value: focused)
        }
    }

    private var glassEdgeIndicator: some View {
        Image(systemName: "sidebar.left")
            .symbolRenderingMode(.monochrome)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 112)
            .tvStaticPanelSurface(cornerRadius: 14)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct SidebarRemoteIcon<Placeholder: View>: View {
    let icon: String
    let size: CGFloat
    let liveType: LiveType
    @ViewBuilder let placeholder: () -> Placeholder
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let url = URL(string: icon)
        KFImage.tvListThumbnail(
            url: url,
            size: CGSize(width: size, height: size),
            displayScale: displayScale,
            liveType: liveType
        )
            .placeholder { placeholder() }
            .resizable()
    }
}
