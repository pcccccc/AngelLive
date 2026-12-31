#if canImport(KSPlayer)
import SwiftUI
import Observation
import AngelLiveCore
import AngelLiveDependencies
import AppKit
import Kingfisher
import SharedAssets

extension MacShortDramaPlayerView {
    func episodeOverlay(size: CGSize) -> some View {
        ZStack(alignment: .trailing) {
            Color.black.opacity(0.35)
                .contentShape(Rectangle())
                .onTapGesture { closeEpisodes() }
                .accessibilityHidden(true)
            MacShortDramaEpisodesPanel(room: room, model: model, onSelect: selectEpisode, onClose: closeEpisodes)
                .macPlayerDrawerPlacement(in: size)
        }
    }
}

private struct MacShortDramaEpisodesPanel: View {
    @Environment(\.displayScale) private var displayScale
    let room: LiveModel
    let model: ShortDramaPlaybackModel
    let onSelect: (String) -> Void
    let onClose: () -> Void
    @State private var browseGroupID: String?

    private struct GridPosition: Equatable {
        let groupID: String?
        let episodeIDs: [String]
        let width: CGFloat
    }

    init(room: LiveModel, model: ShortDramaPlaybackModel,
         onSelect: @escaping (String) -> Void, onClose: @escaping () -> Void) {
        self.room = room
        self.model = model
        self.onSelect = onSelect
        self.onClose = onClose
        let groups = ShortDramaEpisodeGroup.make(from: model.episodes)
        _browseGroupID = State(initialValue: groups.first { $0.contains(episodeID: model.selectedEpisodeID) }?.id
            ?? groups.first?.id)
    }

    private var groups: [ShortDramaEpisodeGroup] { ShortDramaEpisodeGroup.make(from: model.episodes) }
    private var selectedGroup: ShortDramaEpisodeGroup? {
        groups.first { $0.id == browseGroupID }
            ?? groups.first { $0.contains(episodeID: model.selectedEpisodeID) }
            ?? groups.first
    }
    private var visibleEpisodes: [ShortDramaEpisode] { selectedGroup?.episodes ?? [] }
    private var poster: KFImage {
        let url = URL(string: room.roomCover)
        return .downsampled(
            url,
            size: CGSize(width: 75, height: 105),
            displayScale: displayScale,
            liveType: room.liveType
        )
    }

    private var scrollEpisodeID: String? {
        selectedGroup?.contains(episodeID: model.selectedEpisodeID) == true
            ? model.selectedEpisodeID : visibleEpisodes.first?.id
    }

