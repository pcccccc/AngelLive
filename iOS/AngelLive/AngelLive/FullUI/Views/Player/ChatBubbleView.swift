//
//  ChatBubbleView.swift
//  AngelLive
//
//  Created by pangchong on 10/23/25.
//

import SwiftUI
import AngelLiveCore

/// 聊天气泡视图（自适应形状，短消息用胶囊，长消息用圆角矩形）
struct ChatBubbleView: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let message: ChatMessage
    var wrapsAllText = false

    // 判断是否使用胶囊形状（短消息）
    private var shouldUseCapsule: Bool {
        let combinedLength = message.userName.count + message.message.count
        return combinedLength < 30 // 总长度小于30使用胶囊形状
    }

    var body: some View {
        if message.isSystemMessage {
            // 系统消息样式
            systemMessageView
        } else {
            // 普通用户消息样式
            userMessageView
        }
    }

    // 系统消息视图
    private var systemMessageView: some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle.fill")
                .font(.caption2)
                .foregroundStyle(.yellow.opacity(0.8))

            Text(message.message)
                .font(.caption2)
                .foregroundStyle(.yellow.opacity(0.9))
                .fixedSize(horizontal: false, vertical: wrapsAllText)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background { bubbleBackground(capsule: message.message.count < 20) }
    }

    // 用户消息视图
    private var userMessageView: some View {
        let nickname = Text(message.userName)
            .font(.caption.bold())
            .foregroundStyle(randomUserColor(for: message.userName))
        let content = Text(message.message)
            .font(.caption)
            .foregroundStyle(Color(white: 0.9))

        return Group {
            if wrapsAllText {
                // A single paragraph lets a long name use the whole first line.
                Text("\(nickname)  \(content)")
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(alignment: .top, spacing: 8) {
                    nickname.lineLimit(1)
                    content.fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background { bubbleBackground(capsule: shouldUseCapsule) }
    }

    @ViewBuilder
    private func bubbleBackground(capsule: Bool) -> some View {
        let opacity = message.isSystemMessage
            ? AppConstants.PlayerUI.Opacity.overlayHeavy : AppConstants.PlayerUI.Opacity.overlayStrong
        let fill = Color.black.opacity(reduceTransparency ? 1 : opacity)
        let stroke = message.isSystemMessage ? Color.yellow.opacity(0.3) : Color.white.opacity(0.2)
        if capsule {
            Capsule().fill(fill).strokeBorder(stroke, lineWidth: 1 / displayScale)
        } else {
            RoundedRectangle(cornerRadius: 12).fill(fill).strokeBorder(stroke, lineWidth: 1 / displayScale)
        }
    }

    // 根据用户名生成随机颜色（同一用户名颜色固定）
    private func randomUserColor(for userName: String) -> Color {
        let colors: [Color] = [
            .blue, .green, .orange, .purple, .pink, .cyan, .mint, .indigo
        ]
        let hash = userName.hashValue
        let index = abs(hash) % colors.count
        return colors[index]
    }
}

#Preview {
    VStack(alignment: .leading, spacing: 12) {
        ForEach(ChatMessage.mockMessages) { message in
            ChatBubbleView(message: message)
        }
    }
    .padding()
    .background(Color.black)
}
