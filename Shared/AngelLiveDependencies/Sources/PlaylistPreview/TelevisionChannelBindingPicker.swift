#if os(tvOS)
import AngelLiveCore
import SwiftUI

public struct TelevisionChannelBindingPicker: View {
    @Bindable private var model: ChannelBindingPickerModel
    @FocusState private var focused: Target?
    @State private var editing = false

    private enum Target: Hashable {
        case automatic, unbound, search, field, source(String?), result(ChannelBindingPickerModel.Item.ID, Bool)
    }

    public init(_ model: ChannelBindingPickerModel) { self.model = model }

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
            if model.sources.count >= 2 {
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        action("全部来源", target: .source(nil), selected: model.source == nil) { model.source = nil }
                        ForEach(model.sources) { source in
                            action(source.host, target: .source(source.id), selected: model.source == source.id) {
                                model.source = source.id
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden).focusSection()
            }
            if let error = model.error {
                action(error, target: .source("retry"), selected: false) { model.refreshed = UUID() }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if !model.recommended.isEmpty { section("推荐匹配", model.recommended, recommended: true) }
                    if !model.results.isEmpty {
                        section(search.text.isEmpty ? "全部节目单频道（\(model.total)）" : "搜索结果",
                                model.results, recommended: false)
                    } else if !model.busy {
                        Text("暂无匹配的频道").foregroundStyle(.secondary)
                    }
                    if model.busy || model.canLoadMore {
                        ProgressView().frame(maxWidth: .infinity)
                            .task(id: model.results.count) { await model.more() }
                    }
                }
            }
            .scrollIndicators(.hidden).focusSection()
        }
        .monospacedDigit()
        .defaultFocus($focused, .automatic)
        .task { await model.summary() }
        .task(id: search) { await model.load(search) }
    }

    private func action(_ label: String, target: Target, selected: Bool, perform: @escaping () -> Void) -> some View {
        let active = focused == target
        return Button(action: perform) {
            Text(verbatim: label).font(.system(size: 23, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 56)
                .foregroundStyle(active ? Color.guideRGB(0x111318) : .white)
                .background(background(active, selected), in: Capsule(style: .continuous))
        }
        .buttonStyle(.plain).focusEffectDisabled().focused($focused, equals: target)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func background(_ active: Bool, _ selected: Bool) -> Color {
        active ? .white : selected ? .guideRGB(0xE04E2A).opacity(0.22) : .white.opacity(0.07)
    }

    @ViewBuilder private func section(_ title: String, _ items: [ChannelBindingPickerModel.Item], recommended: Bool) -> some View {
        Text(title).font(.system(size: 23, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.top, 4).accessibilityAddTraits(.isHeader)
        ForEach(items) { item in
            let target = Target.result(item.id, recommended)
            let active = focused == target
            let selected = model.chosen == item.id
            Button { model.choose(item.choice) } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(verbatim: item.name).font(.system(size: 25, weight: .semibold)).layoutPriority(1)
                            Text(verbatim: "ID: " + item.id.xml + (model.sources.count > 1 ? " · " + item.host : ""))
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
                .background(background(active, selected), in: .rect(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain).focusEffectDisabled().focused($focused, equals: target)
            .disabled(item.ambiguous)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}
#endif
