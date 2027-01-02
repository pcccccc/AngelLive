#if os(tvOS)
import AngelLiveCore
import SwiftUI

public struct TelevisionChannelBindingPicker<ControlStyle: ButtonStyle>: View {
    @Bindable private var model: ChannelBindingPickerModel
    @FocusState private var focused: Target?
    @State private var editing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let controlStyle: ControlStyle

    private enum Target: Hashable {
        case automatic, unbound, search, field, retry, source(String?), result(ChannelBindingPickerModel.Item.ID)
    }

    public init(_ model: ChannelBindingPickerModel, controlStyle: ControlStyle) {
        self.model = model
        self.controlStyle = controlStyle
    }

    public var body: some View {
        let search = model.search
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("绑定节目单频道").font(.system(size: 32, weight: .semibold))
                Spacer()
                Text(model.status).font(.system(size: 23, weight: .medium)).foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                ChannelLogoSurface(name: model.name, artwork: model.artwork, size: .switcher)
                    .frame(width: 80, height: 45)
                Text(verbatim: model.name).font(.system(size: 25, weight: .semibold))
                Text(verbatim: model.group).font(.system(size: 23)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            HStack(spacing: 12) {
                action("恢复自动", target: .automatic, selected: model.choice == .automatic) { model.choose(.automatic) }
                action("不关联", target: .unbound, selected: model.unbound) { model.choose(.unbound) }
                action("搜索", target: .search, selected: editing) {
                    editing.toggle()
                    if editing { focused = .field } else { model.query = "" }
                }
            }
            .focusSection()
            if editing {
                TextField("搜索频道名称或 xmltv-id…", text: $model.query)
                    .font(.system(size: 24)).focused($focused, equals: .field)
            }
            if model.sources.count >= 2 { sources }
            if let error = model.error {
                action(error, target: .retry, selected: false) { model.refreshed = UUID() }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if !model.recommended.isEmpty { section("推荐匹配", model.recommended) }
                    if !model.results.isEmpty {
                        section(model.resultsTitle, model.results)
                    } else if model.recommended.isEmpty && !model.busy && model.error == nil {
                        Text("暂无匹配的频道").foregroundStyle(.secondary)
                    }
                    if model.busy || model.canLoadMore {
                        ProgressView().frame(maxWidth: .infinity)
                            .task(id: model.results.count) { await model.more() }
                    }
                }
            }
            .contentMargins(.vertical, 2, for: .scrollContent)
            .scrollClipDisabled(false).scrollIndicators(.hidden).focusSection()
        }
        .buttonStyle(.plain)
        .monospacedDigit()
        .defaultFocus($focused, .automatic)
        .task { await model.summary() }
        .task(id: search) { await model.load(search) }
    }

    private var sources: some View {
        GeometryReader { bounds in
            let allWidth: CGFloat = 132
            let gap: CGFloat = 12
            let sourceWidth = max(150, (bounds.size.width - allWidth - 2 * gap) / 2)
            ScrollView(.horizontal) {
                HStack(spacing: gap) {
                    action("全部来源", target: .source(nil), selected: model.source == nil) { model.source = nil }
                        .frame(width: allWidth)
                    ForEach(model.sources) { source in
                        action(source.host, target: .source(source.id), selected: model.source == source.id) {
                            model.source = source.id
                        }
                        .frame(width: sourceWidth)
                    }
                }
                .scrollTargetLayout()
                .padding(.vertical, 2)
            }
            .contentMargins(.horizontal, 24, for: .scrollContent)
            .scrollIndicators(.hidden).scrollClipDisabled(false)
            .scrollTargetBehavior(.viewAligned)
            .padding(.horizontal, -24)
            .clipped()
        }
        .frame(height: 60).focusSection()
    }

    private func action(_ label: String, target: Target, selected: Bool, perform: @escaping () -> Void) -> some View {
        let active = focused == target
        return Button(action: perform) {
            Text(verbatim: label).font(.system(size: 23, weight: .semibold)).lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 56)
                .foregroundStyle(active ? Color.guideRGB(0x111318) : .white)
                .background(active ? Color.white : .white.opacity(selected ? 0.22 : 0.07), in: Capsule(style: .continuous))
                .scaleEffect(active && !reduceMotion ? 1.02 : 1)
                .padding(.horizontal, target == .retry ? 6 : 3)
        }
        // 电视端系统 plain 仍会为获焦按钮包一层底板，复用宿主设置行只保留按压反馈的样式。
        .buttonStyle(controlStyle).focusEffectDisabled().focused($focused, equals: target)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func rowBackground(_ active: Bool, _ selected: Bool) -> Color {
        active ? .white : selected ? .guideRGB(0xE04E2A).opacity(0.22) : .white.opacity(0.07)
    }

    @ViewBuilder private func section(_ title: String, _ items: [ChannelBindingPickerModel.Item]) -> some View {
        Text(title).font(.system(size: 23, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.top, 4).accessibilityAddTraits(.isHeader)
        ForEach(items) { item in
            let target = Target.result(item.id)
            let active = focused == target
            let selected = model.chosen == item.id
            Button { model.choose(item.choice) } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(verbatim: item.name).font(.system(size: 25, weight: .semibold)).layoutPriority(1)
                            Text(verbatim: "ID: " + item.id.xml + (model.sources.count > 1 ? " · " + item.host : ""))
                                .truncationMode(.middle)
                        }
                        Text(verbatim: item.ambiguous ? "频道标识冲突，暂不可绑定" : item.preview)
                    }
                    .font(.system(size: 23)).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if selected {
                        Image(systemName: "checkmark").font(.system(size: 24, weight: .bold))
                            .foregroundStyle(Color.guideRGB(active ? 0xC93400 : 0xFF8B6B))
                    }
                }
                .foregroundStyle(active ? Color.guideRGB(0x111318) : .white)
                .padding(.horizontal, 18).frame(height: 92)
                .background(rowBackground(active, selected), in: .rect(cornerRadius: 18, style: .continuous))
                .scaleEffect(active && !reduceMotion ? 1.02 : 1)
                // 640pt 抽屉减去两侧 24pt，留出放大后的水平增量，避免裁掉圆角。
                .padding(.horizontal, 6)
            }
            .buttonStyle(controlStyle).focusEffectDisabled().focused($focused, equals: target)
            .disabled(item.ambiguous)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}
#endif
