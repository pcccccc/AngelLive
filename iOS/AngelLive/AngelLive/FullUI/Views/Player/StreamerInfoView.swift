//
//  StreamerInfoView.swift
//  AngelLive
//
//  Created by pangchong on 10/23/25.
//

import SwiftUI
import SharedAssets
import AngelLiveCore
import AngelLiveDependencies


/// 主播信息视图
struct StreamerInfoView: View {
    @Environment(RoomInfoViewModel.self) private var viewModel
    @Environment(AppFavoriteModel.self) private var favoriteModel
    @Environment(\.presentToast) private var presentToast
    @Environment(\.displayScale) private var displayScale
    @State private var isFavoriteAnimating = false
    @State private var showStreamerInfo = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 判断是否已收藏
    private var isFavorited: Bool {
        favoriteModel.isFavorited(room: viewModel.currentRoom)
    }

    private var favoriteLabel: LocalizedStringKey {
        if viewModel.currentRoom.isDirectStreamRoom { return isFavorited ? "已收藏" : "收藏" }
        return isFavorited ? "已关注" : "关注"
    }

    private var favoriteHint: LocalizedStringKey {
        if viewModel.currentRoom.isDirectStreamRoom { return isFavorited ? "取消收藏直链" : "收藏直链" }
        return isFavorited ? "取消关注主播" : "关注主播"
    }

    var body: some View {
        let room = viewModel.currentRoom
        let title = room.roomTitle.trimmingCharacters(in: .whitespacesAndNewlines).orDash
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if room.isDirectStreamRoom {
                    Text(verbatim: title)
                } else {
                    TranslatedRoomTitle(title)
                }
            }
            .font(.headline)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
            .accessibilityAddTraits(.isHeader)

            // 主播信息行
            HStack(spacing: 8) {
                // 主播头像（可点击）
                Button {
                    showStreamerInfo = true
                } label: {
                    Group {
                        if !viewModel.currentRoom.userHeadImg.isEmpty,
                           let avatarURL = URL(string: viewModel.currentRoom.userHeadImg) {
                            KFAnimatedImage(avatarURL)
                                .fullUIPlayerAvatar(diameter: 40, displayScale: displayScale)
                                .placeholder {
                                    avatarFallback
                                }
                                .aspectRatio(contentMode: .fill)
                        } else {
                            avatarFallback
                        }
                    }
                    .frame(width: 40, height: 40)
                    .clipShape(Circle())
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(room.isDirectStreamRoom ? "直链详情" : "主播详情")
                .padding(.trailing, -4)

                VStack(alignment: .leading, spacing: 0) {
                    Text(room.isDirectStreamRoom ? DirectStreamPlatformIdentity.displayName : room.userName.orDash)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)

                    FullUIRoomPopularity(count: viewModel.currentRoom.liveWatchedCount)
                }

                Spacer(minLength: 0)

                if viewModel.supportsDanmu, let status = viewModel.danmakuConnectionStatus {
                    Label {
                        Text(status.title)
                    } icon: {
                        KubaiLineIcon(.info, progress: 0, size: 13, strokeWidth: 2.1)
                            .accessibilityHidden(true)
                    }
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(.regularMaterial, in: Capsule())
                        .transition(.opacity)
                }

                Button {
                    Task {
                        await toggleFavorite()
                    }
                } label: {
                    HStack(spacing: 4) {
                        if !isFavorited {
                            KubaiLineIcon(.heart, trigger: isFavoriteAnimating, size: 16, strokeWidth: 2.2,
                                          variant: .fill, color: .white)
                                .accessibilityHidden(true)
                        }
                        Text(favoriteLabel)
                    }
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(minWidth: 76, minHeight: FullUIPlayerDetailChrome.pillHeight)
                    .foregroundStyle(isFavorited ? Color.primary : Color.white)
                    .background(
                        isFavorited ? FullUIPlayerDetailChrome.pillFill : FullUIPlayerDetailChrome.accent,
                        in: Capsule()
                    )
                    .frame(minHeight: FullUIPlayerChrome.controlSize)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(favoriteLabel)
                .accessibilityHint(favoriteHint)
                .changeEffect(
                    .spray(origin: UnitPoint(x: 0.5, y: 0.5)) {
                        Image(systemName: isFavorited ? "heart.fill" : "heart.slash.fill")
                            .foregroundStyle(.red)
                    }, value: isFavoriteAnimating, isEnabled: !reduceMotion
                )
            }
            .animation(
                reduceMotion ? nil : .easeOut(duration: 0.22),
                value: viewModel.danmakuConnectionStatus
            )
        }
        .padding(.horizontal, FullUIPlayerDetailChrome.inset)
        .padding(.top, FullUIPlayerDetailChrome.inset)
        .roomPlayerSheet(isPresented: $showStreamerInfo) {
            StreamerInfoSheet(room: viewModel.currentRoom)
        }
    }

    /// 头像兜底（URL 为空 / 加载失败）
    private var avatarFallback: some View {
        Circle()
            .fill(Color.gray.opacity(0.3))
            .overlay(
                FullUIPlayerChrome.avatarPlaceholder(for: viewModel.currentRoom, size: 18, color: .white.opacity(0.8))
            )
    }

    // MARK: - 收藏操作

    @MainActor
    private func toggleFavorite() async {
        let wasFavorited = isFavorited
        do {
            if wasFavorited {
                try await favoriteModel.removeFavoriteRoom(room: viewModel.currentRoom)
            } else {
                try await favoriteModel.addFavorite(room: viewModel.currentRoom)
            }
            // 成功后触发动画 + Toast(跟列表入口对齐)
            isFavoriteAnimating.toggle()
            if favoriteModel.favoriteICloudSyncEnabled, let syncError = favoriteModel.lastSyncError {
                presentToast(ToastValue(
                    icon: Image(systemName: "icloud.slash"),
                    message: (wasFavorited ? "已取消收藏" : "已收藏") + " · iCloud 同步失败：\(syncError.displayText)"
                ))
            } else {
                presentToast(ToastValue(
                    icon: Image(systemName: wasFavorited ? "heart.slash.fill" : "heart.fill"),
                    message: wasFavorited ? "已取消收藏" : "收藏成功"
                ))
            }
        } catch {
            let errorMessage = FavoriteService.formatErrorCode(error: error)
            presentToast(ToastValue(
                icon: Image(systemName: "xmark.circle.fill"),
                message: wasFavorited ? "取消收藏失败：\(errorMessage)" : "收藏失败：\(errorMessage)"
            ))
            Logger.warning("收藏操作失败: \(error)", category: .favorite)
        }
    }
}

struct FullUIRoomPopularity: View {
    let count: String?
    var tintsIcon: Bool = true

    var body: some View {
        if let popularity = PlaybackDisplay.popularityTitle(count) {
            HStack(spacing: 4) {
                KubaiLineIcon(.flame, progress: 0, size: 13, strokeWidth: 2.0, variant: .fill,
                              color: tintsIcon ? .orange : .secondary)
                    .accessibilityHidden(true)
                Text(popularity)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .accessibilityLabel("热度 \(popularity)")
        }
    }
}