    var body: some View {
        MacPlayerDrawer(title: "选集", onClose: onClose) {
            Text("可播 \(model.episodes.count) 集")
        } content: {
            if groups.count > 1 {
                HStack(spacing: 8) {
                    Text("剧集区间").accessibilityHidden(true)
                    MacShortDramaGroupPicker(groups: groups, selection: Binding(
                        get: { selectedGroup?.id ?? "" },
                        set: { browseGroupID = $0 }
                    ))
                    .fixedSize()
                    Spacer(minLength: 0)
                }
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white)
            }
            GeometryReader { geometry in
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            HStack(alignment: .top, spacing: 12) {
                                poster.resizable().scaledToFill()
                                    .frame(width: 60, height: 84).clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(room.roomTitle.isEmpty ? room.userName.orDash : room.roomTitle)
                                        .font(.headline).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
                                    if let name = model.selectedEpisode?.cdn.displayName, !name.isEmpty {
                                        Text(name).font(.caption).foregroundStyle(.white.opacity(0.72)).fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 48), spacing: 8)], spacing: 8) {
                                ForEach(visibleEpisodes) { episode in
                                    let selected = episode.id == model.selectedEpisodeID
                                    Button { onSelect(episode.id) } label: {
                                        ZStack(alignment: .topTrailing) {
                                            Text("\(episode.number)")
                                                .font(.body.weight(selected ? .semibold : .regular))
                                                .frame(maxWidth: .infinity, minHeight: 48)
                                            if selected {
                                                Image(systemName: "play.fill").font(.system(size: 10)).padding(5)
                                            }
                                        }
                                        .foregroundStyle(.white)
                                        .background(.white.opacity(selected ? 0.12 : 0.045), in: RoundedRectangle(cornerRadius: 10))
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? .white : .white.opacity(0.08), lineWidth: selected ? 1.5 : 1)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .id(episode.id)
                                    .accessibilityLabel("第 \(episode.number) 集\(selected ? "，当前集" : "")")
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .task(id: GridPosition(groupID: selectedGroup?.id,
                                           episodeIDs: visibleEpisodes.map(\.id), width: geometry.size.width)) {
                        // Browsing ranges and resizing reveal current or first within this range.
                        // Playback sampling and manual scrolling never change this key.
                        guard let id = scrollEpisodeID else { return }
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
        .onChange(of: model.episodes.map(\.id)) { _, _ in
            guard !groups.contains(where: { $0.id == browseGroupID }) else { return }
            browseGroupID = groups.first { $0.contains(episodeID: model.selectedEpisodeID) }?.id
                ?? groups.first?.id
        }
    }
}

/// Keep the native popup's intrinsic bezel while making its surrounding row a 44pt target.
private struct MacShortDramaGroupPicker: NSViewRepresentable {
    let groups: [ShortDramaEpisodeGroup]
    @Binding var selection: String

    func makeNSView(context: Context) -> MacShortDramaGroupPickerView {
        MacShortDramaGroupPickerView()
    }

    func updateNSView(_ view: MacShortDramaGroupPickerView, context: Context) {
        view.onSelect = { selection = $0 }
        view.update(groups: groups, selectedID: selection)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MacShortDramaGroupPickerView, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }
}

private final class MacShortDramaGroupPickerView: NSView {
    private let popup = MacShortDramaGroupPopUpButton(frame: .zero, pullsDown: false)
    var onSelect: ((String) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let darkAqua = NSAppearance(named: .darkAqua)
        appearance = darkAqua
        setAccessibilityElement(false)
        popup.appearance = darkAqua
        popup.font = .systemFont(ofSize: 15, weight: .medium)
        popup.controlSize = .regular
        popup.autoenablesItems = false
        popup.setAccessibilityLabel("剧集区间")
        popup.target = self
        popup.action = #selector(selectionChanged)
        addSubview(popup)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        NSSize(width: popup.intrinsicContentSize.width, height: 44)
    }

    override func layout() {
        super.layout()
        let height = popup.intrinsicContentSize.height
        popup.frame = NSRect(x: 0, y: (bounds.height - height) / 2, width: bounds.width, height: height)
    }

    func update(groups: [ShortDramaEpisodeGroup], selectedID: String) {
        let items = popup.itemArray
        if items.count != groups.count || zip(items, groups).contains(where: {
            $0.0.representedObject as? String != $0.1.id || $0.0.title != $0.1.title
        }) {
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.font = popup.font
            for group in groups {
                let item = NSMenuItem(title: group.title, action: nil, keyEquivalent: "")
                item.representedObject = group.id
                menu.addItem(item)
            }
            popup.menu = menu
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
        if popup.selectedItem?.representedObject as? String != selectedID {
            popup.select(popup.itemArray.first { $0.representedObject as? String == selectedID })
        }
    }

    // The child handles its normal bezel. Only clicks in this view's own padding
    // arrive here; NSView's hit testing confines the extension to the 44pt bounds.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(popup)
        popup.performClick(nil)
    }

    @objc private func selectionChanged() {
        guard let id = popup.selectedItem?.representedObject as? String else { return }
        onSelect?(id)
    }
}

private final class MacShortDramaGroupPopUpButton: NSPopUpButton {
    override func accessibilityFrame() -> NSRect {
        guard let superview, let window else { return super.accessibilityFrame() }
        return window.convertToScreen(superview.convert(superview.bounds, to: nil))
    }
}
#endif
