//
//  SidebarView.swift
//  SimpleLiveTVOS
//
//  Created by pangchong on 2024/12/10.
//

import SwiftUI
import AngelLiveDependencies
import AngelLiveCore
import ColorfulX
import TipKit

struct SidebarView: View {

    @Environment(LiveViewModel.self) var liveViewModel
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.usesFullUI) private var usesFullUI
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState.Binding var focusState: FocusableField?
    let onSelectCategory: (Int, Int) -> Void
    let onExitSidebar: () -> Void
    @State private var pendingMenuFocus: FocusableField?

    // 亮色预设（适合 dark mode）
    private static let brightPresets: [ColorfulPreset] = [.sunrise, .barbie, .watermelon, .neon, .appleIntelligence]
    // 暗色预设（适合 light mode）
    private static let darkPresets: [ColorfulPreset] = [.starry, .ocean, .aurora, .jelly, .lavandula]

    @State private var currentPreset: ColorfulPreset = .aurora

    // Sidebar 提示
    private let sidebarTip = SidebarTip()

    var body: some View {
        if usesFullUI {
            fullUISidebar
        } else {
            legacySidebar
        }
    }

    private var fullUISidebar: some View {
        let expanded = liveViewModel.isSidebarExpanded
        return ScrollViewReader { reader in
            ZStack(alignment: .leading) {
                if expanded {
                    categoryPanel
                        .frame(width: 420)
                        .padding(.leading, TVFullUILayout.drawerSideInset)
                        .padding(.vertical, TVFullUILayout.drawerVerticalInset)
                        .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
                } else {
                    glassEdgeIndicator
                        .padding(.leading, 18)
                        .transition(.opacity)
                }
            }
            .frame(maxHeight: .infinity)
            .ignoresSafeArea(.container)
            .animation(expanded ? TVFullUIMotion.drawerPresent(reduceMotion: reduceMotion)
                       : TVFullUIMotion.drawerDismiss(reduceMotion: reduceMotion), value: expanded)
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
                    .font(TVFullUIType.panelTitle)
                    .accessibilityAddTraits(.isHeader)
                ForEach(liveViewModel.categories.indices, id: \.self) { index in
                    categoryGroup(liveViewModel.categories[index], index: index)
                }
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, TVFullUILayout.verticalSafeArea)
        }
        .mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: TVFullUILayout.verticalSafeArea)
            }
        }
        .tvStaticPanelSurface(cornerRadius: 28)
        .focusSection()
        .tvFullUIBackCommand(perform: onExitSidebar)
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
        .animation(TVFullUIMotion.panelSubpage(reduceMotion: reduceMotion), value: expanded)
    }

    private func categoryButton(
        _ title: String, icon: String = "", target: FocusableField, selected: Bool,
        expanded: Bool? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            CategoryLabel(title: title, icon: icon, selected: selected, expanded: expanded)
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
                    SidebarRemoteIcon(icon: icon, size: size) {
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
                    .font(isParent ? TVFullUIType.panelSection : TVFullUIType.cardMeta)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: isParent ? "chevron.right" : "checkmark")
                    .font(isParent ? .system(size: 20, weight: .semibold) : TVFullUIType.badge)
                    .rotationEffect(.degrees(expanded == true ? 90 : 0))
                    .frame(width: 22, height: 22)
                    .opacity(isParent || selected ? 1 : 0)
            }
            .padding(.leading, hasRemoteIcon ? (isParent ? 15 : 12) : (isParent ? 18 : 16))
            .padding(.trailing, isParent ? 15 : 14)
            .padding(.vertical, hasRemoteIcon ? (isParent ? 15 : 12) : (isParent ? 16 : 13))
            .frame(maxWidth: .infinity, minHeight: isParent ? 66 : (hasRemoteIcon ? 58 : 56), alignment: .leading)
            .tvFullUIRowSurface(isFocused: focused, isSelected: selected, cornerRadius: 18)
            .scaleEffect(focused && !reduceMotion ? 1.01 : 1)
            .animation(TVFullUIMotion.focusLift(reduceMotion: reduceMotion), value: focused)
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

    private var legacySidebar: some View {
        HStack(spacing: 0) {
            if liveViewModel.isSidebarExpanded {
                mainSidebarContent
                    .frame(width: liveViewModel.sidebarPeekWidth + liveViewModel.sidebarWidth)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }

            if !liveViewModel.isSidebarExpanded {
                edgeIndicator
                    .frame(width: liveViewModel.sidebarPeekWidth)
                    .clipped()
                    .ignoresSafeArea()
                    .popoverTip(sidebarTip, arrowEdge: .leading)
            }
            
            Spacer()
        }
        
        .frame(width: liveViewModel.sidebarPeekWidth + liveViewModel.sidebarWidth)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: liveViewModel.isSidebarExpanded)
        .onChange(of: liveViewModel.isSidebarExpanded) { _, expanded in
            if expanded {
                // 用户已学会使用，使 tip 失效
                sidebarTip.invalidate(reason: .actionPerformed)
            }
        }
        .task(id: liveViewModel.isSidebarExpanded) {
            guard liveViewModel.isSidebarExpanded,
                  !liveViewModel.categories.isEmpty,
                  !Task.isCancelled else { return }
            Logger.debug(
                "RoomListNavigation sidebarFocusRequest model=\(ObjectIdentifier(liveViewModel)) expanded=true",
                category: .ui
            )
            focusState = .leftMenu(0, 0)
        }
    }

    // MARK: - 主 Sidebar 内容
    private var mainSidebarContent: some View {
        ScrollView {
            VStack(alignment: .center) {
                Text("分类")
                    .font(.title3)
                    .bold()
                    .padding(.top, 20)

                ForEach(Array(liveViewModel.categories.enumerated()), id: \.element.id) { index, category in
                    SidebarMenuItem(
                        focusState: $focusState,
                        onSelectCategory: onSelectCategory,
                        icon: category.icon,
                        title: category.title,
                        index: index,
                        subItems: category.subList
                    )
                    .environment(liveViewModel)
                    .padding(.top, index == 0 ? 20 : 0)
                    .padding(.bottom, index == liveViewModel.categories.count - 1 ? 50 : 0)
                    .padding(.horizontal, 45)
                }
            }
        }
        .frame(minHeight: 30, maxHeight: .infinity, alignment: .top)
        .background(.thinMaterial)
        .focusSection()
        .tvFullUIBackCommand {
            onExitSidebar()
        }
    }

    // MARK: - 右侧指示器
    private var edgeIndicator: some View {
        VStack(spacing: 12) {
            // 当前分类图标
            currentCategoryIcon
                .frame(width: 32, height: 32)
                .cornerRadius(16)

            // 展开箭头
            Image(systemName: "chevron.right")
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(.white.opacity(0.8))
        }
        .frame(width: liveViewModel.sidebarPeekWidth, height: 140)
        .background(
            ColorfulView(
                color: currentPreset,
                speed: .constant(usesFullUI ? 0 : 0.5),
                transitionSpeed: .constant(usesFullUI ? 0 : 5)
            )
                .clipShape(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 0,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: liveViewModel.sidebarPeekWidth / 2,
                        topTrailingRadius: liveViewModel.sidebarPeekWidth / 2
                    )
                )
        )
        .frame(maxHeight: .infinity, alignment: .center)
        .onAppear {
            randomizePreset()
        }
        .onChange(of: liveViewModel.isSidebarExpanded) { _, expanded in
            if !expanded {
                randomizePreset()
            }
        }
    }

    @ViewBuilder
    private var currentCategoryIcon: some View {
        let icon = currentSelectedIcon
        if icon.isEmpty || !icon.hasPrefix("http") {
            if let uiImage = liveViewModel.menuTitleIcon {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
            }
        } else {
            SidebarRemoteIcon(icon: icon, size: 32) {
                if let uiImage = liveViewModel.menuTitleIcon {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                }
            }
            .scaledToFit()
        }
    }

    private var currentSelectedIcon: String {
        if let selected = liveViewModel.selectedCategory {
            return selected.icon
        } else if let firstCategory = liveViewModel.categories.first,
                  let firstSubCategory = firstCategory.subList.first {
            return firstSubCategory.icon
        }
        return ""
    }

    private func randomizePreset() {
        let presets = colorScheme == .dark ? Self.brightPresets : Self.darkPresets
        currentPreset = presets.randomElement() ?? .aurora
    }
}

