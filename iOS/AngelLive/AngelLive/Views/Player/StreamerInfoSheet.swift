//
//  StreamerInfoSheet.swift
//  AngelLive
//
//  Created by pangchong on 12/26/25.
//

import SwiftUI
import AngelLiveCore
import AngelLiveDependencies
import Kingfisher
import SharedAssets

/// 主播详细信息弹窗
struct StreamerInfoSheet: View {
    let room: LiveModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.presentToast) private var presentToast
    @Environment(\.openURL) private var openURL
    @Environment(\.displayScale) private var displayScale
    @State private var translationSettings = RoomTranslationSettings.shared
    @State private var translationService = RoomTitleTranslationService.shared

    var body: some View {
        NavigationStack {
            List {
                Section {
                    headerSection
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                if !room.isDirectStreamRoom { roomInfoSection }
                Section {
                    Button(action: copyLink) {
                        Label { Text(room.isDirectStreamRoom ? "复制直链" : "复制直播间链接") } icon: {
                            KubaiLineIcon(.copy, progress: 0, size: 20, strokeWidth: 2.1)
                        }
                    }
                    Button(action: openInBrowser) {
                        Label { Text("在浏览器中打开") } icon: {
                            KubaiLineIcon(.externalLink, progress: 0, size: 20, strokeWidth: 2.1)
                        }
                    }
                }
                .foregroundStyle(.primary)
                .disabled(!PlatformHostBehavior.canResolveOriginalRoomURL(for: room))
            }
            .listStyle(.insetGrouped)
            .roomTitleTranslationTask(room.roomTitle, enabled: !room.isDirectStreamRoom)
            .playerSheetNavigation(Text(room.isDirectStreamRoom ? "直链详情" : "主播信息")) { dismiss() }
        }
    }

    // MARK: - Header Section

    private var headerSection: some View {
        VStack(spacing: 12) {
            // 主播头像
            if let avatarURL = URL(string: room.userHeadImg), !room.userHeadImg.isEmpty {
                KFAnimatedImage.pluginURL(avatarURL, liveType: room.liveType)
                    .playerAvatar(diameter: 80, displayScale: displayScale)
                    .placeholder {
                        Circle()
                            .fill(.quaternary)
                            .overlay {
                                avatarPlaceholderIcon
                            }
                    }
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 80, height: 80)
                    .clipShape(Circle())
                    .overlay {
                        Circle()
                            .stroke(.quaternary, lineWidth: 2)
                    }
            } else {
                Circle()
                    .fill(.quaternary)
                    .frame(width: 80, height: 80)
                    .overlay {
                        avatarPlaceholderIcon
                    }
            }

            // 主播名称
            Text(room.userName.orDash)
                .font(.title2.bold())
                .foregroundStyle(.primary)

            // 平台标签
            platformBadge
        }
    }

    private var avatarPlaceholderIcon: some View {
        PlayerChrome.avatarPlaceholder(for: room, size: 34, color: Color(uiColor: .tertiaryLabel))
    }

    private var platformBadge: some View {
        Text(room.liveType.platformName)
            .font(.caption.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(room.liveType.platformColor, in: Capsule())
    }

    // MARK: - Room Info Section

    private var roomInfoSection: some View {
        Section("直播间信息") {
            LabeledContent("原始标题", value: room.roomTitle.orDash)
            if translatedTitle != nil {
                LabeledContent("译文") { TranslatedRoomTitle(room.roomTitle.orDash) }
            }
            LabeledContent("房间号", value: room.roomId)
            if let count = room.liveWatchedCount, !count.isEmpty {
                LabeledContent("观看人数", value: count)
            }
        }
    }

    private var translatedTitle: String? {
        guard translationSettings.isEnabled else { return nil }
        let translated = translationService.displayTitle(for: room.roomTitle)
        guard translated != room.roomTitle else { return nil }
        return translated
    }

    // MARK: - Actions

    private var menu: RoomOriginalLinkMenu { RoomOriginalLinkMenu(displayScale: displayScale) }

    private func copyLink() {
        menu.copy(for: room) { presentToast($0) }
    }

    private func openInBrowser() {
        Task {
            if let url = await menu.resolve(for: room, presentToast: { presentToast($0) }) {
                openURL(url)
            }
        }
    }
}

// MARK: - LiveType Extension

extension LiveType {
    /// 平台名称
    var platformName: String {
        LiveParseTools.getLivePlatformName(self)
    }

    /// 平台主题色
    var platformColor: Color {
        if let hex = PlatformHostBehavior.themeColorHex(for: self),
           let color = Color(hex: hex) {
            return color
        }
        return Color.generated(from: rawValue)
    }

}

private extension Color {
    init?(hex: String) {
        var normalized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.hasPrefix("#") {
            normalized.removeFirst()
        }
        guard let value = UInt64(normalized, radix: 16) else { return nil }
        switch normalized.count {
        case 6:
            self.init(
                red: Double((value >> 16) & 0xff) / 255,
                green: Double((value >> 8) & 0xff) / 255,
                blue: Double(value & 0xff) / 255
            )
        case 8:
            self.init(
                red: Double((value >> 16) & 0xff) / 255,
                green: Double((value >> 8) & 0xff) / 255,
                blue: Double(value & 0xff) / 255,
                opacity: Double((value >> 24) & 0xff) / 255
            )
        default:
            return nil
        }
    }

    static func generated(from seed: String) -> Color {
        let scalars = seed.unicodeScalars.map(\.value)
        let hash = scalars.reduce(UInt32(2166136261)) { ($0 ^ $1) &* 16777619 }
        let hue = Double(hash % 360) / 360.0
        return Color(hue: hue, saturation: 0.62, brightness: 0.78)
    }
}

#Preview {
    StreamerInfoSheet(
        room: LiveModel(
            userName: "测试主播",
            roomTitle: "今天来玩游戏！",
            roomCover: "",
            userHeadImg: "",
            liveType: .placeholder,
            liveState: "1",
            userId: "12345",
            roomId: "67890",
            liveWatchedCount: "1.2万"
        )
    )
}
