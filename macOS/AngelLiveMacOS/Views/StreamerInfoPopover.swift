//
//  StreamerInfoPopover.swift
//  AngelLiveMacOS
//
//  Created by pangchong on 5/25/26.
//

import SharedAssets
import SwiftUI
import AppKit
import AngelLiveCore
import AngelLiveDependencies

/// 主播详细信息弹窗（macOS Popover 形态，对应 iOS 的 StreamerInfoSheet）
struct StreamerInfoPopover: View {
    let room: LiveModel
    @Environment(\.openURL) private var openURL
    @Environment(ToastManager.self) private var toastManager: ToastManager?
    @Environment(\.usesFullUI) private var usesFullUI
    @Environment(\.colorScheme) private var colorScheme
    @State private var translationSettings = RoomTranslationSettings.shared
    @State private var translationService = RoomTitleTranslationService.shared

    var body: some View {
        VStack(spacing: 20) {
            headerSection

            roomInfoSection

            actionButtons
        }
        .padding(usesFullUI ? 16 : 20)
        .frame(width: 340)
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(spacing: 10) {
            RemoteAvatarView(url: URL(string: room.userHeadImg), size: 72) {
                Circle()
                    .fill(Color.gray.opacity(0.3))
                    .overlay(
                        Image(systemName: "person.fill")
                            .resizable()
                            .scaledToFit()
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(14)
                    )
            }
            .overlay(
                Circle().stroke(Color.primary.opacity(0.15), lineWidth: 1)
            )

            Text(room.userName.orDash)
                .font(.title3.bold())
                .foregroundStyle(.primary)
                .lineLimit(1)

            platformBadge
        }
    }

    private var platformBadge: some View {
        Text(room.liveType.platformName)
            .font(.caption.bold())
            .foregroundStyle(usesFullUI ? Color.primary : .white)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(usesFullUI ? AnyShapeStyle(.background.secondary) : AnyShapeStyle(room.liveType.platformColor), in: Capsule())
    }

    // MARK: - Room Info

    private var infoLabelStyle: AnyShapeStyle {
        usesFullUI && colorScheme == .light
            ? AnyShapeStyle(Color.primary.opacity(0.78))
            : AnyShapeStyle(.secondary)
    }

    private var roomInfoSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            infoRow(
                icon: "tv",
                title: usesFullUI ? "原始标题" : "直播间标题",
                value: room.roomTitle.orDash
            )

            if translatedTitle != nil {
                Divider()
                translatedTitleRow
            }

            Divider()

            infoRow(icon: "number", title: "房间号", value: room.roomId.orDash, numeric: true)

