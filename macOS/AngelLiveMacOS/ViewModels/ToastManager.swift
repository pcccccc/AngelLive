//
//  ToastManager.swift
//  AngelLiveMacOS
//
//  Created by pc on 11/22/25.
//  Supported by AI助手Claude
//

import SharedAssets
import SwiftUI
import AngelLiveDependencies

// Toast 数据模型
struct ToastMessage: Identifiable, Equatable {
    let id = UUID()
    var icon: String? = nil
    var kubaiIcon: KubaiLineName? = nil
    let message: String
    let type: ToastType

    enum ToastType {
        case success
        case error
        case info

        var color: Color {
            switch self {
            case .success: return .green
            case .error: return .red
            case .info: return .blue
            }
        }
    }

    static func == (lhs: ToastMessage, rhs: ToastMessage) -> Bool {
        lhs.id == rhs.id
    }
}

// Toast Manager
@Observable
class ToastManager {
    var currentToast: ToastMessage?
    private var hideTask: Task<Void, Never>?

    func show(icon: String, message: String, type: ToastMessage.ToastType = .info, duration: TimeInterval = 2.0) {
        show(ToastMessage(icon: icon, message: message, type: type), duration: duration)
    }

    func show(kubaiIcon: KubaiLineName, message: String, type: ToastMessage.ToastType = .info, duration: TimeInterval = 2.0) {
        show(ToastMessage(kubaiIcon: kubaiIcon, message: message, type: type), duration: duration)
    }

    private func show(_ toast: ToastMessage, duration: TimeInterval) {
        // 取消之前的隐藏任务
        hideTask?.cancel()

        // 显示新的 Toast
        currentToast = toast

        // 设置自动隐藏
        hideTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            if !Task.isCancelled {
                await MainActor.run {
                    currentToast = nil
                }
            }
        }
    }

    func hide() {
        hideTask?.cancel()
        currentToast = nil
    }
}

// Toast View
struct ToastView: View {
    let toast: ToastMessage

    var body: some View {
        HStack(spacing: 12) {
            if let kubaiIcon = toast.kubaiIcon {
                KubaiLineIcon(kubaiIcon, progress: 0, size: 19, strokeWidth: 2.2, color: toast.type.color)
                    .accessibilityHidden(true)
            } else if let icon = toast.icon {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundColor(toast.type.color)
            }

            Text(toast.message)
                .font(.body)
                .foregroundColor(.primary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(.ultraThinMaterial)
                .shadow(color: .black.opacity(0.1), radius: 10, x: 0, y: 5)
        )
        .transition(
            .asymmetric(
                insertion: .movingParts.pop(.white),
                removal: .movingParts.vanish(.white)
            )
        )
    }
}
