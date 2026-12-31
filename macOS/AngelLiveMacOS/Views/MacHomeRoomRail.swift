import AngelLiveCore
import AngelLiveDependencies
import SwiftUI

enum MacHomeRoomOpenMode: Equatable {
    case direct
    case favorite
}

struct MacHomePluginSection: View {
    let entry: HomeSectionEntry

    private var subtitle: String {
        let source = entry.section.personalized
            ? "为你推荐 · 来自 \(entry.pluginDisplayName)"
            : "来自 \(entry.pluginDisplayName)"
        guard let text = entry.section.subtitle, !text.isEmpty else { return source }
        return "\(text) · \(source)"
    }

    private var route: PluginHomeCategoryRoute? {
        entry.section.seeAllTarget.map {
            PluginHomeCategoryRoute(
                pluginId: entry.pluginId,
                liveType: entry.liveType,
                category: $0,
                fallbackTitle: entry.section.title
            )
        }
    }

    var body: some View {
        MacHomeRoomRail(
            title: entry.section.title,
            subtitle: subtitle,
            rooms: entry.section.items.map(\.room),
            route: route,
            openMode: .direct, usesPosters: entry.usesPosters
        )
    }
}

struct MacHomeRoomRail: View {
    let title: String
    let subtitle: String?
    let rooms: [LiveModel]
    var trailingTitle: String?
    var trailingAction: (() -> Void)?
    var route: PluginHomeCategoryRoute?
    let openMode: MacHomeRoomOpenMode
    var usesPosters = false

    @Environment(FullscreenPlayerManager.self) private var fullscreenPlayerManager
    @Environment(ToastManager.self) private var toastManager
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.title3.weight(.semibold))
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 12)
                if let route {
                    NavigationLink(value: route) {
                        MacHomeSeeAllLabel()
                    }
                    .buttonStyle(.borderless)
                } else if let trailingTitle, let trailingAction {
                    Button(action: trailingAction) {
                        MacHomeSeeAllLabel(title: trailingTitle)
                    }
                    .buttonStyle(.borderless)
                } else if !rooms.isEmpty {
                    NavigationLink {
                        MacHomeAllRoomsView(
                            title: title,
                            rooms: rooms,
                            openMode: openMode, usesPosters: usesPosters
                        )
                    } label: {
                        MacHomeSeeAllLabel()
                    }
                    .buttonStyle(.borderless)
                }
            }

            if usesPosters {
                MacPosterGrid(padded: false) {
                    ForEach(rooms) { room in
                        LiveRoomCardButton(room: room) { MacPosterCard(room: room) }
                    }
                }
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.adaptive(minimum: 196, maximum: 248), spacing: 12)
                    ],
                    alignment: .leading,
                    spacing: 18
                ) {
                    ForEach(rooms) { room in
                        MacHomeRoomTile(room: room) {
                            open(room)
                        }
                    }
                }
            }
        }
    }

    private func open(_ room: LiveModel) {
        if openMode == .favorite, room.liveState == LiveState.close.rawValue,
           !MacRoomPlaybackRouting.isOnDemand(room) {
            toastManager.show(icon: "tv.slash", message: "主播已下播")
        } else {
            fullscreenPlayerManager.openRoom(room, openWindow: openWindow)
        }
    }
}

private struct MacHomeSeeAllLabel: View {
    var title = "全部"

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .frame(minHeight: 24)
        .contentShape(Rectangle())
    }
}

private struct MacHomeRoomTile: View {
    let room: LiveModel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            LiveRoomCard(room: room)
                .frame(maxWidth: .infinity)
                .padding(7)
        }
        .buttonStyle(MacRoomCardButtonStyle())
        .macRoomCardHoverEffect()
        .modifier(MacHomeRoomAccessibility(room: room))
    }
}

private struct MacHomeRoomAccessibility: ViewModifier {
    let room: LiveModel

    func body(content: Content) -> some View {
        content
            .accessibilityLabel("\(room.macDisplayTitle)，\(room.userName)")
            .accessibilityHint("打开直播间")
    }
}

private struct MacHomeAllRoomsView: View {
    let title: String
    let rooms: [LiveModel]
    let openMode: MacHomeRoomOpenMode
    var usesPosters = false

    @Environment(FullscreenPlayerManager.self) private var fullscreenPlayerManager
    @Environment(ToastManager.self) private var toastManager
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ScrollView {
            if usesPosters {
                MacPosterGrid(padded: false) {
                    ForEach(rooms) { room in
                        LiveRoomCardButton(room: room) { MacPosterCard(room: room) }
                    }
                }
                .padding(24)
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.adaptive(minimum: 196, maximum: 248), spacing: 16)
                    ],
                    spacing: 22
                ) {
                    ForEach(rooms) { room in
                        Button {
                            open(room)
                        } label: {
                            LiveRoomCard(room: room)
                        }
                        .buttonStyle(MacRoomCardButtonStyle())
                        .macRoomCardHoverEffect()
                        .modifier(MacHomeRoomAccessibility(room: room))
                    }
                }
                .padding(24)
            }
        }
        .background(AppConstants.Colors.primaryBackground)
        .navigationTitle(title)
    }

    private func open(_ room: LiveModel) {
        if openMode == .favorite, room.liveState == LiveState.close.rawValue,
           !MacRoomPlaybackRouting.isOnDemand(room) {
            toastManager.show(icon: "tv.slash", message: "主播已下播")
        } else {
            fullscreenPlayerManager.openRoom(room, openWindow: openWindow)
        }
    }
}
