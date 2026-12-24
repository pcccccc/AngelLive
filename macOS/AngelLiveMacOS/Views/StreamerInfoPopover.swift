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
    @Environment(\.colorScheme) private var colorScheme
    @State private var translationSettings = RoomTranslationSettings.shared
    @State private var translationService = RoomTitleTranslationService.shared

    var body: some View {
        VStack(spacing: 20) {
            headerSection

            roomInfoSection

            actionButtons
        }
        .padding(16)
        .frame(width: 340)
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(spacing: 10) {
            RemoteAvatarView(url: URL(string: room.userHeadImg), size: 72, liveType: room.liveType) {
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
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(.background.secondary, in: Capsule())
    }

    // MARK: - Room Info

    private var infoLabelStyle: AnyShapeStyle {
        colorScheme == .light
            ? AnyShapeStyle(Color.primary.opacity(0.78))
            : AnyShapeStyle(.secondary)
    }

    private var roomInfoSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            infoRow(
                icon: "tv",
                title: "原始标题",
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
            .background.secondary,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .roomTitleTranslationTask(room.roomTitle, enabled: !room.isHostProvided)
    }

    private var watchedTitle: String? {
        PlaybackDisplay.popularityTitle(room.liveWatchedCount)
    }

    private var translatedTitle: String? {
        guard !room.isHostProvided, translationSettings.isEnabled else { return nil }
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
                .font(numeric ? .subheadline.monospacedDigit() : .subheadline)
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
                MacRoomOriginalLink.copy(for: room, toastManager: toastManager)
            } label: {
                actionLabel("复制直播间链接", icon: .copy)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .controlSize(.regular)
            .buttonStyle(.bordered)

            Button {
                Task {
                    if let url = await MacRoomOriginalLink.resolve(for: room, toastManager: toastManager) {
                        openURL(url)
                    }
                }
            } label: {
                actionLabel("在浏览器中打开", icon: .externalLink, color: .white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .controlSize(.regular)
            .buttonStyle(.borderedProminent)
            .tint(AppConstants.Colors.accent)
        }
        .disabled(!PlatformHostBehavior.canResolveOriginalRoomURL(for: room))
    }

    private func actionLabel(
        _ title: LocalizedStringKey, icon: KubaiLineName, color: Color = .primary
    ) -> some View {
        Label { Text(title) } icon: {
            KubaiLineIcon(icon, progress: 0, size: 16, strokeWidth: 2.1, color: color)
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
}