// MARK: - Sidebar 菜单项
struct SidebarMenuItem: View {

    @Environment(LiveViewModel.self) var liveViewModel
    @FocusState.Binding var focusState: FocusableField?
    let onSelectCategory: (Int, Int) -> Void
    var icon: String
    var title: String
    var index: Int
    var subItems: [LiveCategoryModel]
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 主分类按钮
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 14) {
                    // 图标
                    if icon.hasPrefix("http") {
                        SidebarRemoteIcon(icon: icon, size: 40) {
                            if let uiImage = liveViewModel.menuTitleIcon {
                                Image(uiImage: uiImage).resizable()
                            } else {
                                Image("placeholder").resizable()
                            }
                        }
                        .frame(width: 40, height: 40)
                        .cornerRadius(20)
                    } else if let uiImage = liveViewModel.menuTitleIcon {
                        Image(uiImage: uiImage)
                            .resizable()
                            .frame(width: 40, height: 40)
                            .cornerRadius(20)
                    }

                    Text(title)
                        .font(.system(size: 28))
                        .lineLimit(1)
                        .layoutPriority(1)
                        .frame(minWidth: 28 * 5, alignment: .leading)


                    Spacer()

                    // 展开箭头
                    Image(systemName: "chevron.right")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .animation(.easeInOut(duration: 0.15), value: isExpanded)
                }
                .padding(.vertical, 16)
                .padding(.horizontal, 16)
            }
            .buttonStyle(.card)
            .focused($focusState, equals: .leftMenu(index, 0))

            // 子分类列表
            if isExpanded {
                LazyVStack(alignment: .leading, spacing: 28) {
                    ForEach(Array(subItems.enumerated()), id: \.element.id) { subIndex, item in
                        SidebarSubMenuItem(
                            focusState: $focusState,
                            onSelectCategory: onSelectCategory,
                            icon: item.icon,
                            title: item.title,
                            subIndex: subIndex,
                            parentIndex: index
                        )
                        .environment(liveViewModel)
                    }
                }
                .padding(.leading, 10)
                .padding(.top, 28)
                .padding(.bottom, 8)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: isExpanded)
    }
}