            if let watched = watchedTitle {
                Divider()
                infoRow(icon: "eye", title: "观看人数", value: watched, numeric: true)
            }
        }
        .padding(14)
        .background(
            usesFullUI ? AnyShapeStyle(.background.secondary) : AnyShapeStyle(.regularMaterial),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .roomTitleTranslationTask(room.roomTitle, enabled: usesFullUI)
    }

    private var watchedTitle: String? {
        if usesFullUI { return PlaybackDisplay.popularityTitle(room.liveWatchedCount) }
        return room.liveWatchedCount.flatMap { $0.isEmpty ? nil : $0 }
    }

    private var translatedTitle: String? {
        guard usesFullUI, translationSettings.isEnabled else { return nil }
        let translated = translationService.displayTitle(for: room.roomTitle)
        guard translated != room.roomTitle else { return nil }
        return translated
    }

    private var translatedTitleRow: some View {
        HStack(alignment: .top, spacing: 12) {
            Label("译文", systemImage: "character.book.closed")
                .font(.subheadline)
                .foregroundStyle(infoLabelStyle)
                .layoutPriority(0)

            Spacer(minLength: 8)

            TranslatedRoomTitle(room.roomTitle.orDash)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .lineLimit(3)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }

    private func infoRow(icon: String, title: String, value: String, numeric: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Label(title, systemImage: icon)
                .font(.subheadline)
                .foregroundStyle(infoLabelStyle)
                .layoutPriority(0)

            Spacer(minLength: 8)

            Text(value)
                .font(usesFullUI && numeric ? .subheadline.monospacedDigit() : .subheadline)
                .foregroundStyle(.primary)
                .lineLimit(3)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }

    // MARK: - Actions

    private var actionButtons: some View {
        VStack(spacing: 10) {
            Button {
                copyLink()
            } label: {
                actionLabel("复制直播间链接", icon: .copy, shellIcon: "doc.on.doc")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .controlSize(usesFullUI ? .regular : .large)
            .buttonStyle(.bordered)
            .tint(usesFullUI ? nil : Color.blue)

            Button {
                openInBrowser()
            } label: {
                actionLabel("在浏览器中打开", icon: .externalLink, shellIcon: "safari", color: .white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .controlSize(usesFullUI ? .regular : .large)
            .buttonStyle(.borderedProminent)
            .tint(usesFullUI ? AppConstants.Colors.accent : room.liveType.platformColor)
        }
        .disabled(usesFullUI ? !PlatformHostBehavior.canResolveOriginalRoomURL(for: room) : externalURL == nil)
    }

    @ViewBuilder
    private func actionLabel(
        _ title: LocalizedStringKey, icon: KubaiLineName, shellIcon: String, color: Color = .primary
    ) -> some View {
        if usesFullUI {
            Label { Text(title) } icon: {
                KubaiLineIcon(icon, progress: 0, size: 16, strokeWidth: 2.1, color: color)
            }
        } else {
            Label(title, systemImage: shellIcon)
        }
    }

    // MARK: - Helpers

    private var externalURL: URL? {
        room.liveType.roomURL(roomId: room.roomId, userId: room.userId)
    }

    private func copyLink() {
        if usesFullUI {
            MacRoomOriginalLink.copy(for: room, toastManager: toastManager)
            return
        }
        guard let url = externalURL else {
            toastManager?.show(icon: "exclamationmark.triangle.fill",
                               message: "当前资源未提供外部链接",
                               type: .error)
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.absoluteString, forType: .string)
        toastManager?.show(icon: "checkmark.circle.fill", message: "链接已复制", type: .success)
    }

    private func openInBrowser() {
        if usesFullUI {
            Task {
                if let url = await MacRoomOriginalLink.resolve(for: room, toastManager: toastManager) {
                    openURL(url)
                }
            }
        } else if let url = externalURL {
            openURL(url)
        }
    }
}

@MainActor
enum MacRoomOriginalLink {
    static func resolve(for room: LiveModel, toastManager: ToastManager?) async -> URL? {
        let url = await PlatformHostBehavior.resolveOriginalRoomURL(for: room)
        guard !Task.isCancelled else { return nil }
        if url == nil {
            toastManager?.show(kubaiIcon: .triangleAlert, message: "当前资源未提供原链接", type: .error)
        }
        return url
    }

    static func copy(for room: LiveModel, toastManager: ToastManager?) {
        Task {
            guard let url = await resolve(for: room, toastManager: toastManager) else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard pasteboard.setString(url.absoluteString, forType: .string) else {
                toastManager?.show(kubaiIcon: .triangleAlert, message: "复制原链接失败", type: .error)
                return
            }
            toastManager?.show(kubaiIcon: .circleCheck, message: "已复制原链接", type: .success)
        }
    }
}

// MARK: - LiveType helpers (macOS)

extension LiveType {
    /// 平台名称
    var platformName: String {
        LiveParseTools.getLivePlatformName(self)
    }

    /// 平台主题色
    var platformColor: Color {
        if let hex = PlatformHostBehavior.themeColorHex(for: self),
           let color = Color(macHex: hex) {
            return color
        }
        return Color.generated(from: rawValue)
    }

    /// 原平台直播间链接
    func roomURL(roomId: String, userId: String) -> URL? {
        PlatformHostBehavior.externalRoomURL(for: self, roomId: roomId, userId: userId)
    }
}

private extension Color {
    init?(macHex hex: String) {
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
