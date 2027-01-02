import AngelLiveCore
import SwiftUI

#if !os(tvOS)
/// 按当前外观解析系统次级标签色，保留增强对比度设置，避免在视图取到外观之前固定颜色。
struct GuideIdentifierStyle: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        #if os(macOS)
        var color = Color(nsColor: .secondaryLabelColor).resolve(in: environment)
        color.opacity = max(color.opacity, 0.70)
        #else
        var color = Color(uiColor: .secondaryLabel).resolve(in: environment)
        color.opacity = max(color.opacity, 0.82)
        #endif
        return Color(color)
    }
}

struct ChannelBindingPicker: View {
    @Bindable var model: ChannelBindingPickerModel
    @Environment(\.colorScheme) private var scheme
    @FocusState private var searching: Bool
    @State private var cursor: Int?
    @State private var scrolling = 0
    private var dark: Bool { scheme == .dark }
    private var secondary: Color { .guideRGB(dark ? 0x2C2C2E : 0xF2F3F7) }
    private var panel: Color { .guideRGB(dark ? 0x1C1C1E : 0xFFFFFF) }
    private var ink: Color { .guideRGB(dark ? 0xF2F2F7 : 0x1C1C1E) }
    private var selectedInk: Color { .guideRGB(dark ? 0x111318 : 0xFFFFFF) }
    private var activeInk: Color { .guideRGB(dark ? 0xFF7A59 : 0xD84622) }
    private var rows: [ChannelBindingPickerModel.Item] { model.recommended + model.results }
    #if os(macOS)
    private let height: CGFloat = 52
    private let inset: CGFloat = 12
    #else
    private let height: CGFloat = 64
    private let inset: CGFloat = 16
    #endif