// MARK: - Sidebar 子菜单项
struct SidebarSubMenuItem: View {

    @Environment(LiveViewModel.self) var liveViewModel
    @FocusState.Binding var focusState: FocusableField?
    let onSelectCategory: (Int, Int) -> Void
    var icon: String
    var title: String
    var subIndex: Int
    var parentIndex: Int

    private var isSelected: Bool {
        liveViewModel.selectedSubListIndex == subIndex &&
        liveViewModel.selectedMainListCategory?.title == liveViewModel.categories[safe: parentIndex]?.title
    }

    var body: some View {
        Button {
            selectSubCategory()
        } label: {
            HStack(spacing: 12) {
                // 选中指示条
                RoundedRectangle(cornerRadius: 3)
                    .fill(isSelected ? Color.accentColor : Color.clear)
                    .frame(width: 5, height: 30)

                // 图标
                if icon.hasPrefix("http") {
                    SidebarRemoteIcon(icon: icon, size: 32) {
                        if let uiImage = liveViewModel.menuTitleIcon {
                            Image(uiImage: uiImage).resizable()
                        } else {
                            Image("placeholder").resizable()
                        }
                    }
                    .frame(width: 32, height: 32)
                    .cornerRadius(16)
                } else if let uiImage = liveViewModel.menuTitleIcon {
                    Image(uiImage: uiImage)
                        .resizable()
                        .frame(width: 32, height: 32)
                        .cornerRadius(16)
                }

                Text(title)
                    .font(.system(size: 24, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
        }
        .buttonStyle(.card)
        .focused($focusState, equals: .leftMenu(parentIndex, subIndex + 1))
    }

    private func selectSubCategory() {
        onSelectCategory(parentIndex, subIndex)
    }
}

private struct SidebarRemoteIcon<Placeholder: View>: View {
    let icon: String
    let size: CGFloat
    @ViewBuilder let placeholder: () -> Placeholder
    @Environment(\.usesFullUI) private var usesFullUI
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let url = URL(string: icon)
        let image = usesFullUI
            ? KFImage.tvListThumbnail(url: url, size: CGSize(width: size, height: size), displayScale: displayScale)
            : KFImage(url)
        image.placeholder { placeholder() }.resizable()
    }
}

// MARK: - 安全数组访问扩展
extension Array {
    subscript(safe index: Index) -> Element? {
        return indices.contains(index) ? self[index] : nil
    }
}