    var body: some View {
        let search = model.search
        VStack(spacing: 10) {
            #if os(iOS)
            HStack {
                Text("绑定节目单频道").font(.headline)
                Spacer()
                Button { model.presented = false } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                        .frame(width: 28, height: 28).background(secondary, in: Circle())
                        .frame(width: 44, height: 44).contentShape(.rect)
                }
                .accessibilityLabel("关闭")
            }
            #endif
            summary
            searchBar
            if model.sources.count > 1 { sourceBar }
            if let message = model.error {
                Button { model.refreshed = UUID() } label: {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                }
            }
            list
        }
        .buttonStyle(.plain)
        .monospacedDigit()
        .padding(.horizontal, inset).padding(.top, inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.guideRGB(dark ? 0x101013 : 0xF5F5F9).ignoresSafeArea())
        .task { await model.summary() }
        .task(id: search) {
            cursor = nil
            await model.load(search)
        }
        #if os(macOS)
        .onAppear { searching = true }
        .onKeyPress(.downArrow) { move(by: 1) }
        .onKeyPress(.upArrow) { move(by: -1) }
        .onKeyPress(.return) { commit(); return .handled }
        .onExitCommand { model.presented = false }
        #else
        .sensoryFeedback(.selection, trigger: model.feedback)
        #endif
    }

    private var summary: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                ChannelLogoSurface(name: model.name, artwork: model.artwork, size: .switcher)
                    .frame(width: 44, height: 25).clipShape(.rect(cornerRadius: 5, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: model.name).font(.system(size: 15, weight: .semibold))
                    Text(verbatim: ["tvg-id: " + (model.tvgID.isEmpty ? "—" : model.tvgID), model.group]
                        .filter { !$0.isEmpty }.joined(separator: " / "))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                let tone = model.warning != nil ? Color.guideRGB(dark ? 0xFCD34D : 0x92400E)
                    : model.manual ? .guideRGB(dark ? 0x68A4FA : 0x1D6FE8) : Color.secondary
                Text(model.status).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(tone).padding(.horizontal, 8).frame(height: 24)
                    .background(tone.opacity(0.12), in: Capsule(style: .continuous))
            }
            HStack(spacing: 8) {
                mode("恢复自动匹配", .automatic)
                mode("不关联节目单", .unbound)
            }
        }
        .padding(12).background(panel, in: .rect(cornerRadius: 16, style: .continuous))
    }

    private func mode(_ text: String, _ value: ChannelBindingOverride) -> some View {
        let selected = model.choice == value
        return Button { model.choose(value) } label: {
            Text(text).font(.system(size: 14, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.86)
                .foregroundStyle(selected ? selectedInk : Color.primary)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(selected ? ink : secondary, in: .rect(cornerRadius: 9, style: .continuous))
                .frame(minHeight: 44).contentShape(.rect)
        }
        .padding(.vertical, -5)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索频道名称或 xmltv-id…", text: $model.query)
                .textFieldStyle(.plain).focused($searching).autocorrectionDisabled()
                #if os(macOS)
                .onSubmit(commit)
                #endif
            if !model.query.isEmpty {
                Button { model.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .accessibilityLabel("清空搜索")
            }
        }
        .font(.system(size: 15))
        .padding(.horizontal, 10).frame(height: 36)
        .background(Color.primary.opacity(0.065), in: .rect(cornerRadius: 10, style: .continuous))
    }

    private var sourceBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                chip(nil, text: "全部来源")
                ForEach(model.sources) { source in chip(source.id, text: source.host) }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func chip(_ key: String?, text: String) -> some View {
        let selected = key == model.source
        return Button { model.source = key } label: {
            Text(verbatim: text).font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? selectedInk : .primary)
                .padding(.horizontal, 12).frame(height: 28)
                .background(selected ? ink : panel, in: Capsule(style: .continuous))
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !model.recommended.isEmpty {
                        section("推荐匹配", items: model.recommended, offset: 0)
                    }
                    if !model.results.isEmpty {
                        section(model.resultsTitle, items: model.results, offset: model.recommended.count)
                    } else if model.recommended.isEmpty && !model.busy && model.error == nil {
                        Text("暂无匹配的频道").font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 24)
                    }
                    if model.busy || model.canLoadMore {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(8)
                            .task(id: model.results.count) { await model.more() }
                    }
                }
                .padding(.bottom, 20)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: scrolling) { _, _ in
                if let cursor { proxy.scrollTo(cursor, anchor: .center) }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, items: [ChannelBindingPickerModel.Item], offset: Int) -> some View {
        Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            .padding(.top, 8).padding(.bottom, 7).padding(.leading, 8).accessibilityAddTraits(.isHeader)
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            let top: CGFloat = index == 0 ? 16 : 0
            let bottom: CGFloat = index == items.count - 1 ? 16 : 0
            row(item, highlight: cursor == index + offset)
                .background(panel)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom,
                                                  bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous))
                .overlay(alignment: .bottom) {
                    if bottom == 0 { Divider().padding(.leading, 12) }
                }
                .id(index + offset)
        }
    }

    private func row(_ item: ChannelBindingPickerModel.Item, highlight: Bool) -> some View {
        let selected = item.id == model.chosen
        return Button { model.choose(item.choice) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        marked(item.name).font(.system(size: 15, weight: .semibold)).layoutPriority(1)
                        marked("ID: " + item.id.xml + (model.sources.count > 1 ? " · " + item.host : ""))
                            .font(.system(size: 12)).foregroundStyle(GuideIdentifierStyle())
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Text(verbatim: item.ambiguous ? "频道标识冲突，暂不可绑定" : item.preview)
                        .font(.system(size: 12.5)).foregroundStyle(.secondary)
                }
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color.guideRGB(dark ? 0xE04E2A : 0xD84622))
                }
            }
            .padding(.horizontal, 12).frame(height: height)
            .background {
                if selected || highlight {
                    Self.selectionFill(dark: dark, highlighted: highlight)
                }
            }
            .contentShape(.rect)
        }
        .disabled(item.ambiguous)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    static func selectionFill(dark: Bool, highlighted: Bool) -> some View {
        let tint = dark ? Color.guideRGB(0xE04E2A).opacity(0.14) : .guideRGB(0xFFF3EE)
        return RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(highlighted ? Color.accentColor.opacity(0.15) : tint)
            .padding(4)
    }

    private func marked(_ text: String) -> Text {
        var value = AttributedString(text)
        let term = model.search.text
        if !term.isEmpty, let range = value.range(of: term, options: [.caseInsensitive, .widthInsensitive]) {
            value[range].foregroundColor = activeInk
        }
        return Text(value)
    }

    #if os(macOS)
    private func move(by amount: Int) -> KeyPress.Result {
        guard !rows.isEmpty else { return .ignored }
        let start = amount > 0 ? -1 : rows.count
        cursor = min(rows.count - 1, max(0, (cursor ?? start) + amount))
        scrolling += 1
        return .handled
    }

    private func commit() {
        guard rows.indices.contains(cursor ?? 0) else { return }
        let item = rows[cursor ?? 0]
        if !item.ambiguous { model.choose(item.choice) }
    }
    #endif
}
#endif
